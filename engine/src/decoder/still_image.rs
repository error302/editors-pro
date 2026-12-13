use image::metadata::Orientation;
use image::{ImageDecoder, ImageFormat, ImageReader, Limits};
use std::collections::HashSet;
use std::io::Cursor;

use super::FrameData;

const MAX_IMAGE_DIMENSION: u32 = 16_384;
const MAX_DECODE_ALLOCATION: u64 = 256 * 1024 * 1024;
const MAX_FRAME_DIMENSION: u32 = 4_096;
/// Upper bound for reading a whole camera RAW file into memory in order to
/// extract its embedded JPEG preview. PhotoLab imports are already capped
/// at 128 MB in the Dart repository layer; this leaves headroom for the
/// timeline decode path while refusing absurd inputs.
const MAX_RAW_FILE_BYTES: u64 = 256 * 1024 * 1024;
/// Embedded previews are bounded JPEGs; refuse absurd declared lengths.
const MAX_EMBEDDED_JPEG_BYTES: u32 = 64 * 1024 * 1024;
const MAX_TIFF_IFDS: usize = 32;

/// Provenance of a decoded image: `Some(format)` when the pixels came from
/// a camera RAW file's embedded JPEG preview rather than a full decode.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RawSourceInfo {
    pub format: String,
}

pub fn dimensions(path: &str) -> Result<(u32, u32), String> {
    if let Some(format) = detect_raw_format(path)? {
        let extracted = extract_raw_preview(path, &format)?;
        let (width, height) = match extracted.dimensions {
            Some(dims) => dims,
            None => {
                let image = decode_embedded_jpeg(&extracted.jpeg, None)?.0;
                (image.width(), image.height())
            }
        };
        validate_dimensions(width, height)?;
        return Ok(match extracted.orientation {
            Some(Orientation::Rotate90)
            | Some(Orientation::Rotate270)
            | Some(Orientation::Rotate90FlipH)
            | Some(Orientation::Rotate270FlipH) => (height, width),
            _ => (width, height),
        });
    }
    let reader = ImageReader::open(path)
        .map_err(|error| format!("Could not open image: {error}"))?
        .with_guessed_format()
        .map_err(|error| format!("Could not identify image format: {error}"))?;
    let mut decoder = reader
        .into_decoder()
        .map_err(|error| format!("Could not read image metadata: {error}"))?;
    let (width, height) = decoder.dimensions();
    validate_dimensions(width, height)?;
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);

    if matches!(
        orientation,
        Orientation::Rotate90
            | Orientation::Rotate270
            | Orientation::Rotate90FlipH
            | Orientation::Rotate270FlipH
    ) {
        Ok((height, width))
    } else {
        Ok((width, height))
    }
}

fn validate_dimensions(width: u32, height: u32) -> Result<(), String> {
    if width == 0 || height == 0 || width > MAX_IMAGE_DIMENSION || height > MAX_IMAGE_DIMENSION {
        return Err(format!(
            "Image dimensions must be between 1 and {MAX_IMAGE_DIMENSION} pixels"
        ));
    }
    Ok(())
}

pub fn decode(path: &str) -> Result<FrameData, String> {
    let mut image = load_oriented(path, None)?;
    if image.width() > MAX_FRAME_DIMENSION || image.height() > MAX_FRAME_DIMENSION {
        image = image.thumbnail(MAX_FRAME_DIMENSION, MAX_FRAME_DIMENSION);
    }
    let image = image.into_rgba8();
    let (width, height) = image.dimensions();

    Ok(FrameData {
        width,
        height,
        data: image.into_raw(),
        timestamp_ms: 0,
        is_keyframe: true,
        pooled: false,
    })
}

pub(crate) fn load_oriented(
    path: &str,
    max_pixels: Option<u64>,
) -> Result<image::DynamicImage, String> {
    Ok(load_oriented_with_info(path, max_pixels)?.0)
}

/// Like [`load_oriented`], plus the RAW provenance of the pixels when the
/// source was a camera RAW file decoded from its embedded JPEG preview.
/// Non-RAW sources return `None` and are completely untouched.
pub(crate) fn load_oriented_with_info(
    path: &str,
    max_pixels: Option<u64>,
) -> Result<(image::DynamicImage, Option<RawSourceInfo>), String> {
    if let Some(format) = detect_raw_format(path)? {
        let extracted = extract_raw_preview(path, &format)?;
        let (mut image, jpeg_orientation) =
            decode_embedded_jpeg(&extracted.jpeg, max_pixels)?;
        // Embedded previews are usually already oriented and may carry
        // their own EXIF orientation; that wins when present. Otherwise
        // fall back to the RAW file's TIFF orientation tag.
        let orientation = match jpeg_orientation {
            Some(o) if o != Orientation::NoTransforms => o,
            _ => extracted.orientation.unwrap_or(Orientation::NoTransforms),
        };
        image.apply_orientation(orientation);
        return Ok((
            image,
            Some(RawSourceInfo { format: format.to_owned() }),
        ));
    }

    let mut reader = ImageReader::open(path)
        .map_err(|error| format!("Could not open image: {error}"))?
        .with_guessed_format()
        .map_err(|error| format!("Could not identify image format: {error}"))?;

    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_IMAGE_DIMENSION);
    limits.max_image_height = Some(MAX_IMAGE_DIMENSION);
    limits.max_alloc = Some(MAX_DECODE_ALLOCATION);
    reader.limits(limits);

    let mut decoder = reader
        .into_decoder()
        .map_err(|error| format!("Could not read image: {error}"))?;
    let (width, height) = decoder.dimensions();
    validate_dimensions(width, height)?;
    if let Some(limit) = max_pixels {
        if u64::from(width) * u64::from(height) > limit {
            return Err(format!("The photo exceeds the {limit} pixel limit"));
        }
    }
    let orientation = decoder.orientation().unwrap_or(Orientation::NoTransforms);
    let mut image = image::DynamicImage::from_decoder(decoder)
        .map_err(|error| format!("Could not decode image: {error}"))?;
    image.apply_orientation(orientation);
    Ok((image, None))
}

fn decode_embedded_jpeg(
    jpeg: &[u8],
    max_pixels: Option<u64>,
) -> Result<(image::DynamicImage, Option<Orientation>), String> {
    let mut reader = ImageReader::with_format(Cursor::new(jpeg), ImageFormat::Jpeg);
    let mut limits = Limits::default();
    limits.max_image_width = Some(MAX_IMAGE_DIMENSION);
    limits.max_image_height = Some(MAX_IMAGE_DIMENSION);
    limits.max_alloc = Some(MAX_DECODE_ALLOCATION);
    reader.limits(limits);

    let mut decoder = reader
        .into_decoder()
        .map_err(|error| format!("Could not decode embedded JPEG preview: {error}"))?;
    let (width, height) = decoder.dimensions();
    validate_dimensions(width, height)?;
    if let Some(limit) = max_pixels {
        if u64::from(width) * u64::from(height) > limit {
            return Err(format!("The photo exceeds the {limit} pixel limit"));
        }
    }
    let orientation = decoder.orientation().ok();
    let image = image::DynamicImage::from_decoder(decoder)
        .map_err(|error| format!("Could not decode embedded JPEG preview: {error}"))?;
    Ok((image, orientation))
}

// ─── Camera RAW detection ─────────────────────────────────────────────────

/// Extensions whose files are camera RAW despite the TIFF/CR3 containers.
const RAW_EXTENSIONS: [(&str, &str); 9] = [
    ("cr3", "CR3"),
    ("cr2", "CR2"),
    ("nef", "NEF"),
    ("arw", "ARW"),
    ("dng", "DNG"),
    ("orf", "ORF"),
    ("rw2", "RW2"),
    ("raf", "RAF"),
    ("pef", "PEF"),
];

fn detect_raw_format(path: &str) -> Result<Option<&'static str>, String> {
    let extension = std::path::Path::new(path)
        .extension()
        .and_then(|ext| ext.to_str())
        .map(str::to_ascii_lowercase);
    let by_extension = extension.as_deref().and_then(|ext| {
        RAW_EXTENSIONS
            .iter()
            .find(|(raw, _)| *raw == ext)
            .map(|(_, label)| *label)
    });

    // Magic checks cover CR3 files saved without an extension and guard
    // against mislabelled files. Plain .tif/.tiff files are deliberately
    // left to the normal image-crate path.
    let mut header = [0u8; 4096];
    let read = {
        use std::io::Read;
        match std::fs::File::open(path) {
            Ok(mut file) => file.read(&mut header).unwrap_or(0),
            Err(error) => return Err(format!("Could not open image: {error}")),
        }
    };
    let header = &header[..read];

    if is_cr3_container(header) {
        return Ok(Some("CR3"));
    }
    if by_extension.is_some() {
        return Ok(by_extension);
    }
    if is_tiff_header(header) && extension.is_none() {
        return Ok(Some("TIFF"));
    }
    Ok(None)
}

fn is_tiff_header(bytes: &[u8]) -> bool {
    bytes.len() >= 4
        && ((&bytes[0..2] == b"II" && u16::from_le_bytes([bytes[2], bytes[3]]) == 42)
            || (&bytes[0..2] == b"MM" && u16::from_be_bytes([bytes[2], bytes[3]]) == 42))
}

fn is_cr3_container(header: &[u8]) -> bool {
    // ISO-BMFF: a leading `ftyp` box whose major brand is `cr3 `.
    let ftyp_cr3 = header.len() >= 12
        && &header[4..8] == b"ftyp"
        && (&header[8..12] == b"cr3 " || &header[8..12] == b"cr3\0");
    // Canon's proprietary uuid box carries the OWN3 marker.
    let own3 = header.windows(4).any(|w| w == b"OWN3");
    ftyp_cr3 || own3
}

// ─── Embedded JPEG preview extraction ─────────────────────────────────────

struct ExtractedPreview {
    jpeg: Vec<u8>,
    dimensions: Option<(u32, u32)>,
    orientation: Option<Orientation>,
}

fn extract_raw_preview(path: &str, format: &str) -> Result<ExtractedPreview, String> {
    let metadata = std::fs::metadata(path)
        .map_err(|error| format!("Could not open image: {error}"))?;
    if metadata.len() > MAX_RAW_FILE_BYTES {
        return Err(raw_preview_error(format));
    }
    let data = std::fs::read(path)
        .map_err(|error| format!("Could not open image: {error}"))?;

    let candidate = find_best_preview(&data, format).ok_or_else(|| raw_preview_error(format))?;
    let jpeg = data[candidate.start..candidate.start + candidate.len].to_vec();
    let dimensions = jpeg_dimensions(&jpeg);
    Ok(ExtractedPreview {
        jpeg,
        dimensions,
        orientation: candidate.orientation,
    })
}

fn raw_preview_error(format: &str) -> String {
    format!(
        "RAW preview not found in this {format} file. PhotoLab edits the \
         camera's embedded JPEG preview for RAW files; export a JPEG or a \
         DNG with a preview from your camera app, or convert the file, \
         then import it again."
    )
}

#[derive(Debug, Clone)]
struct PreviewCandidate {
    start: usize,
    len: usize,
    dimensions: Option<(u32, u32)>,
    orientation: Option<Orientation>,
}

impl PreviewCandidate {
    /// Larger decoded area wins; when no SOF is readable the byte length
    /// is the fallback size signal.
    fn score(&self) -> u64 {
        match self.dimensions {
            Some((w, h)) => u64::from(w) * u64::from(h),
            None => self.len as u64,
        }
    }
}

fn find_best_preview(data: &[u8], format: &str) -> Option<PreviewCandidate> {
    let mut bases = Vec::new();
    if is_tiff_header(data) {
        bases.push(0usize);
    }
    if format == "CR3" {
        // CR3 is an ISO-BMFF container; its TIFF directory (which points
        // at the embedded JPEG previews) sits inside the file rather
        // than at offset 0, so scan for plausible TIFF headers.
        bases.extend(find_tiff_bases(data));
    }
    let mut best: Option<PreviewCandidate> = None;
    for base in bases {
        if let Some(candidate) = best_preview_at_base(data, base) {
            let better = match (&best, &candidate) {
                (None, _) => true,
                (Some(current), next) => next.score() > current.score(),
            };
            if better {
                best = Some(candidate);
            }
        }
    }
    best
}

fn find_tiff_bases(data: &[u8]) -> Vec<usize> {
    let mut bases = Vec::new();
    let mut pos = 0usize;
    while pos + 4 <= data.len() && bases.len() < 64 {
        let rest = &data[pos..];
        let hit = rest.windows(4).position(|w| {
            w == b"II\x2a\0" || w == b"MM\0\x2a"
        });
        match hit {
            Some(offset) => {
                bases.push(pos + offset);
                pos += offset + 4;
            }
            None => break,
        }
    }
    bases
}

fn best_preview_at_base(data: &[u8], base: usize) -> Option<PreviewCandidate> {
    let be = tiff_byte_order(data, base)?;
    let first_ifd = tiff_u32(data, base, base.checked_add(4)?, be)?;
    if first_ifd == 0 {
        return None;
    }
    let mut candidates = Vec::new();
    let mut orientation: Option<Orientation> = None;
    let mut visited: HashSet<u32> = HashSet::new();
    // Walk the main IFD chain first so IFD0's orientation wins, then let
    // SubIFDs / the EXIF IFD contribute further preview candidates.
    let mut chain = Vec::new();
    let mut current = Some(first_ifd);
    while let Some(rel) = current {
        if chain.len() >= MAX_TIFF_IFDS || !visited.insert(rel) {
            break;
        }
        let (next, sub_ifds, exif_ifd) = walk_ifd(
            data,
            base,
            rel,
            be,
            &mut orientation,
            &mut candidates,
        )?;
        for sub in sub_ifds.iter().chain(exif_ifd.iter()) {
            chain.push(*sub);
        }
        current = next.filter(|next| *next != 0);
    }
    let mut queue = chain;
    let mut depth_rounds = 0usize;
    while let Some(rel) = queue.pop() {
        depth_rounds += 1;
        if depth_rounds > MAX_TIFF_IFDS || !visited.insert(rel) {
            continue;
        }
        if let Some((_, sub_ifds, exif_ifd)) =
            walk_ifd(data, base, rel, be, &mut orientation, &mut candidates)
        {
            queue.extend(sub_ifds);
            queue.extend(exif_ifd);
        }
    }

    for candidate in &mut candidates {
        candidate.orientation = orientation;
    }
    candidates.into_iter().max_by_key(|c| c.score())
}

// ─── Minimal TIFF reader (bounds-checked, no allocations beyond results) ──

fn tiff_byte_order(data: &[u8], base: usize) -> Option<bool> {
    let header = data.get(base..base.checked_add(4)?)?;
    if &header[0..2] == b"II" && u16::from_le_bytes([header[2], header[3]]) == 42 {
        Some(false)
    } else if &header[0..2] == b"MM" && u16::from_be_bytes([header[2], header[3]]) == 42 {
        Some(true)
    } else {
        None
    }
}

fn tiff_u16(data: &[u8], _base: usize, abs: usize, be: bool) -> Option<u16> {
    // `abs` is an absolute file offset (callers add `base` to relative
    // TIFF offsets), so a shifted CR3 directory resolves correctly.
    let slice = data.get(abs..abs.checked_add(2)?)?;
    Some(if be {
        u16::from_be_bytes([slice[0], slice[1]])
    } else {
        u16::from_le_bytes([slice[0], slice[1]])
    })
}

fn tiff_u32(data: &[u8], _base: usize, abs: usize, be: bool) -> Option<u32> {
    let slice = data.get(abs..abs.checked_add(2)?.checked_add(2)?)?;
    Some(if be {
        u32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]])
    } else {
        u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]])
    })
}

/// Size in bytes of one value of a TIFF field type (tags 1..=18 subset).
fn tiff_type_size(field_type: u16) -> Option<usize> {
    Some(match field_type {
        1 | 2 | 6 | 7 => 1,        // BYTE, ASCII, SBYTE, UNDEFINED
        3 | 8 => 2,                // SHORT, SSHORT
        4 | 9 | 11 | 13 => 4,      // LONG, SLONG, FLOAT, IFD
        5 | 10 => 8,               // RATIONAL, SRATIONAL
        12 => 8,                   // DOUBLE
        16 | 17 | 18 => 8,         // LONG8, SLONG8, IFD8
        _ => return None,
    })
}

/// Read SHORT/LONG/IFD values of an entry (inline when they fit in the
/// 4-byte value field, otherwise through the offset it holds). Offsets are
/// relative to the TIFF header at `base`.
fn tiff_entry_values(
    data: &[u8],
    base: usize,
    entry_abs: usize,
    be: bool,
) -> Option<Vec<u32>> {
    let field_type = tiff_u16(data, base, entry_abs.checked_add(2)?, be)?;
    let count = tiff_u32(data, base, entry_abs.checked_add(4)?, be)?;
    let unit = tiff_type_size(field_type)?;
    let total = usize::try_from(count).ok()?.checked_mul(unit)?;
    let value_field = entry_abs.checked_add(8)?;
    let values_abs = if total <= 4 {
        value_field
    } else {
        let rel = tiff_u32(data, base, value_field, be)?;
        base.checked_add(rel as usize)?
    };
    let mut values = Vec::new();
    for index in 0..usize::try_from(count).ok()? {
        // Bound total work: real tag arrays here are tiny.
        if index >= 4096 {
            break;
        }
        let at = values_abs.checked_add(index.checked_mul(unit)?)?;
        let value = match field_type {
            3 | 8 => u32::from(tiff_u16(data, base, at, be)?),
            4 | 9 | 13 => tiff_u32(data, base, at, be)?,
            _ => return None,
        };
        values.push(value);
    }
    Some(values)
}

fn add_jpeg_candidate(
    data: &[u8],
    base: usize,
    rel_offset: u32,
    len: u32,
    candidates: &mut Vec<PreviewCandidate>,
) {
    if len < 4 || len > MAX_EMBEDDED_JPEG_BYTES {
        return;
    }
    let Some(start) = base.checked_add(rel_offset as usize) else {
        return;
    };
    let Some(end) = start.checked_add(len as usize) else {
        return;
    };
    let Some(bytes) = data.get(start..end) else {
        return;
    };
    // Only stand-alone JFIF streams qualify. DNG lossless-JPEG strips are
    // raw Huffman-coded tiles without SOI/headers and are rejected here.
    if bytes[0] != 0xFF || bytes[1] != 0xD8 {
        return;
    }
    candidates.push(PreviewCandidate {
        start,
        len: len as usize,
        dimensions: jpeg_dimensions(bytes),
        orientation: None,
    });
}

/// Parse one IFD: harvest its preview candidates (JPEGInterchangeFormat
/// pair, or a single JPEG-compressed strip/tile) and follow-on offsets.
/// Returns (next IFD, SubIFD offsets, EXIF IFD offset).
fn walk_ifd(
    data: &[u8],
    base: usize,
    rel: u32,
    be: bool,
    orientation: &mut Option<Orientation>,
    candidates: &mut Vec<PreviewCandidate>,
) -> Option<(Option<u32>, Vec<u32>, Vec<u32>)> {
    let ifd_abs = base.checked_add(rel as usize)?;
    let count = tiff_u16(data, base, ifd_abs, be)? as usize;
    if count > 1024 {
        return None;
    }
    let mut jpeg_offset: Option<u32> = None;
    let mut jpeg_length: Option<u32> = None;
    let mut compression: Option<u32> = None;
    let mut strip_offsets: Vec<u32> = Vec::new();
    let mut strip_counts: Vec<u32> = Vec::new();
    let mut tile_offsets: Vec<u32> = Vec::new();
    let mut tile_counts: Vec<u32> = Vec::new();
    let mut sub_ifds: Vec<u32> = Vec::new();
    let mut exif_ifd: Vec<u32> = Vec::new();

    for index in 0..count {
        let entry_abs = ifd_abs.checked_add(2)?.checked_add(index.checked_mul(12)?)?;
        let Some(tag) = tiff_u16(data, base, entry_abs, be) else {
            continue;
        };
        let values = tiff_entry_values(data, base, entry_abs, be);
        match tag {
            274 => {
                if orientation.is_none() {
                    if let Some(&value) = values.as_ref().and_then(|v| v.first()) {
                        *orientation = tiff_orientation(value);
                    }
                }
            }
            259 => compression = values.as_ref().and_then(|v| v.first()).copied(),
            273 => strip_offsets = values.unwrap_or_default(),
            279 => strip_counts = values.unwrap_or_default(),
            324 => tile_offsets = values.unwrap_or_default(),
            325 => tile_counts = values.unwrap_or_default(),
            330 => sub_ifds = values.unwrap_or_default(),
            34665 => exif_ifd = values.unwrap_or_default(),
            513 => jpeg_offset = values.as_ref().and_then(|v| v.first()).copied(),
            514 => jpeg_length = values.as_ref().and_then(|v| v.first()).copied(),
            _ => {}
        }
    }

    if let (Some(offset), Some(length)) = (jpeg_offset, jpeg_length) {
        add_jpeg_candidate(data, base, offset, length, candidates);
    } else if compression == Some(7) {
        // TIFF JPEG compression (7): a single strip/tile holding a
        // complete JFIF stream is a usable preview.
        let (offsets, counts) = if !strip_offsets.is_empty() {
            (&strip_offsets, &strip_counts)
        } else {
            (&tile_offsets, &tile_counts)
        };
        if offsets.len() == 1 && counts.len() == 1 {
            add_jpeg_candidate(data, base, offsets[0], counts[0], candidates);
        }
    }

    let next_abs = ifd_abs.checked_add(2)?.checked_add(count.checked_mul(12)?)?;
    let next = tiff_u32(data, base, next_abs, be);
    let nonzero = |v: &Vec<u32>| v.iter().copied().filter(|v| *v != 0).collect();
    Some((next, nonzero(&sub_ifds), nonzero(&exif_ifd)))
}

fn tiff_orientation(value: u32) -> Option<Orientation> {
    u8::try_from(value).ok().and_then(Orientation::from_exif)
}

/// Read (width, height) from the first JPEG SOF0/1/2 marker, if present.
fn jpeg_dimensions(jpeg: &[u8]) -> Option<(u32, u32)> {
    let mut pos = 2usize; // skip SOI
    for _ in 0..256 {
        // Find the next marker prefix, tolerating 0xFF padding.
        if jpeg.get(pos) != Some(&0xFF) {
            // Resynchronise on the next 0xFF.
            pos = jpeg.iter().skip(pos).position(|b| *b == 0xFF).map(|i| i + pos)?;
        }
        while jpeg.get(pos) == Some(&0xFF) {
            pos += 1;
        }
        let marker = *jpeg.get(pos)?;
        pos += 1;
        match marker {
            0xD8 | 0xD9 | 0x01 | 0xD0..=0xD7 => {}
            0xDA => return None, // SOS: scan data reached without SOF
            0xC0 | 0xC1 | 0xC2 => {
                let segment = jpeg.get(pos..pos.checked_add(7)?)?;
                // length(2) precision(1) height(2) width(2), big-endian.
                let height = u16::from_be_bytes([segment[3], segment[4]]) as u32;
                let width = u16::from_be_bytes([segment[5], segment[6]]) as u32;
                return Some((width, height));
            }
            _ => {
                let len_bytes = jpeg.get(pos..pos.checked_add(2)?)?;
                let len = u16::from_be_bytes([len_bytes[0], len_bytes[1]]) as usize;
                if len < 2 {
                    return None;
                }
                pos = pos.checked_add(len)?;
            }
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgba, RgbaImage};

    #[test]
    fn decodes_rgba_pixels_and_reports_dimensions() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("still.png");
        RgbaImage::from_pixel(3, 2, Rgba([12, 34, 56, 255]))
            .save(&path)
            .unwrap();

        assert_eq!(dimensions(path.to_str().unwrap()).unwrap(), (3, 2));
        let frame = decode(path.to_str().unwrap()).unwrap();
        assert_eq!((frame.width, frame.height), (3, 2));
        assert_eq!(frame.data.len(), 3 * 2 * 4);
        assert_eq!(&frame.data[..4], &[12, 34, 56, 255]);
    }

    #[test]
    fn rejects_corrupt_image_data() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("broken.png");
        std::fs::write(&path, b"not an image").unwrap();

        assert!(decode(path.to_str().unwrap()).is_err());
    }

    // ─── Synthetic RAW fixtures ───

    fn tiny_jpeg(width: u32, height: u32, pixel: [u8; 3]) -> Vec<u8> {
        let image = image::RgbImage::from_pixel(width, height, image::Rgb(pixel));
        let mut bytes = Vec::new();
        image
            .write_to(&mut Cursor::new(&mut bytes), ImageFormat::Jpeg)
            .unwrap();
        bytes
    }

    fn put_u16(out: &mut Vec<u8>, at: usize, value: u16, be: bool) {
        let bytes = if be { value.to_be_bytes() } else { value.to_le_bytes() };
        out[at..at + 2].copy_from_slice(&bytes);
    }

    fn put_u32(out: &mut Vec<u8>, at: usize, value: u32, be: bool) {
        let bytes = if be { value.to_be_bytes() } else { value.to_le_bytes() };
        out[at..at + 4].copy_from_slice(&bytes);
    }

    fn entry(out: &mut Vec<u8>, at: usize, tag: u16, field_type: u16, count: u32, value: u32, be: bool) {
        put_u16(out, at, tag, be);
        put_u16(out, at + 2, field_type, be);
        put_u32(out, at + 4, count, be);
        put_u32(out, at + 8, value, be);
    }

    /// Straight-line builder used by most tests (single IFD0, correct
    /// 513+514 pair, caller chooses byte order and orientation).
    fn simple_tiff(be: bool, orientation: u16, jpeg: &[u8]) -> Vec<u8> {
        // header(8) + count(2) + 5 entries * 12 + next(4) = 74
        let jpeg_offset = 74usize;
        let mut out = vec![0u8; jpeg_offset + jpeg.len()];
        out[0..2].copy_from_slice(if be { b"MM" } else { b"II" });
        put_u16(&mut out, 2, 42, be);
        put_u32(&mut out, 4, 8, be);
        put_u16(&mut out, 8, 5, be);
        let mut at = 10usize;
        entry(&mut out, at, 256, 4, 1, 6000, be);
        at += 12;
        entry(&mut out, at, 257, 4, 1, 4000, be);
        at += 12;
        entry(&mut out, at, 274, 3, 1, u32::from(orientation), be);
        at += 12;
        entry(&mut out, at, 513, 4, 1, jpeg_offset as u32, be);
        at += 12;
        entry(&mut out, at, 514, 4, 1, jpeg.len() as u32, be);
        out[jpeg_offset..].copy_from_slice(jpeg);
        out
    }

    #[test]
    fn raw_tiff_preview_le_decodes_and_rotates_by_orientation() {
        let dir = tempfile::tempdir().unwrap();
        let jpeg = tiny_jpeg(3, 2, [200, 30, 30]);
        let path = dir.path().join("IMG_0001.NEF");
        std::fs::write(&path, simple_tiff(false, 6, &jpeg)).unwrap();

        // Orientation 6 (rotate 90 CW) swaps the 3x2 preview to 2x3.
        assert_eq!(dimensions(path.to_str().unwrap()).unwrap(), (2, 3));
        let (image, info) = load_oriented_with_info(path.to_str().unwrap(), None).unwrap();
        assert_eq!((image.width(), image.height()), (2, 3));
        assert_eq!(info.map(|i| i.format), Some("NEF".to_owned()));
        let pixel = image.to_rgb8().get_pixel(0, 0).0;
        assert!(pixel[0] > 150 && pixel[1] < 100, "preview pixels survive");
    }

    #[test]
    fn raw_tiff_preview_be_decodes() {
        let dir = tempfile::tempdir().unwrap();
        let jpeg = tiny_jpeg(4, 4, [10, 20, 230]);
        let path = dir.path().join("DSC1.ARW");
        std::fs::write(&path, simple_tiff(true, 1, &jpeg)).unwrap();

        assert_eq!(dimensions(path.to_str().unwrap()).unwrap(), (4, 4));
        let (image, info) = load_oriented_with_info(path.to_str().unwrap(), None).unwrap();
        assert_eq!(info.map(|i| i.format), Some("ARW".to_owned()));
        let pixel = image.to_rgb8().get_pixel(0, 0).0;
        assert!(pixel[2] > 150);
    }

    #[test]
    fn raw_tiff_without_preview_is_an_honest_error() {
        let dir = tempfile::tempdir().unwrap();
        // TIFF with dimensions but no JPEGInterchangeFormat at all.
        let mut out = vec![0u8; 8 + 2 + 2 * 12 + 4];
        out[0..2].copy_from_slice(b"II");
        put_u16(&mut out, 2, 42, false);
        put_u32(&mut out, 4, 8, false);
        put_u16(&mut out, 8, 2, false);
        entry(&mut out, 10, 256, 4, 1, 6000, false);
        entry(&mut out, 22, 257, 4, 1, 4000, false);
        let path = dir.path().join("strip_only.DNG");
        std::fs::write(&path, &out).unwrap();

        let error = load_oriented(path.to_str().unwrap(), None).unwrap_err();
        assert!(error.contains("DNG"), "error names the format: {error}");
        assert!(error.contains("preview"), "error is honest: {error}");
    }

    #[test]
    fn raw_tiff_out_of_bounds_preview_is_rejected_not_panicked() {
        let dir = tempfile::tempdir().unwrap();
        let mut tiff = simple_tiff(false, 1, &tiny_jpeg(2, 2, [1, 2, 3]));
        // Corrupt JPEGInterchangeFormatLength far beyond EOF.
        // Entry 5 (tag 514) value field sits at 10 + 4*12 + 8 = 66.
        put_u32(&mut tiff, 66, 999_999, false);
        let path = dir.path().join("bad.ORF");
        std::fs::write(&path, &tiff).unwrap();
        assert!(load_oriented(path.to_str().unwrap(), None).is_err());
    }

    #[test]
    fn raw_jpeg_compressed_single_strip_counts_as_preview() {
        let dir = tempfile::tempdir().unwrap();
        let jpeg = tiny_jpeg(5, 3, [0, 180, 0]);
        // header(8) + count(2) + 5 entries * 12 + next(4) = 74
        let jpeg_offset = 74usize;
        let mut out = vec![0u8; jpeg_offset + jpeg.len()];
        out[0..2].copy_from_slice(b"II");
        put_u16(&mut out, 2, 42, false);
        put_u32(&mut out, 4, 8, false);
        put_u16(&mut out, 8, 5, false);
        let mut at = 10usize;
        entry(&mut out, at, 259, 3, 1, 7, false); // Compression = JPEG
        at += 12;
        entry(&mut out, at, 262, 3, 1, 1, false); // Photometric = YCbCr-ish
        at += 12;
        entry(&mut out, at, 273, 4, 1, jpeg_offset as u32, false);
        at += 12;
        entry(&mut out, at, 279, 4, 1, jpeg.len() as u32, false);
        at += 12;
        entry(&mut out, at, 274, 3, 1, 1, false);
        out[jpeg_offset..].copy_from_slice(&jpeg);
        let path = dir.path().join("IMG_2.RW2");
        std::fs::write(&path, &out).unwrap();

        let (image, info) = load_oriented_with_info(path.to_str().unwrap(), None).unwrap();
        assert_eq!((image.width(), image.height()), (5, 3));
        assert_eq!(info.map(|i| i.format), Some("RW2".to_owned()));
    }

    #[test]
    fn cr3_container_finds_embedded_tiff_preview() {
        let dir = tempfile::tempdir().unwrap();
        let jpeg = tiny_jpeg(6, 2, [90, 90, 90]);
        // Fabricated BMFF: size + 'ftyp' + major brand 'cr3 ' + OWN3
        // marker, padded to 64 bytes, then a standalone LE TIFF whose
        // offsets are relative to its own header at byte 64.
        let mut file = Vec::new();
        file.extend_from_slice(&24u32.to_be_bytes());
        file.extend_from_slice(b"ftypcr3 ");
        file.extend_from_slice(b"OWN3");
        file.resize(64, 0);
        file.extend_from_slice(&simple_tiff(false, 1, &jpeg));
        let path = dir.path().join("IMG_0001.CR3");
        std::fs::write(&path, &file).unwrap();

        let (image, info) = load_oriented_with_info(path.to_str().unwrap(), None).unwrap();
        assert_eq!((image.width(), image.height()), (6, 2));
        assert_eq!(info.map(|i| i.format), Some("CR3".to_owned()));
    }

    #[test]
    fn largest_preview_wins_across_subifds() {
        let dir = tempfile::tempdir().unwrap();
        let small = tiny_jpeg(2, 2, [255, 0, 0]);
        let big = tiny_jpeg(8, 4, [0, 0, 255]);
        // Layout: header(8) IFD0(count2 + 256/… ) … build explicitly:
        // IFD0 at 8: count=3 (513,514,330) -> ends 8+2+36+4=50
        // SubIFD at 50: count=3 (513,514,274) -> ends 50+2+36+4=92
        // small jpeg at 92, big jpeg right after.
        let small_off = 92usize;
        let big_off = small_off + small.len();
        let mut out = vec![0u8; big_off + big.len()];
        out[0..2].copy_from_slice(b"II");
        put_u16(&mut out, 2, 42, false);
        put_u32(&mut out, 4, 8, false);
        put_u16(&mut out, 8, 3, false);
        entry(&mut out, 10, 513, 4, 1, small_off as u32, false);
        entry(&mut out, 22, 514, 4, 1, small.len() as u32, false);
        entry(&mut out, 34, 330, 4, 1, 50, false); // SubIFDs -> 50
        put_u16(&mut out, 50, 3, false);
        entry(&mut out, 52, 513, 4, 1, big_off as u32, false);
        entry(&mut out, 64, 514, 4, 1, big.len() as u32, false);
        entry(&mut out, 76, 274, 3, 1, 1, false);
        out[small_off..small_off + small.len()].copy_from_slice(&small);
        out[big_off..].copy_from_slice(&big);
        let path = dir.path().join("DSC_3.NEF");
        std::fs::write(&path, &out).unwrap();

        let (image, _) = load_oriented_with_info(path.to_str().unwrap(), None).unwrap();
        assert_eq!((image.width(), image.height()), (8, 4));
        let pixel = image.to_rgb8().get_pixel(0, 0).0;
        assert!(pixel[2] > 150, "the larger SubIFD preview was chosen");
    }

    #[test]
    fn jpeg_dimensions_reads_sof() {
        let jpeg = tiny_jpeg(17, 9, [1, 1, 1]);
        assert_eq!(jpeg_dimensions(&jpeg), Some((17, 9)));
        assert_eq!(jpeg_dimensions(&[0xFF, 0xD8, 0xFF, 0xD9]), None);
    }

    #[test]
    fn photo_probe_flags_raw_preview() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("probe.PEF");
        std::fs::write(&path, simple_tiff(false, 1, &tiny_jpeg(4, 3, [7, 7, 7]))).unwrap();
        let probe = crate::photo_lab::probe(path.to_str().unwrap()).unwrap();
        assert_eq!((probe.width, probe.height), (4, 3));
        assert!(probe.is_raw_preview);
        assert_eq!(probe.raw_format.as_deref(), Some("PEF"));
        let json = serde_json::to_value(&probe).unwrap();
        assert_eq!(json["is_raw_preview"], serde_json::json!(true));
        assert_eq!(json["raw_format"], serde_json::json!("PEF"));

        // A normal photo carries no RAW honesty flags.
        let png = dir.path().join("plain.png");
        RgbaImage::from_pixel(2, 2, Rgba([0, 0, 0, 255])).save(&png).unwrap();
        let plain = crate::photo_lab::probe(png.to_str().unwrap()).unwrap();
        assert!(!plain.is_raw_preview);
        assert!(plain.raw_format.is_none());
        let plain_json = serde_json::to_value(&plain).unwrap();
        assert!(plain_json.get("is_raw_preview").is_none());
    }
}
