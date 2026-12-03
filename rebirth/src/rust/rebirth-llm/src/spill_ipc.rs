//! Encode the seven trace columns with nanoarrow's IPC encoder. Each call
//! borrows its inputs and releases its complete C workspace before file I/O.
use crate::live_state::trace_error;
use crate::{CaptureRow, RebirthError};
use std::io::Write;

pub(crate) type Metadata = Vec<(&'static str, String)>;
pub(crate) const RECORD_FRAME: usize = 512;
const SCRATCH: usize = 64 * 1024;
const BUFFER_COUNT: usize = 16;

#[repr(C)]
#[derive(Clone, Copy)]
struct Bytes {
    data: *const u8,
    length: i64,
}
impl From<&[u8]> for Bytes {
    fn from(data: &[u8]) -> Self {
        Self {
            data: data.as_ptr(),
            length: data.len() as i64,
        }
    }
}
#[repr(C)]
struct Output {
    data: *mut u8,
    capacity: i64,
    length: i64,
}
impl From<&mut [u8]> for Output {
    fn from(data: &mut [u8]) -> Self {
        Self {
            data: data.as_mut_ptr(),
            capacity: data.len() as i64,
            length: 0,
        }
    }
}
#[repr(C)]
struct Message {
    frame: Output,
    body: Output,
    metadata: *const Bytes,
    n_metadata: usize,
    buffers: *const Bytes,
    rows: i64,
    null_tokens: i64,
}
extern "C" {
    fn relm_ipc_encode(
        message: *mut Message,
        workspace: *mut u8,
        capacity: usize,
        used: *mut usize,
    ) -> i32;
}
fn too_large() -> RebirthError {
    trace_error("Spill IPC size exceeds its supported range")
}
fn zeros(n: usize) -> Result<Vec<u8>, RebirthError> {
    let mut buffer = Vec::new();
    buffer
        .try_reserve_exact(n)
        .map_err(|_| trace_error("Could not allocate spill IPC workspace"))?;
    buffer.resize(n, 0);
    Ok(buffer)
}
fn run(message: &mut Message, workspace: &mut [u8]) -> Result<(), RebirthError> {
    let mut used = 0;
    // SAFETY: both callers keep their metadata or all 16 column slices and both
    // output buffers live throughout this synchronous call. The encoder stores
    // no pointer after returning and never calls R or Rust.
    let status =
        unsafe { relm_ipc_encode(message, workspace.as_mut_ptr(), workspace.len(), &mut used) };
    if status != 0 {
        return Err(trace_error(format!(
            "Could not encode the Arrow spill message (native status {status})"
        )));
    }
    if used > workspace.len()
        || !(0..=message.frame.capacity).contains(&message.frame.length)
        || !(0..=message.body.capacity).contains(&message.body.length)
    {
        return Err(trace_error(
            "Spill IPC encoder returned an invalid buffer length",
        ));
    }
    Ok(())
}
pub(crate) fn schema_sizes(meta: &Metadata) -> Result<(usize, usize), RebirthError> {
    let text = meta
        .iter()
        .try_fold(0usize, |n, (k, v)| {
            n.checked_add(k.len())?.checked_add(v.len())
        })
        .ok_or_else(too_large)?;
    // Fixed field/key tables and alignment; strings add their actual byte lengths.
    let frame = 4096usize.checked_add(text).ok_or_else(too_large)?;
    if frame > i32::MAX as usize {
        return Err(too_large());
    }
    // Covers the schema metadata builder, copy, flatcc pages and scratch.
    // The C allocator enforces this capacity at every allocation.
    let scratch = frame
        .checked_mul(16)
        .and_then(|n| n.checked_add(SCRATCH))
        .ok_or_else(too_large)?;
    Ok((frame, scratch))
}
pub(crate) fn write_schema(out: &mut impl Write, meta: &Metadata) -> Result<(), RebirthError> {
    let (frame_cap, scratch_cap) = schema_sizes(meta)?;
    let mut frame = zeros(frame_cap)?;
    let mut scratch = zeros(scratch_cap)?;
    let mut pairs = Vec::new();
    pairs
        .try_reserve_exact(2 * meta.len())
        .map_err(|_| too_large())?;
    for (key, value) in meta {
        pairs.push(Bytes::from(key.as_bytes()));
        pairs.push(Bytes::from(value.as_bytes()));
    }
    let mut msg = Message {
        frame: frame.as_mut_slice().into(),
        body: (&mut [][..]).into(),
        metadata: pairs.as_ptr(),
        n_metadata: meta.len(),
        buffers: std::ptr::null(),
        rows: 0,
        null_tokens: 0,
    };
    run(&mut msg, &mut scratch)?;
    out.write_all(&frame[..msg.frame.length as usize])
        .map_err(io_error)
}
/// Includes any target-specific padding in the two C descriptors per entry.
pub(crate) const fn metadata_descriptor_bytes(entries: usize) -> usize {
    entries * 2 * std::mem::size_of::<Bytes>()
}
pub(crate) const fn record_workspace() -> usize {
    SCRATCH + RECORD_FRAME
}
pub(crate) fn finish(out: &mut impl Write) -> Result<(), RebirthError> {
    out.write_all(&[255, 255, 255, 255, 0, 0, 0, 0])
        .and_then(|()| out.flush())
        .map_err(io_error)
}
fn io_error(e: std::io::Error) -> RebirthError {
    trace_error(format!("Failed to write the Arrow spill file: {e}"))
}

/// Fragment start is the original zero-based neuron offset within its capture.
pub(crate) fn write_batch<'a>(
    out: &mut impl Write,
    parts: impl Iterator<Item = (&'a CaptureRow, usize, &'a [f32])> + Clone,
) -> Result<usize, RebirthError> {
    let (mut n, mut nulls, mut labels, mut components) = (0usize, 0usize, 0usize, 0usize);
    for (row, start, values) in parts.clone() {
        let count = values.len();
        if start
            .checked_add(count)
            .is_none_or(|end| end as u64 > u32::MAX as u64 + 1)
        {
            return Err(too_large());
        }
        n = n.checked_add(count).ok_or_else(too_large)?;
        if let Some(label) = &row.token {
            labels = count
                .checked_mul(label.len())
                .and_then(|x| labels.checked_add(x))
                .ok_or_else(too_large)?;
        } else {
            nulls += count;
        }
        components = count
            .checked_mul(row.component.as_str().len())
            .and_then(|x| components.checked_add(x))
            .ok_or_else(too_large)?;
    }
    if n == 0 {
        return Ok(0);
    }
    if labels > i32::MAX as usize || components > i32::MAX as usize {
        return Err(too_large());
    }
    let ints = n.checked_mul(4).ok_or_else(too_large)?;
    let offsets = ints.checked_add(4).ok_or_else(too_large)?;
    let validity = if nulls == 0 { 0 } else { n.div_ceil(8) };
    // A validity slot for each field. UTF-8 fields also have offsets and data.
    let lengths = [
        0, ints, 0, ints, validity, offsets, labels, 0, ints, 0, offsets, components, 0, ints, 0,
        ints,
    ];
    let mut starts = [0usize; BUFFER_COUNT];
    let mut body_size = 0usize;
    for (i, len) in lengths.iter().enumerate() {
        starts[i] = body_size;
        let padded = len.checked_add(7).ok_or_else(too_large)? / 8 * 8;
        body_size = body_size.checked_add(padded).ok_or_else(too_large)?;
    }
    let mut source = zeros(body_size)?;
    let mut cursor = starts;
    // Offset zero and validity bits are already initialized.
    cursor[5] += 4;
    cursor[10] += 4;
    let mut index = 0;
    for (row, start, values) in parts {
        for (k, v) in values.iter().enumerate() {
            if nulls != 0 && row.token.is_some() {
                source[starts[4] + index / 8] |= 1 << (index % 8);
            }
            let mut append = |slot: usize, data: &[u8]| {
                let pos = cursor[slot];
                source[pos..pos + data.len()].copy_from_slice(data);
                cursor[slot] += data.len();
                cursor[slot] - starts[slot]
            };
            append(1, &row.prompt_id.to_ne_bytes());
            append(3, &row.token_pos.to_ne_bytes());
            let token_end = append(6, row.token.as_deref().unwrap_or("").as_bytes()) as i32;
            append(5, &token_end.to_ne_bytes());
            append(8, &row.layer.to_ne_bytes());
            let component_end = append(11, row.component.as_str().as_bytes()) as i32;
            append(10, &component_end.to_ne_bytes());
            append(13, &((start + k) as u32).to_ne_bytes());
            append(15, &v.to_ne_bytes());
            index += 1;
        }
    }
    let input: [Bytes; BUFFER_COUNT] =
        std::array::from_fn(|i| Bytes::from(&source[starts[i]..starts[i] + lengths[i]]));
    let mut frame = [0u8; RECORD_FRAME];
    let mut body = zeros(body_size)?;
    let mut scratch = zeros(SCRATCH)?;
    let mut msg = Message {
        frame: frame.as_mut_slice().into(),
        body: body.as_mut_slice().into(),
        metadata: std::ptr::null(),
        n_metadata: 0,
        buffers: input.as_ptr(),
        rows: n as i64,
        null_tokens: nulls as i64,
    };
    run(&mut msg, &mut scratch)?;
    if msg.body.length as usize != body_size {
        return Err(trace_error("Unexpected Arrow spill body size"));
    }
    out.write_all(&frame[..msg.frame.length as usize])
        .and_then(|()| out.write_all(&body))
        .map_err(io_error)?;
    Ok(n)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spill_encoder_refuses_an_empty_arena_and_recovers_on_the_same_thread() {
        let mut frame = [0; 4096];
        let mut message = Message {
            frame: frame.as_mut_slice().into(),
            body: (&mut [][..]).into(),
            metadata: std::ptr::null(),
            n_metadata: 0,
            buffers: std::ptr::null(),
            rows: 0,
            null_tokens: 0,
        };
        let error = run(&mut message, &mut []).unwrap_err();
        assert!(matches!(error, RebirthError::Trace { .. }));
        assert_eq!(message.frame.length, 0);
        let mut output = Vec::new();
        write_schema(&mut output, &vec![("relm.spill_format", "1".into())]).unwrap();
        assert_eq!(&output[..4], &[255; 4]);
    }

    #[test]
    fn spill_schema_admits_variable_metadata_at_page_boundaries() {
        for size in [0, 7, 8, 4095, 4096, 4097, 65_536, 1_100_000] {
            let metadata = vec![
                ("relm.spill_format", "1".into()),
                ("relm.trace_id", "x".repeat(size)),
                ("relm.model", "é".repeat(size / 2)),
                ("relm.spec", "s".repeat(size / 3)),
            ];
            let mut out = Vec::new();
            write_schema(&mut out, &metadata).unwrap();
            assert!(out.len() <= schema_sizes(&metadata).unwrap().0);
            assert_eq!(
                out.len(),
                8 + u32::from_le_bytes(out[4..8].try_into().unwrap()) as usize
            );
        }
    }
}
