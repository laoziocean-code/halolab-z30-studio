//! Binary frame codec and message envelope aligned with PORTRAIT_ENGINE_PROTOCOL.md V1.0.

use std::io::{self, Read, Write};

use crate::json::Value;

pub const PROTOCOL_VERSION: &str = "1.0.0";
pub const MAX_HEADER_BYTES: usize = 16 * 1024 * 1024;
pub const MAX_PAYLOAD_BYTES: usize = 128 * 1024 * 1024;

#[derive(Debug, Clone)]
pub struct Frame {
    pub header: Value,
    pub payload: Vec<u8>,
}

#[allow(dead_code)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorCode {
    ProtocolMismatch,
    InvalidParams,
    SourceNotFound,
    ReadError,
    OutputOverwritesSource,
    ModelMissing,
    ModelHashMismatch,
    GpuOomFallback,
    MemoryPressure,
    Superseded,
    Cancelled,
    InternalError,
}

impl ErrorCode {
    pub fn as_str(self) -> &'static str {
        match self {
            ErrorCode::ProtocolMismatch => "PROTOCOL_MISMATCH",
            ErrorCode::InvalidParams => "INVALID_PARAMS",
            ErrorCode::SourceNotFound => "SOURCE_NOT_FOUND",
            ErrorCode::ReadError => "READ_ERROR",
            ErrorCode::OutputOverwritesSource => "OUTPUT_OVERWRITES_SOURCE",
            ErrorCode::ModelMissing => "MODEL_MISSING",
            ErrorCode::ModelHashMismatch => "MODEL_HASH_MISMATCH",
            ErrorCode::GpuOomFallback => "GPU_OOM_FALLBACK",
            ErrorCode::MemoryPressure => "MEMORY_PRESSURE",
            ErrorCode::Superseded => "SUPERSEDED",
            ErrorCode::Cancelled => "CANCELLED",
            ErrorCode::InternalError => "INTERNAL_ERROR",
        }
    }

    pub fn retryable(self) -> bool {
        matches!(
            self,
            ErrorCode::ModelHashMismatch
                | ErrorCode::GpuOomFallback
                | ErrorCode::MemoryPressure
        )
    }
}

pub fn read_frame<R: Read>(reader: &mut R) -> io::Result<Option<Frame>> {
    let mut len_buf = [0u8; 8];
    match reader.read_exact(&mut len_buf) {
        Ok(()) => {}
        Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(e) => return Err(e),
    }

    let header_len = u32::from_le_bytes([len_buf[0], len_buf[1], len_buf[2], len_buf[3]]) as usize;
    let payload_len = u32::from_le_bytes([len_buf[4], len_buf[5], len_buf[6], len_buf[7]]) as usize;

    if header_len > MAX_HEADER_BYTES || payload_len > MAX_PAYLOAD_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("frame exceeds limits: header={header_len}, payload={payload_len}"),
        ));
    }

    let mut header_bytes = vec![0u8; header_len];
    reader.read_exact(&mut header_bytes)?;
    let header_str = std::str::from_utf8(&header_bytes)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e))?;
    let header = Value::parse(header_str)
        .map_err(|e| io::Error::new(io::ErrorKind::InvalidData, e.to_string()))?;
    if header.as_object().is_none() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "frame header must be a JSON object",
        ));
    }

    let mut payload = vec![0u8; payload_len];
    if payload_len > 0 {
        reader.read_exact(&mut payload)?;
    }

    Ok(Some(Frame { header, payload }))
}

pub fn write_frame<W: Write>(writer: &mut W, header: &Value, payload: &[u8]) -> io::Result<()> {
    let header_str = header.to_json_string();
    let header_bytes = header_str.as_bytes();
    if header_bytes.len() > MAX_HEADER_BYTES || payload.len() > MAX_PAYLOAD_BYTES {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "outgoing frame exceeds size limits",
        ));
    }
    let mut len_buf = [0u8; 8];
    len_buf[0..4].copy_from_slice(&(header_bytes.len() as u32).to_le_bytes());
    len_buf[4..8].copy_from_slice(&(payload.len() as u32).to_le_bytes());
    writer.write_all(&len_buf)?;
    writer.write_all(header_bytes)?;
    if !payload.is_empty() {
        writer.write_all(payload)?;
    }
    writer.flush()
}

pub fn ok_response(request_id: &str, result: Value) -> Value {
    let mut env = Value::object();
    env.insert("protocol", PROTOCOL_VERSION.into());
    env.insert("type", "response".into());
    env.insert("requestId", request_id.into());
    env.insert("ok", true.into());
    env.insert("result", result);
    env.insert("error", Value::Null);
    env
}

pub fn err_response(
    request_id: &str,
    code: ErrorCode,
    message: impl Into<String>,
    detail: Option<Value>,
) -> Value {
    let mut err = Value::object();
    err.insert("code", code.as_str().into());
    err.insert("message", message.into().into());
    err.insert("retryable", code.retryable().into());
    err.insert("detail", detail.unwrap_or_else(Value::object));

    let mut env = Value::object();
    env.insert("protocol", PROTOCOL_VERSION.into());
    env.insert("type", "response".into());
    env.insert("requestId", request_id.into());
    env.insert("ok", false.into());
    env.insert("result", Value::Null);
    env.insert("error", err);
    env
}

pub fn event_envelope(event: &str, job_id: Option<&str>, data: Value) -> Value {
    let mut env = Value::object();
    env.insert("protocol", PROTOCOL_VERSION.into());
    env.insert("type", "event".into());
    env.insert("event", event.into());
    if let Some(jid) = job_id {
        env.insert("jobId", jid.into());
    }
    env.insert("data", data);
    env
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn frame_roundtrip_with_payload() {
        let mut hdr = Value::object();
        hdr.insert("protocol", PROTOCOL_VERSION.into());
        hdr.insert("requestId", "r-1".into());
        let payload = vec![10u8, 20, 30, 255];

        let mut buf = Vec::new();
        write_frame(&mut buf, &hdr, &payload).unwrap();

        let mut cur = Cursor::new(buf);
        let decoded = read_frame(&mut cur).unwrap().unwrap();
        assert_eq!(decoded.header.get("requestId").and_then(Value::as_str), Some("r-1"));
        assert_eq!(decoded.payload, payload);
        assert!(read_frame(&mut cur).unwrap().is_none());
    }

    #[test]
    fn rejects_oversized_header() {
        let mut buf = Vec::new();
        buf.extend_from_slice(&((MAX_HEADER_BYTES as u32) + 1).to_le_bytes());
        buf.extend_from_slice(&0u32.to_le_bytes());
        let mut cur = Cursor::new(buf);
        let err = read_frame(&mut cur).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::InvalidData);
    }

    #[test]
    fn rejects_oversized_payload() {
        let mut buf = Vec::new();
        buf.extend_from_slice(&2u32.to_le_bytes());
        buf.extend_from_slice(&((MAX_PAYLOAD_BYTES as u32) + 1).to_le_bytes());
        let mut cur = Cursor::new(buf);
        let err = read_frame(&mut cur).unwrap_err();
        assert_eq!(err.kind(), io::ErrorKind::InvalidData);
    }
}
