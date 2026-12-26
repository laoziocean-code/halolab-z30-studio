//! `0x5047` ('GP') binary pose table encoder, parser, and safety validator.
//!
//! Wire format matches `wonder-lantern-z30/src/z30_extensions/host/pose_guide.py`
//! and `docs/file-formats.md`.

pub mod extract;

pub const TABLE_MAGIC: u16 = 0x5047; // 'GP'
pub const COORD_MAX: u16 = 1000;
pub const MAX_POSE_FILE_BYTES: usize = 65_536;
pub const MAX_POSE_COUNT: usize = 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Segment {
    pub x0: u16,
    pub y0: u16,
    pub x1: u16,
    pub y1: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PoseTable {
    pub poses: Vec<Vec<Segment>>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PoseError {
    FileSizeOutOfBounds(usize),
    InvalidMagic(u16),
    InvalidPoseCount(usize),
    OffsetOutOfBounds { index: usize, offset: usize },
    UnalignedOffset { index: usize, offset: usize },
    RecordTruncated { index: usize, offset: usize, seg_count: usize },
    CoordOutOfRange { pose: usize, seg: usize, value: u16 },
    TooManyOffsets,
}

fn read_u16(bytes: &[u8], off: usize) -> Option<u16> {
    let slice = bytes.get(off..off + 2)?;
    Some(u16::from_le_bytes([slice[0], slice[1]]))
}

/// Strictly validates and parses a `Z30/POSE.BIN` table.
pub fn parse_pose_table(bytes: &[u8]) -> Result<PoseTable, PoseError> {
    if bytes.len() < 8 || bytes.len() > MAX_POSE_FILE_BYTES {
        return Err(PoseError::FileSizeOutOfBounds(bytes.len()));
    }
    let magic = read_u16(bytes, 0).ok_or(PoseError::FileSizeOutOfBounds(bytes.len()))?;
    if magic != TABLE_MAGIC {
        return Err(PoseError::InvalidMagic(magic));
    }
    let count = read_u16(bytes, 2).ok_or(PoseError::FileSizeOutOfBounds(bytes.len()))? as usize;
    if count == 0 || count > MAX_POSE_COUNT {
        return Err(PoseError::InvalidPoseCount(count));
    }
    let header_end = 4 + count * 2;
    if header_end > bytes.len() {
        return Err(PoseError::FileSizeOutOfBounds(bytes.len()));
    }

    let mut poses = Vec::with_capacity(count);
    for i in 0..count {
        let offset = read_u16(bytes, 4 + i * 2).unwrap() as usize;
        if offset % 2 != 0 {
            return Err(PoseError::UnalignedOffset { index: i, offset });
        }
        if offset < header_end || offset + 4 > bytes.len() {
            return Err(PoseError::OffsetOutOfBounds { index: i, offset });
        }
        let seg_count = read_u16(bytes, offset).unwrap() as usize;
        let rec_end = offset
            .checked_add(4)
            .and_then(|v| v.checked_add(seg_count.saturating_mul(8)))
            .unwrap_or(usize::MAX);
        if rec_end > bytes.len() {
            return Err(PoseError::RecordTruncated {
                index: i,
                offset,
                seg_count,
            });
        }
        let mut segs = Vec::with_capacity(seg_count);
        for s in 0..seg_count {
            let base = offset + 4 + s * 8;
            let x0 = read_u16(bytes, base).unwrap();
            let y0 = read_u16(bytes, base + 2).unwrap();
            let x1 = read_u16(bytes, base + 4).unwrap();
            let y1 = read_u16(bytes, base + 6).unwrap();
            for v in [x0, y0, x1, y1] {
                if v > COORD_MAX {
                    return Err(PoseError::CoordOutOfRange {
                        pose: i,
                        seg: s,
                        value: v,
                    });
                }
            }
            segs.push(Segment { x0, y0, x1, y1 });
        }
        poses.push(segs);
    }
    Ok(PoseTable { poses })
}

/// Encodes a `PoseTable` into little-endian `0x5047` wire format.
pub fn encode_pose_table(table: &PoseTable) -> Result<Vec<u8>, PoseError> {
    let count = table.poses.len();
    if count == 0 || count > MAX_POSE_COUNT {
        return Err(PoseError::InvalidPoseCount(count));
    }
    let header_len = 4 + count * 2;
    let mut body = Vec::new();
    let mut offsets = Vec::with_capacity(count);
    for (p_idx, segs) in table.poses.iter().enumerate() {
        let abs_off = header_len + body.len();
        if abs_off > u16::MAX as usize {
            return Err(PoseError::TooManyOffsets);
        }
        offsets.push(abs_off as u16);
        body.extend_from_slice(&(segs.len() as u16).to_le_bytes());
        body.extend_from_slice(&0u16.to_le_bytes()); // pad
        for (s_idx, seg) in segs.iter().enumerate() {
            for v in [seg.x0, seg.y0, seg.x1, seg.y1] {
                if v > COORD_MAX {
                    return Err(PoseError::CoordOutOfRange {
                        pose: p_idx,
                        seg: s_idx,
                        value: v,
                    });
                }
                body.extend_from_slice(&v.to_le_bytes());
            }
        }
    }
    let total = header_len + body.len();
    if total > MAX_POSE_FILE_BYTES {
        return Err(PoseError::FileSizeOutOfBounds(total));
    }
    let mut out = Vec::with_capacity(total);
    out.extend_from_slice(&TABLE_MAGIC.to_le_bytes());
    out.extend_from_slice(&(count as u16).to_le_bytes());
    for off in offsets {
        out.extend_from_slice(&off.to_le_bytes());
    }
    out.extend_from_slice(&body);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_and_golden_fixture() {
        let bytes = include_bytes!("../../../../fixtures/golden_pose_table.bin");
        let parsed = parse_pose_table(bytes).expect("golden pose table must parse");
        assert_eq!(parsed.poses.len(), 30);
        let reencoded = encode_pose_table(&parsed).expect("must re-encode");
        assert_eq!(reencoded.as_slice(), bytes);
    }

    #[test]
    fn rejects_bad_magic_and_truncated_record() {
        let mut bad = vec![0u8; 16];
        bad[0..2].copy_from_slice(&0x1234u16.to_le_bytes());
        assert_eq!(parse_pose_table(&bad), Err(PoseError::InvalidMagic(0x1234)));

        let mut trunc = vec![0u8; 12];
        trunc[0..2].copy_from_slice(&TABLE_MAGIC.to_le_bytes());
        trunc[2..4].copy_from_slice(&1u16.to_le_bytes());
        trunc[4..6].copy_from_slice(&6u16.to_le_bytes());
        trunc[6..8].copy_from_slice(&10u16.to_le_bytes()); // claims 10 segs (80 B)
        assert!(matches!(
            parse_pose_table(&trunc),
            Err(PoseError::RecordTruncated { .. })
        ));
    }
}
