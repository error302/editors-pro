//! .epp format - Custom project file format
//!
//! The .epp (EDITORS-PRO Project) format is a zipped JSON structure
//! that contains all project data including timeline, media references,
//! and settings. Designed for version compatibility and migration.
//!
//! ## File Structure
//!
//! ```text
//! project.epp (ZIP archive)
//! ├── project.json    — Serialized project data
//! └── manifest.json   — Version, checksums, metadata
//! ```

use serde::{Deserialize, Serialize};
use std::io::{Read as IoRead, Write as IoWrite};
use std::path::Path;

use super::Project;

/// Current format version
const FORMAT_VERSION: u32 = 1;

/// The .epp file format structure
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EppFormat {
    /// Format version for migration support
    pub version: u32,
    /// The project data
    pub project: Project,
    /// Format-specific metadata
    pub metadata: EppMetadata,
}

/// Metadata about the .epp file itself
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EppMetadata {
    pub created_with: String,
    pub created_at: i64,
    /// CRC32 checksum of the project.json content for integrity verification.
    /// Populated on save; `None` for legacy files that predate checksum support.
    pub checksum: Option<String>,
    /// Modified timestamp (set on save)
    pub modified_at: Option<i64>,
}

/// Manifest file stored alongside project.json in the .epp archive
#[derive(Debug, Clone, Serialize, Deserialize)]
struct EppManifest {
    /// Format version
    version: u32,
    /// CRC32 checksum of project.json
    checksum: String,
    /// Engine version that created the file
    engine_version: String,
    /// File size of project.json in bytes
    data_size: u64,
}

/// Compute a CRC32 checksum of the given data and return it as a
/// zero-padded 8-character lowercase hex string (e.g. `"cbf43926"`).
///
/// Uses the `crc32fast` crate which implements the standard
/// Ethernet/ZIP polynomial (ISO 3309 / ITU-T V.42).
pub fn compute_checksum(data: &[u8]) -> String {
    format!("{:08x}", crc32fast::hash(data))
}

impl EppFormat {
    /// Create an EppFormat from a Project
    pub fn from_project(project: &Project) -> Self {
        Self {
            version: FORMAT_VERSION,
            project: project.clone(),
            metadata: EppMetadata {
                created_with: format!("EDITORS-PRO Engine v{}", env!("CARGO_PKG_VERSION")),
                created_at: chrono::Utc::now().timestamp_millis(),
                checksum: None,
                modified_at: None,
            },
        }
    }

    /// Convert back to a Project
    pub fn to_project(self) -> Project {
        self.project
    }

    /// Save the project to a .epp file (zipped JSON with CRC32 manifest)
    pub fn save(&self, path: &Path) -> Result<(), String> {
        let json = serde_json::to_string_pretty(self)
            .map_err(|e| format!("Serialization failed: {}", e))?;

        // Compute CRC32 of project data
        let checksum = compute_checksum(json.as_bytes());
        let data_size = json.len() as u64;

        // Create the manifest
        let manifest = EppManifest {
            version: FORMAT_VERSION,
            checksum: checksum.clone(),
            engine_version: env!("CARGO_PKG_VERSION").to_string(),
            data_size,
        };
        let manifest_json = serde_json::to_string_pretty(&manifest)
            .map_err(|e| format!("Manifest serialization failed: {}", e))?;

        // Atomic write: write to a uniquely named temp file in the same
        // directory, fsync, then rename over the destination. A unique
        // name (pid + uuid) means two overlapping saves to the same path
        // can never share a half-written temp file; a kill mid-save
        // leaves either the old .epp or a complete new one, never a
        // truncated destination.
        let file_stem = path
            .file_stem()
            .map(|s| s.to_string_lossy().into_owned())
            .unwrap_or_else(|| "project".to_string());
        let temp_path = path.with_file_name(format!(
            "{}.{}.{}.epp.tmp",
            file_stem,
            std::process::id(),
            uuid::Uuid::new_v4()
        ));
        // Best-effort sweep of the legacy deterministic temp name left by
        // a killed save from an older build.
        let _ = std::fs::remove_file(path.with_extension("epp.tmp"));

        let write_result = (|| -> Result<(), String> {
            let file = std::fs::File::create(&temp_path)
                .map_err(|e| format!("Failed to create temp file: {}", e))?;
            let mut zip = zip::ZipWriter::new(file);
            let options = zip::write::SimpleFileOptions::default()
                .compression_method(zip::CompressionMethod::Deflated);

            // Write project data
            zip.start_file("project.json", options)
                .map_err(|e| format!("Failed to create project.json entry: {}", e))?;
            zip.write_all(json.as_bytes())
                .map_err(|e| format!("Failed to write project.json: {}", e))?;

            // Write manifest
            zip.start_file("manifest.json", options)
                .map_err(|e| format!("Failed to create manifest.json entry: {}", e))?;
            zip.write_all(manifest_json.as_bytes())
                .map_err(|e| format!("Failed to write manifest.json: {}", e))?;

            let finished = zip
                .finish()
                .map_err(|e| format!("Failed to finalize zip: {}", e))?;
            // Flush the archive bytes to storage before the rename so a
            // power loss cannot publish a zero-length/partial .epp.
            finished
                .sync_all()
                .map_err(|e| format!("Failed to flush project file: {}", e))?;
            Ok(())
        })();
        if let Err(error) = write_result {
            let _ = std::fs::remove_file(&temp_path);
            return Err(error);
        }

        // Atomic rename
        std::fs::rename(&temp_path, path)
            .map_err(|e| format!("Failed to rename temp file: {}", e))?;

        log::info!(
            "Project saved as .epp to {:?} (CRC32: {}, {} bytes)",
            path, checksum, data_size
        );
        Ok(())
    }

    /// Load a project from a .epp file (zipped JSON with CRC32 verification)
    pub fn load(path: &Path) -> Result<Self, String> {
        let file = std::fs::File::open(path)
            .map_err(|e| format!("Failed to open file: {}", e))?;
        let mut archive = zip::ZipArchive::new(file)
            .map_err(|e| format!("Failed to read zip archive: {}", e))?;

        // Read project data
        let mut json = String::new();
        {
            let mut project_file = archive.by_name("project.json")
                .map_err(|e| format!("Failed to find project.json in archive: {}", e))?;
            project_file.read_to_string(&mut json)
                .map_err(|e| format!("Failed to read project.json: {}", e))?;
        }

        // Verify CRC32 checksum if manifest exists
        let actual_checksum = compute_checksum(json.as_bytes());

        if let Ok(mut manifest_file) = archive.by_name("manifest.json") {
            let mut manifest_json = String::new();
            manifest_file.read_to_string(&mut manifest_json)
                .map_err(|e| format!("Failed to read manifest.json: {}", e))?;

            let manifest: EppManifest = serde_json::from_str(&manifest_json)
                .map_err(|e| format!("Failed to parse manifest.json: {}", e))?;

            // Integrity is enforced, not merely logged: a checksum or
            // size mismatch means the bytes on disk are not the bytes that
            // were saved, and silently opening such a project risks
            // editing (and re-saving) corrupted state as if it were the
            // user's work. Legacy archives without a manifest keep the
            // skip-path below.
            let expected_checksum = u32::from_str_radix(&manifest.checksum, 16)
                .map_err(|_| "Corrupt .epp file: manifest checksum is not valid hex".to_string())?;

            let actual_crc32 = u32::from_str_radix(&actual_checksum, 16)
                .unwrap_or(0);

            if actual_crc32 != expected_checksum {
                return Err(format!(
                    "Corrupt .epp file: CRC32 mismatch (manifest {:08x}, data {:08x}). The project file may be damaged.",
                    expected_checksum, actual_crc32
                ));
            }
            log::info!("CRC32 checksum verified: {}", actual_checksum);

            // Verify data size
            if manifest.data_size != json.len() as u64 {
                return Err(format!(
                    "Corrupt .epp file: size mismatch (manifest {} bytes, project data {} bytes)",
                    manifest.data_size,
                    json.len()
                ));
            }
        } else {
            log::info!("No manifest.json found in archive (legacy format), skipping CRC32 check");
        }

        let mut format: EppFormat = serde_json::from_str(&json)
            .map_err(|e| format!("Deserialization failed: {}", e))?;

        // Populate metadata.checksum from the computed value so that
        // the in-memory object knows its integrity status.  For legacy
        // files without a manifest this still gets set so that the next
        // save will embed it.
        format.metadata.checksum = Some(actual_checksum.clone());

        // Check version compatibility
        if format.version > FORMAT_VERSION {
            log::warn!(
                "Project file version {} is newer than engine version {}. Some features may not work.",
                format.version, FORMAT_VERSION
            );
        }

        // Run migrations if needed
        let migrated = Self::migrate(format)?;

        log::info!("Project loaded from .epp file: {:?}", path);
        Ok(migrated)
    }

    /// Migrate project data from older format versions
    fn migrate(format: EppFormat) -> Result<EppFormat, String> {
        match format.version {
            1 => Ok(format), // Current version, no migration needed
            v if v > FORMAT_VERSION => {
                // Future version - try to load with warnings
                log::warn!("Loading project from future format version {}", v);
                Ok(format)
            }
            0 => {
                // Legacy format migration
                log::info!("Migrating project from version 0 to version 1");
                Ok(EppFormat {
                    version: FORMAT_VERSION,
                    project: format.project,
                    metadata: format.metadata,
                })
            }
            _ => Err(format!("Unknown format version: {}", format.version)),
        }
    }

    /// Get the current format version
    pub fn current_version() -> u32 {
        FORMAT_VERSION
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_compute_checksum_empty() {
        let checksum = compute_checksum(b"");
        assert_eq!(checksum, "00000000", "Empty data CRC32 should be 00000000");
    }

    #[test]
    fn test_compute_checksum_known_value() {
        // Standard CRC32 test vector: "123456789" → 0xCBF43926
        let checksum = compute_checksum(b"123456789");
        assert_eq!(checksum, "cbf43926", "CRC32 of '123456789' should be cbf43926");
    }

    #[test]
    fn test_compute_checksum_consistency() {
        let data = b"Hello, EDITORS-PRO!";
        let crc1 = compute_checksum(data);
        let crc2 = compute_checksum(data);
        assert_eq!(crc1, crc2, "CRC32 should be deterministic");
    }

    #[test]
    fn test_compute_checksum_different_data() {
        let crc1 = compute_checksum(b"video");
        let crc2 = compute_checksum(b"audio");
        assert_ne!(crc1, crc2, "Different data should have different CRC32");
    }

    #[test]
    fn test_compute_checksum_format() {
        let checksum = compute_checksum(b"test");
        assert_eq!(checksum.len(), 8, "Checksum should be 8 hex characters");
        assert!(checksum.chars().all(|c| c.is_ascii_hexdigit()),
            "Checksum should be lowercase hex");
    }

    #[test]
    fn test_manifest_serialization() {
        let manifest = EppManifest {
            version: 1,
            checksum: "abcdef01".to_string(),
            engine_version: "0.1.0".to_string(),
            data_size: 1024,
        };
        let json = serde_json::to_string(&manifest).unwrap();
        let deserialized: EppManifest = serde_json::from_str(&json).unwrap();
        assert_eq!(deserialized.version, 1);
        assert_eq!(deserialized.checksum, "abcdef01");
        assert_eq!(deserialized.data_size, 1024);
    }

    fn write_epp_with_manifest(
        path: &std::path::Path,
        project_json: &str,
        manifest_checksum: &str,
        manifest_size: u64,
    ) {
        let manifest = EppManifest {
            version: FORMAT_VERSION,
            checksum: manifest_checksum.to_string(),
            engine_version: env!("CARGO_PKG_VERSION").to_string(),
            data_size: manifest_size,
        };
        let manifest_json = serde_json::to_string_pretty(&manifest).unwrap();
        let file = std::fs::File::create(path).unwrap();
        let mut zip = zip::ZipWriter::new(file);
        let options = zip::write::SimpleFileOptions::default();
        zip.start_file("project.json", options).unwrap();
        zip.write_all(project_json.as_bytes()).unwrap();
        zip.start_file("manifest.json", options).unwrap();
        zip.write_all(manifest_json.as_bytes()).unwrap();
        zip.finish().unwrap();
    }

    #[test]
    fn crc_mismatch_is_an_honest_error_not_a_silent_load() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("corrupt.epp");
        let format = EppFormat::from_project(&super::super::Project::new("CRC victim"));
        let json = serde_json::to_string_pretty(&format).unwrap();
        write_epp_with_manifest(&path, &json, "deadbeef", json.len() as u64);
        let error = EppFormat::load(&path).err().expect("CRC mismatch must fail");
        assert!(error.contains("CRC32 mismatch"), "unexpected error: {error}");
    }

    #[test]
    fn size_mismatch_is_an_honest_error() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("corrupt.epp");
        let format = EppFormat::from_project(&super::super::Project::new("Size victim"));
        let json = serde_json::to_string_pretty(&format).unwrap();
        let checksum = compute_checksum(json.as_bytes());
        write_epp_with_manifest(&path, &json, &checksum, (json.len() + 1) as u64);
        let error = EppFormat::load(&path).err().expect("size mismatch must fail");
        assert!(error.contains("size mismatch"), "unexpected error: {error}");
    }

    #[test]
    fn truncated_epp_fails_without_panicking() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("truncated.epp");
        let format = EppFormat::from_project(&super::super::Project::new("Truncated"));
        format.save(&path).unwrap();
        let bytes = std::fs::read(&path).unwrap();
        std::fs::write(&path, &bytes[..bytes.len() / 2]).unwrap();
        assert!(EppFormat::load(&path).is_err());
    }

    #[test]
    fn save_never_leaves_temp_files_behind() {
        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("clean.epp");
        let format = EppFormat::from_project(&super::super::Project::new("Clean"));
        format.save(&path).unwrap();
        // Overwrite save (the rename-over-existing path) also stays tidy.
        format.save(&path).unwrap();
        let names: Vec<String> = std::fs::read_dir(temp.path())
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(names, vec!["clean.epp".to_string()], "temp files left behind: {names:?}");
        assert!(EppFormat::load(&path).is_ok());
    }
}
