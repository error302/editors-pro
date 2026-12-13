//! Portable project archive (`.ep-archive.zip`): a project handed off
//! *with* its media, unlike a bare `.epp` backup.
//!
//! Layout (ZIP, entries stored uncompressed — already-compressed media
//! gains nothing from deflate and this keeps export a streaming copy):
//!
//! ```text
//! <name>.ep-archive.zip
//! ├── project.epp     — the normal EDITORS-PRO project file (its own
//! │                     CRC-verified zip of project.json)
//! ├── manifest.json   — format/version, project identity, and one entry
//! │                     per media asset: asset_id -> archive_path,
//! │                     original path, size, CRC32 of the file bytes
//! └── media/<index>-<file_name>   — copies of every referenced asset
//!                                   file (deduplicated by source path)
//! ```
//!
//! Import restores media under `<projects>/<project_id>/media/…`,
//! rewrites each asset's `file_path` to the restored location (asset IDs
//! are preserved, so every clip keeps resolving), clears stale device
//! thumbnail paths (previews regenerate), and writes the restored
//! project to the canonical `<projects>/<project_id>.epp` so the normal
//! library open path finds it. A caller may pass a replacement project
//! ID (e.g. when the original ID already exists in the library); in
//! that case asset IDs are remapped to fresh UUIDs as well (clips are
//! rewritten to match), because the library's media table keys assets
//! by ID globally — the same reason project duplication remaps them.
//!
//! Honesty rules: a media file that cannot be read at export is listed
//! in `missing_asset_ids` instead of failing the whole archive;
//! extraction verifies size + CRC32 against the manifest and fails the
//! import on mismatch; archive entry paths from untrusted zips are
//! validated before anything touches disk.

use std::collections::{HashMap, HashSet};
use std::io::{self, Read, Write as IoWrite};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::format::compute_checksum;
use super::Project;

pub const ARCHIVE_FORMAT: &str = "editors-pro-project-archive";
pub const ARCHIVE_VERSION: u32 = 1;

/// Project identity recorded in the manifest.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArchiveProjectInfo {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub fps: f32,
    pub duration_ms: u64,
}

/// One media asset's place in the archive.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArchiveAssetEntry {
    pub asset_id: String,
    /// Zip entry path, always `media/<index>-<file_name>`.
    pub archive_path: String,
    pub file_name: String,
    /// Where the file lived on the exporting device (informational;
    /// never used as a restore target).
    pub file_path_original: String,
    pub size_bytes: u64,
    /// CRC32 of the file bytes, 8-char lowercase hex (see
    /// `format::compute_checksum`).
    pub crc32: String,
    pub media_type: String,
}

/// `manifest.json` at the archive root.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ArchiveManifest {
    pub format: String,
    pub version: u32,
    /// Engine version that wrote the archive (`CARGO_PKG_VERSION`).
    pub app_version: String,
    pub exported_at: String,
    pub exported_at_ms: i64,
    pub project: ArchiveProjectInfo,
    pub assets: Vec<ArchiveAssetEntry>,
    /// Asset IDs whose source file could not be read at export time
    /// (or was absent from the archive at import time).
    pub missing_asset_ids: Vec<String>,
    /// CRC32 of the embedded `project.epp` bytes.
    pub epp_crc32: String,
    /// Thumbnails/covers are device-generated previews and are never
    /// bundled; the importing device regenerates them.
    pub thumbnails_included: bool,
}

/// Result of a successful import.
#[derive(Debug, Clone, Serialize)]
pub struct ImportedProjectArchive {
    /// The restored project (asset paths rewritten, IDs preserved).
    pub project: Project,
    /// Canonical restored `.epp` path (`<destination>/<project_id>.epp`).
    pub epp_path: String,
    /// Directory the media was restored into.
    pub media_dir: String,
    pub manifest: ArchiveManifest,
    pub restored_asset_ids: Vec<String>,
    /// Assets with no usable file in the archive (paths left as
    /// recorded; the missing-media relink flow can repair them).
    pub missing_asset_ids: Vec<String>,
    /// asset_id -> restored absolute path.
    pub asset_path_map: HashMap<String, String>,
}

/// FFI request: export the project saved at `epp_path` to `output_path`.
#[derive(Debug, Clone, Deserialize)]
pub struct ExportArchiveRequest {
    pub epp_path: String,
    pub output_path: String,
}

/// FFI request: restore `archive_path` into `destination_dir`
/// (the app's projects directory). `project_id`, when given, replaces
/// the archived project ID; otherwise it is preserved.
#[derive(Debug, Clone, Deserialize)]
pub struct ImportArchiveRequest {
    pub archive_path: String,
    pub destination_dir: String,
    #[serde(default)]
    pub project_id: Option<String>,
}

fn sanitize_file_name(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let trimmed = cleaned.trim_matches('.');
    if trimmed.is_empty() {
        "media".to_string()
    } else {
        trimmed.to_string()
    }
}

fn validate_project_id(id: &str) -> Result<String, String> {
    let id = id.trim();
    if id.is_empty()
        || id.len() > 128
        || !id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_'))
    {
        return Err("Invalid project ID for archive restore".into());
    }
    Ok(id.to_string())
}

fn validate_archive_entry_path(path: &str) -> Result<String, String> {
    if path.is_empty()
        || path.starts_with('/')
        || path.contains('\\')
        || path.contains(':')
        || !path.starts_with("media/")
    {
        return Err(format!("Unsafe archive entry path: {path}"));
    }
    if path
        .split('/')
        .any(|segment| segment.is_empty() || segment == "." || segment == "..")
    {
        return Err(format!("Unsafe archive entry path: {path}"));
    }
    Ok(path.to_string())
}

fn validate_manifest(manifest: &ArchiveManifest) -> Result<(), String> {
    if manifest.format != ARCHIVE_FORMAT {
        return Err(
            "Not an EDITORS-PRO project archive (unexpected manifest format)".into(),
        );
    }
    if manifest.version > ARCHIVE_VERSION {
        return Err(format!(
            "Project archive version {} is newer than supported version {}",
            manifest.version, ARCHIVE_VERSION
        ));
    }
    for asset in &manifest.assets {
        validate_archive_entry_path(&asset.archive_path)?;
    }
    Ok(())
}

fn crc32_and_size_of_file(path: &Path) -> Result<(u64, String), String> {
    let mut file =
        std::fs::File::open(path).map_err(|e| format!("Could not read {path:?}: {e}"))?;
    let mut hasher = crc32fast::Hasher::new();
    let mut size: u64 = 0;
    let mut buffer = [0u8; 64 * 1024];
    loop {
        let read = file
            .read(&mut buffer)
            .map_err(|e| format!("Could not read {path:?}: {e}"))?;
        if read == 0 {
            break;
        }
        hasher.update(&buffer[..read]);
        size += read as u64;
    }
    Ok((size, format!("{:08x}", hasher.finalize())))
}

/// Reader that CRC32-hashes everything passing through it.
struct HashReader<R> {
    inner: R,
    hasher: crc32fast::Hasher,
    bytes: u64,
}

impl<R: Read> Read for HashReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let read = self.inner.read(buf)?;
        self.hasher.update(&buf[..read]);
        self.bytes += read as u64;
        Ok(read)
    }
}

fn temp_sibling(path: &Path) -> PathBuf {
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| "archive".to_string());
    let dir = path
        .parent()
        .map(Path::to_path_buf)
        .unwrap_or_else(|| PathBuf::from("."));
    dir.join(format!(
        "{}.{}.{}.zip.tmp",
        stem,
        std::process::id(),
        uuid::Uuid::new_v4()
    ))
}

fn publish_temp(temp_path: &Path, destination: &Path) -> Result<(), String> {
    if destination.exists() {
        std::fs::remove_file(destination)
            .map_err(|e| format!("Could not replace {destination:?}: {e}"))?;
    }
    std::fs::rename(temp_path, destination)
        .map_err(|e| format!("Could not publish archive to {destination:?}: {e}"))
}

/// Export `project` (with copies of its media files) to `output_path`.
/// Assets whose files cannot be read are reported in the returned
/// manifest's `missing_asset_ids`; the archive is still written.
pub fn export_archive(
    project: &Project,
    output_path: &Path,
) -> Result<ArchiveManifest, String> {
    if let Some(parent) = output_path.parent() {
        if !parent.as_os_str().is_empty() {
            std::fs::create_dir_all(parent)
                .map_err(|e| format!("Could not create archive directory: {e}"))?;
        }
    }

    // Unique source paths, in first-seen order; duplicate assets share
    // one physical entry but each keeps its own manifest row.
    let mut unique_paths: Vec<String> = Vec::new();
    for asset in &project.media_assets {
        if !unique_paths.iter().any(|p| p == &asset.file_path) {
            unique_paths.push(asset.file_path.clone());
        }
    }

    let mut path_to_entry: HashMap<String, String> = HashMap::new();
    let mut path_to_crc_size: HashMap<String, (u64, String)> = HashMap::new();
    let mut missing_asset_ids: Vec<String> = Vec::new();
    for (index, source) in unique_paths.iter().enumerate() {
        let file_name = Path::new(source)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "media".to_string());
        let entry_path = format!("media/{index}-{}", sanitize_file_name(&file_name));
        path_to_entry.insert(source.clone(), entry_path);
        match crc32_and_size_of_file(Path::new(source)) {
            Ok(size_crc) => {
                path_to_crc_size.insert(source.clone(), size_crc);
            }
            Err(error) => {
                log::warn!("Archive export skipping unreadable media: {error}");
            }
        }
    }

    let mut manifest_assets: Vec<ArchiveAssetEntry> = Vec::new();
    for asset in &project.media_assets {
        match path_to_crc_size.get(&asset.file_path) {
            Some((size, crc)) => manifest_assets.push(ArchiveAssetEntry {
                asset_id: asset.id.clone(),
                archive_path: path_to_entry[&asset.file_path].clone(),
                file_name: asset.file_name.clone(),
                file_path_original: asset.file_path.clone(),
                size_bytes: *size,
                crc32: crc.clone(),
                media_type: serde_json::to_value(asset.media_type)
                    .unwrap_or_else(|_| Value::String(String::new()))
                    .as_str()
                    .unwrap_or_default()
                    .to_string(),
            }),
            None => missing_asset_ids.push(asset.id.clone()),
        }
    }

    // Serialize the project to a scratch .epp, then stream files into the
    // outer zip (no whole-media buffering).
    let epp_temp = tempfile::NamedTempFile::new()
        .map_err(|e| format!("Could not create temp project file: {e}"))?;
    project
        .save_as_epp(epp_temp.path())
        .map_err(|e| format!("Could not serialize project for archive: {e}"))?;
    let (epp_size, epp_crc32) = crc32_and_size_of_file(epp_temp.path())?;
    let _ = epp_size;

    let now = chrono::Utc::now();
    let manifest = ArchiveManifest {
        format: ARCHIVE_FORMAT.to_string(),
        version: ARCHIVE_VERSION,
        app_version: env!("CARGO_PKG_VERSION").to_string(),
        exported_at: now.to_rfc3339(),
        exported_at_ms: now.timestamp_millis(),
        project: ArchiveProjectInfo {
            id: project.id.clone(),
            name: project.name.clone(),
            width: project.settings.width,
            height: project.settings.height,
            fps: project.settings.fps,
            duration_ms: project.timeline.duration_ms,
        },
        assets: manifest_assets,
        missing_asset_ids: missing_asset_ids.clone(),
        epp_crc32,
        thumbnails_included: false,
    };
    let manifest_json = serde_json::to_string_pretty(&manifest)
        .map_err(|e| format!("Could not serialize archive manifest: {e}"))?;

    let temp_output = temp_sibling(output_path);
    let write_result = (|| -> Result<(), String> {
        let file = std::fs::File::create(&temp_output)
            .map_err(|e| format!("Could not create archive file: {e}"))?;
        let mut zip = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default()
            .compression_method(zip::CompressionMethod::Stored);

        zip.start_file("project.epp", options)
            .map_err(|e| format!("Could not create project.epp entry: {e}"))?;
        let mut epp_file = std::fs::File::open(epp_temp.path())
            .map_err(|e| format!("Could not read serialized project: {e}"))?;
        io::copy(&mut epp_file, &mut zip)
            .map_err(|e| format!("Could not write project.epp entry: {e}"))?;

        let mut written_entries: HashSet<String> = HashSet::new();
        for (source, (size, _crc)) in &path_to_crc_size {
            let entry_path = &path_to_entry[source];
            if !written_entries.insert(entry_path.clone()) {
                continue;
            }
            zip.start_file(entry_path.clone(), options)
                .map_err(|e| format!("Could not create media entry {entry_path}: {e}"))?;
            let mut media = std::fs::File::open(source)
                .map_err(|e| format!("Could not read media {source}: {e}"))?;
            let copied = io::copy(&mut media, &mut zip)
                .map_err(|e| format!("Could not write media entry {entry_path}: {e}"))?;
            if copied != *size {
                return Err(format!(
                    "Media file {source} changed size during archive export"
                ));
            }
        }

        zip.start_file("manifest.json", options)
            .map_err(|e| format!("Could not create manifest entry: {e}"))?;
        zip.write_all(manifest_json.as_bytes())
            .map_err(|e| format!("Could not write manifest entry: {e}"))?;

        let finished = zip
            .finish()
            .map_err(|e| format!("Could not finalize archive zip: {e}"))?;
        finished
            .sync_all()
            .map_err(|e| format!("Could not flush archive file: {e}"))?;
        Ok(())
    })();
    if let Err(error) = write_result {
        let _ = std::fs::remove_file(&temp_output);
        return Err(error);
    }
    publish_temp(&temp_output, output_path)?;

    log::info!(
        "Project archive exported to {output_path:?} ({} assets, {} missing)",
        manifest.assets.len(),
        manifest.missing_asset_ids.len()
    );
    Ok(manifest)
}

fn read_manifest_from_zip<R: Read + io::Seek>(
    archive: &mut zip::ZipArchive<R>,
) -> Result<ArchiveManifest, String> {
    let mut manifest_file = archive
        .by_name("manifest.json")
        .map_err(|e| format!("Project archive has no manifest.json: {e}"))?;
    let mut text = String::new();
    manifest_file
        .read_to_string(&mut text)
        .map_err(|e| format!("Could not read archive manifest: {e}"))?;
    let manifest: ArchiveManifest = serde_json::from_str(&text)
        .map_err(|e| format!("Could not parse archive manifest: {e}"))?;
    validate_manifest(&manifest)?;
    Ok(manifest)
}

/// Read and validate an archive's manifest without restoring anything.
pub fn inspect_archive(archive_path: &Path) -> Result<ArchiveManifest, String> {
    let file = std::fs::File::open(archive_path)
        .map_err(|e| format!("Could not open project archive: {e}"))?;
    let mut archive =
        zip::ZipArchive::new(file).map_err(|e| format!("Invalid project archive: {e}"))?;
    read_manifest_from_zip(&mut archive)
}

/// Export the saved project at `epp_path` to an archive at `output_path`.
pub fn export_archive_from_epp(
    epp_path: &Path,
    output_path: &Path,
) -> Result<ArchiveManifest, String> {
    let project = Project::load_from_epp(epp_path)?;
    export_archive(&project, output_path)
}

/// Restore an archive created by [`export_archive`] into
/// `destination_dir` (the app's projects directory).
///
/// Media lands in `<destination>/<project_id>/media/…` and the project
/// in `<destination>/<project_id>.epp`. Fails if that `.epp` already
/// exists, so an import can never overwrite a library project.
pub fn import_archive(
    archive_path: &Path,
    destination_dir: &Path,
    new_project_id: Option<&str>,
) -> Result<ImportedProjectArchive, String> {
    let file = std::fs::File::open(archive_path)
        .map_err(|e| format!("Could not open project archive: {e}"))?;
    let mut archive =
        zip::ZipArchive::new(file).map_err(|e| format!("Invalid project archive: {e}"))?;
    let manifest = read_manifest_from_zip(&mut archive)?;

    // Load the embedded project from a scratch file first: the final
    // destination path depends on its (possibly overridden) ID.
    let epp_temp = tempfile::NamedTempFile::new()
        .map_err(|e| format!("Could not create temp project file: {e}"))?;
    {
        let mut entry = archive
            .by_name("project.epp")
            .map_err(|e| format!("Project archive has no project.epp: {e}"))?;
        let mut scratch = std::fs::File::create(epp_temp.path())
            .map_err(|e| format!("Could not create temp project file: {e}"))?;
        io::copy(&mut entry, &mut scratch)
            .map_err(|e| format!("Could not read project.epp from archive: {e}"))?;
    }
    let mut project = Project::load_from_epp(epp_temp.path())?;

    let original_project_id = project.id.clone();
    let final_id = validate_project_id(new_project_id.unwrap_or(&project.id))?;
    let remap_asset_ids = new_project_id.is_some() && final_id != original_project_id;
    let destination_epp = destination_dir.join(format!("{final_id}.epp"));
    if destination_epp.exists() {
        return Err(format!(
            "A project file already exists for ID {final_id}; import refused"
        ));
    }
    let project_dir = destination_dir.join(&final_id);
    let media_dir = project_dir.join("media");

    let restore = |archive: &mut zip::ZipArchive<std::fs::File>| -> Result<
        ImportedProjectArchive,
        String,
    > {
        std::fs::create_dir_all(&media_dir)
            .map_err(|e| format!("Could not create restore directory: {e}"))?;

        // Extract each unique media entry once, verifying CRC + size.
        let mut path_map: HashMap<String, String> = HashMap::new();
        let mut extracted: HashMap<String, PathBuf> = HashMap::new();
        for entry in &manifest.assets {
            if extracted.contains_key(&entry.archive_path) {
                continue;
            }
            let Some(file_name) = Path::new(&entry.archive_path)
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
            else {
                continue;
            };
            let destination = media_dir.join(&file_name);
            let result = (|| -> Result<PathBuf, String> {
                let mut source = archive.by_name(&entry.archive_path).map_err(|_| {
                    format!("Missing media entry {} in archive", entry.archive_path)
                })?;
                let mut reader = HashReader {
                    inner: &mut source,
                    hasher: crc32fast::Hasher::new(),
                    bytes: 0,
                };
                let mut out = std::fs::File::create(&destination)
                    .map_err(|e| format!("Could not create restored media file: {e}"))?;
                io::copy(&mut reader, &mut out)
                    .map_err(|e| format!("Could not restore media {}: {e}", entry.archive_path))?;
                out.sync_all()
                    .map_err(|e| format!("Could not flush restored media: {e}"))?;
                let crc = format!("{:08x}", reader.hasher.clone().finalize());
                if !entry.crc32.is_empty() && crc != entry.crc32 {
                    return Err(format!(
                        "Restored media {} failed its CRC32 check (archive is corrupt)",
                        entry.archive_path
                    ));
                }
                if entry.size_bytes > 0 && reader.bytes != entry.size_bytes {
                    return Err(format!(
                        "Restored media {} has the wrong size (archive is corrupt)",
                        entry.archive_path
                    ));
                }
                Ok(destination.clone())
            })();
            match result {
                Ok(path) => {
                    extracted.insert(entry.archive_path.clone(), path);
                }
                Err(error) => {
                    let _ = std::fs::remove_file(&destination);
                    if error.contains("CRC32") || error.contains("wrong size") {
                        return Err(error);
                    }
                    // Entry absent from the zip: treat the asset(s) as
                    // missing rather than failing the whole import.
                    log::warn!("Archive import: {error}");
                }
            }
        }

        let mut manifest_by_asset: HashMap<&str, &ArchiveAssetEntry> = HashMap::new();
        for entry in &manifest.assets {
            manifest_by_asset.entry(&entry.asset_id).or_insert(entry);
        }

        let mut restored_asset_ids: Vec<String> = Vec::new();
        let mut missing_asset_ids: Vec<String> = Vec::new();
        for asset in &mut project.media_assets {
            asset.thumbnail_path = None;
            match manifest_by_asset
                .get(asset.id.as_str())
                .and_then(|entry| extracted.get(&entry.archive_path))
            {
                Some(restored_path) => {
                    asset.file_path = restored_path.to_string_lossy().into_owned();
                    if let Ok(metadata) = std::fs::metadata(restored_path) {
                        asset.file_size_bytes = metadata.len();
                    }
                    path_map.insert(
                        asset.id.clone(),
                        restored_path.to_string_lossy().into_owned(),
                    );
                    restored_asset_ids.push(asset.id.clone());
                }
                None => missing_asset_ids.push(asset.id.clone()),
            }
        }

        if remap_asset_ids {
            // Replacement project ID (the archived one is taken):
            // remap asset IDs too, rewriting every clip reference, so
            // the import cannot collide with the existing library's
            // globally-keyed media rows. Internal consistency (clips
            // resolve to assets) is fully preserved.
            let remap: HashMap<String, String> = project
                .media_assets
                .iter()
                .map(|asset| (asset.id.clone(), uuid::Uuid::new_v4().to_string()))
                .collect();
            for asset in &mut project.media_assets {
                asset.id = remap[&asset.id].clone();
            }
            for clip in project
                .timeline
                .tracks
                .iter_mut()
                .flat_map(|track| track.clips.iter_mut())
            {
                if let Some(new_id) = remap.get(&clip.asset_id) {
                    clip.asset_id = new_id.clone();
                }
            }
            let translate = |ids: &mut Vec<String>| {
                for id in ids.iter_mut() {
                    if let Some(new_id) = remap.get(id.as_str()) {
                        *id = new_id.clone();
                    }
                }
            };
            translate(&mut restored_asset_ids);
            translate(&mut missing_asset_ids);
            path_map = path_map
                .into_iter()
                .map(|(id, path)| (remap.get(&id).cloned().unwrap_or(id), path))
                .collect();
        }

        project.id = final_id.clone();
        project.thumbnail_path = None;
        project.updated_at = chrono::Utc::now().timestamp_millis();
        project
            .save_as_epp(&destination_epp)
            .map_err(|e| format!("Could not save restored project: {e}"))?;

        Ok(ImportedProjectArchive {
            project,
            epp_path: destination_epp.to_string_lossy().into_owned(),
            media_dir: media_dir.to_string_lossy().into_owned(),
            manifest: manifest.clone(),
            restored_asset_ids,
            missing_asset_ids,
            asset_path_map: path_map,
        })
    };

    match restore(&mut archive) {
        Ok(imported) => Ok(imported),
        Err(error) => {
            // Best-effort rollback: an import that did not finish must
            // not leave a half-restored project in the library dir.
            let _ = std::fs::remove_dir_all(&project_dir);
            let _ = std::fs::remove_file(&destination_epp);
            Err(error)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::project::{MediaAsset, MediaType};
    use crate::timeline::clip::Clip;
    use crate::timeline::track::{Track, TrackType};

    fn fixture_project(dir: &Path) -> (Project, Vec<String>) {
        let first = dir.join("first.mp4");
        std::fs::write(&first, b"first-video-bytes").unwrap();
        let still = dir.join("still.png");
        std::fs::write(&still, b"still-image-bytes").unwrap();

        let mut project = Project::new("Archive Fixture");
        let mut a1 = MediaAsset::new(first.to_str().unwrap(), MediaType::Video);
        a1.duration_ms = Some(5_000);
        let mut a2 = MediaAsset::new(first.to_str().unwrap(), MediaType::Video);
        a2.duration_ms = Some(5_000);
        let mut b = MediaAsset::new(still.to_str().unwrap(), MediaType::Image);
        b.duration_ms = Some(3_000);
        b.thumbnail_path = Some("/device/only/thumb.jpg".into());
        let ids = vec![a1.id.clone(), a2.id.clone(), b.id.clone()];
        project.add_media_asset(a1);
        project.add_media_asset(a2);
        project.add_media_asset(b);

        let mut track = Track::new("Video 1".into(), TrackType::Video, 0);
        track.add_clip(Clip::new(&ids[0], 0, 2_000));
        track.add_clip(Clip::new(&ids[1], 2_000, 1_000));
        track.add_clip(Clip::new(&ids[2], 3_000, 1_500));
        project.timeline.tracks = vec![track];
        project.timeline.duration_ms = 4_500;
        (project, ids)
    }

    fn zip_entry_names(path: &Path) -> Vec<String> {
        let file = std::fs::File::open(path).unwrap();
        let mut archive = zip::ZipArchive::new(file).unwrap();
        (0..archive.len())
            .map(|i| archive.by_index(i).unwrap().name().to_string())
            .collect()
    }

    #[test]
    fn export_writes_epp_media_and_manifest_with_dedup() {
        let dir = tempfile::tempdir().unwrap();
        let (project, ids) = fixture_project(dir.path());
        let archive_path = dir.path().join("fixture.ep-archive.zip");
        let manifest = export_archive(&project, &archive_path).unwrap();

        let names = zip_entry_names(&archive_path);
        assert!(names.contains(&"project.epp".to_string()), "{names:?}");
        assert!(names.contains(&"manifest.json".to_string()), "{names:?}");
        // Two unique source files, despite three assets referencing them.
        let media_entries: Vec<_> = names
            .iter()
            .filter(|name| name.starts_with("media/"))
            .collect();
        assert_eq!(media_entries.len(), 2, "{names:?}");

        assert_eq!(manifest.format, ARCHIVE_FORMAT);
        assert_eq!(manifest.project.id, project.id);
        assert_eq!(manifest.assets.len(), 3);
        assert!(manifest.missing_asset_ids.is_empty());
        assert!(!manifest.thumbnails_included);
        // Duplicate-path assets share one archive entry.
        assert_eq!(manifest.assets[0].archive_path, manifest.assets[1].archive_path);
        assert_eq!(manifest.assets[0].asset_id, ids[0]);
        assert_eq!(manifest.assets[1].asset_id, ids[1]);
        assert!(manifest.assets[0].crc32.len() == 8);

        // The embedded .epp is a normal loadable project.
        let file = std::fs::File::open(&archive_path).unwrap();
        let mut archive = zip::ZipArchive::new(file).unwrap();
        let mut epp_bytes = Vec::new();
        archive
            .by_name("project.epp")
            .unwrap()
            .read_to_end(&mut epp_bytes)
            .unwrap();
        assert_eq!(compute_checksum(&epp_bytes), manifest.epp_crc32);
    }

    #[test]
    fn import_restores_media_relinks_paths_and_preserves_ids() {
        let dir = tempfile::tempdir().unwrap();
        let (project, ids) = fixture_project(dir.path());
        let archive_path = dir.path().join("fixture.zip");
        export_archive(&project, &archive_path).unwrap();

        // Simulate a different device: originals are gone.
        std::fs::remove_file(dir.path().join("first.mp4")).unwrap();
        std::fs::remove_file(dir.path().join("still.png")).unwrap();

        let dest = dir.path().join("library");
        std::fs::create_dir_all(&dest).unwrap();
        let imported = import_archive(&archive_path, &dest, None).unwrap();

        assert_eq!(imported.project.id, project.id);
        assert_eq!(imported.restored_asset_ids.len(), 3);
        assert!(imported.missing_asset_ids.is_empty());
        assert_eq!(
            imported.epp_path,
            dest.join(format!("{}.epp", project.id))
                .to_string_lossy()
                .into_owned()
        );
        for (asset, expected_bytes) in imported
            .project
            .media_assets
            .iter()
            .zip([b"first-video-bytes".as_slice(), b"first-video-bytes".as_slice(), b"still-image-bytes".as_slice()])
        {
            assert!(ids.contains(&asset.id), "asset id preserved");
            let restored = Path::new(&asset.file_path);
            assert!(restored.starts_with(&dest), "{restored:?} under dest");
            assert_eq!(std::fs::read(restored).unwrap(), expected_bytes);
            assert!(asset.thumbnail_path.is_none());
        }
        // Clips still resolve through preserved asset IDs.
        for clip in imported.project.timeline.tracks[0].clips.iter() {
            assert!(imported
                .project
                .find_media_asset(&clip.asset_id)
                .is_some_and(|asset| Path::new(&asset.file_path).exists()));
        }
        // The restored .epp opens as a normal project.
        let reopened = Project::load_from_epp(Path::new(&imported.epp_path)).unwrap();
        assert_eq!(reopened.media_assets.len(), 3);
        assert_eq!(reopened.timeline.tracks[0].clips.len(), 3);
    }

    #[test]
    fn import_with_new_project_id_remaps_asset_ids_but_keeps_clips_resolving() {
        let dir = tempfile::tempdir().unwrap();
        let (project, ids) = fixture_project(dir.path());
        let archive_path = dir.path().join("fixture.zip");
        export_archive(&project, &archive_path).unwrap();
        let dest = dir.path().join("library");
        std::fs::create_dir_all(&dest).unwrap();

        let imported = import_archive(&archive_path, &dest, Some("imported-copy")).unwrap();
        assert_eq!(imported.project.id, "imported-copy");
        assert!(Path::new(&imported.epp_path).exists());
        // Asset IDs are fresh (the archived ones belong to the existing
        // library entry) but every clip was rewritten to match.
        for asset in &imported.project.media_assets {
            assert!(!ids.contains(&asset.id), "asset id must be remapped");
            assert!(Path::new(&asset.file_path).exists());
        }
        for clip in imported.project.timeline.tracks[0].clips.iter() {
            assert!(imported.project.find_media_asset(&clip.asset_id).is_some());
            assert!(!ids.contains(&clip.asset_id));
        }
        assert_eq!(imported.restored_asset_ids.len(), 3);
        for id in &imported.restored_asset_ids {
            assert!(!ids.contains(id));
        }
    }

    #[test]
    fn import_refuses_to_overwrite_existing_project_file() {
        let dir = tempfile::tempdir().unwrap();
        let (project, _ids) = fixture_project(dir.path());
        let archive_path = dir.path().join("fixture.zip");
        export_archive(&project, &archive_path).unwrap();
        let dest = dir.path().join("library");
        std::fs::create_dir_all(&dest).unwrap();
        std::fs::write(dest.join(format!("{}.epp", project.id)), b"existing").unwrap();

        let error = import_archive(&archive_path, &dest, None).unwrap_err();
        assert!(error.contains("already exists"), "{error}");
        // Existing file untouched, no media dir created.
        assert_eq!(
            std::fs::read(dest.join(format!("{}.epp", project.id))).unwrap(),
            b"existing"
        );
        assert!(!dest.join(&project.id).exists());
    }

    #[test]
    fn missing_media_is_reported_not_fatal() {
        let dir = tempfile::tempdir().unwrap();
        let (mut project, ids) = fixture_project(dir.path());
        let mut ghost = MediaAsset::new(
            dir.path().join("gone.mp4").to_str().unwrap(),
            MediaType::Video,
        );
        ghost.id = "ghost-asset".into();
        project.add_media_asset(ghost);

        let archive_path = dir.path().join("fixture.zip");
        let manifest = export_archive(&project, &archive_path).unwrap();
        assert_eq!(manifest.missing_asset_ids, vec!["ghost-asset".to_string()]);
        assert_eq!(manifest.assets.len(), 3);
        assert!(ids.len() == 3);

        let dest = dir.path().join("library");
        std::fs::create_dir_all(&dest).unwrap();
        let imported = import_archive(&archive_path, &dest, None).unwrap();
        assert_eq!(imported.missing_asset_ids, vec!["ghost-asset".to_string()]);
        assert_eq!(imported.restored_asset_ids.len(), 3);
    }

    #[test]
    fn corrupt_media_fails_crc_check_and_rolls_back() {
        let dir = tempfile::tempdir().unwrap();
        let (project, _ids) = fixture_project(dir.path());
        let archive_path = dir.path().join("fixture.zip");
        let manifest = export_archive(&project, &archive_path).unwrap();

        // Rebuild the zip with one tampered media byte.
        let tampered = dir.path().join("tampered.zip");
        {
            let file = std::fs::File::create(&tampered).unwrap();
            let mut zip = zip::ZipWriter::new(file);
            let options = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Stored);
            let source = std::fs::File::open(&archive_path).unwrap();
            let mut source_archive = zip::ZipArchive::new(source).unwrap();
            for i in 0..source_archive.len() {
                let (name, mut data) = {
                    let mut entry = source_archive.by_index(i).unwrap();
                    let mut bytes = Vec::new();
                    entry.read_to_end(&mut bytes).unwrap();
                    (entry.name().to_string(), bytes)
                };
                if name == manifest.assets[0].archive_path {
                    data[0] ^= 0xFF;
                }
                zip.start_file(name, options).unwrap();
                zip.write_all(&data).unwrap();
            }
            zip.finish().unwrap();
        }

        let dest = dir.path().join("library");
        std::fs::create_dir_all(&dest).unwrap();
        let error = import_archive(&tampered, &dest, None).unwrap_err();
        assert!(error.contains("CRC32"), "{error}");
        assert!(!dest.join(format!("{}.epp", project.id)).exists());
        assert!(!dest.join(&project.id).exists());
    }

    #[test]
    fn unsafe_manifest_paths_are_rejected_on_inspect() {
        let dir = tempfile::tempdir().unwrap();
        let evil = dir.path().join("evil.zip");
        let manifest = ArchiveManifest {
            format: ARCHIVE_FORMAT.to_string(),
            version: ARCHIVE_VERSION,
            app_version: "0.1.0".into(),
            exported_at: "2026-01-01T00:00:00Z".into(),
            exported_at_ms: 0,
            project: ArchiveProjectInfo {
                id: "evil".into(),
                name: "Evil".into(),
                width: 16,
                height: 16,
                fps: 30.0,
                duration_ms: 0,
            },
            assets: vec![ArchiveAssetEntry {
                asset_id: "a".into(),
                archive_path: "../escape.mp4".into(),
                file_name: "escape.mp4".into(),
                file_path_original: "/x".into(),
                size_bytes: 1,
                crc32: "00000000".into(),
                media_type: "video".into(),
            }],
            missing_asset_ids: vec![],
            epp_crc32: "00000000".into(),
            thumbnails_included: false,
        };
        let file = std::fs::File::create(&evil).unwrap();
        let mut zip = zip::ZipWriter::new(file);
        zip.start_file(
            "manifest.json",
            zip::write::SimpleFileOptions::default(),
        )
        .unwrap();
        zip.write_all(serde_json::to_string_pretty(&manifest).unwrap().as_bytes())
            .unwrap();
        zip.finish().unwrap();

        let error = inspect_archive(&evil).unwrap_err();
        assert!(error.contains("Unsafe"), "{error}");
        let dest = dir.path().join("library");
        std::fs::create_dir_all(&dest).unwrap();
        assert!(import_archive(&evil, &dest, None).is_err());
    }

    #[test]
    fn inspect_reads_manifest_without_restoring() {
        let dir = tempfile::tempdir().unwrap();
        let (project, _ids) = fixture_project(dir.path());
        let archive_path = dir.path().join("fixture.zip");
        export_archive(&project, &archive_path).unwrap();
        let manifest = inspect_archive(&archive_path).unwrap();
        assert_eq!(manifest.project.name, "Archive Fixture");
        assert_eq!(manifest.project.id, project.id);
        assert_eq!(manifest.assets.len(), 3);
    }
}
