//! Test-side IPC decoding with the Apache nanoarrow reader.
use std::{collections::HashMap, path::Path};
#[repr(C)]
#[derive(Clone, Copy)]
struct Bytes {
    data: *const u8,
    len: i64,
}
impl Bytes {
    fn new(data: &[u8]) -> Self {
        Self {
            data: data.as_ptr(),
            len: data.len() as i64,
        }
    }
    fn copy(self) -> Vec<u8> {
        if self.len == 0 {
            return vec![];
        }
        // SAFETY: the decoder validated the array and the test keeps both the
        // source file and the decoder arena alive until this copy is complete.
        unsafe {
            std::slice::from_raw_parts(self.data, usize::try_from(self.len).unwrap()).to_vec()
        }
    }
}
#[repr(C)]
struct Decoded {
    schema: Bytes,
    record: Bytes,
    metadata: [Bytes; 20],
    columns: [Bytes; 16],
    pairs: i64,
    rows: i64,
    consumed: i64,
}
extern "C" {
    fn relm_test_read_ipc(msg: *mut Decoded, memory: *mut u8, capacity: usize) -> i32;
}
fn decode(schema: &[u8], record: &[u8], scratch: &mut [u8]) -> Decoded {
    let empty = Bytes::new(&[]);
    let mut m = Decoded {
        schema: Bytes::new(schema),
        record: Bytes::new(record),
        metadata: [empty; 20],
        columns: [empty; 16],
        pairs: 0,
        rows: 0,
        consumed: 0,
    };
    // SAFETY: the three buffers are live and disjoint throughout this call.
    let status = unsafe { relm_test_read_ipc(&mut m, scratch.as_mut_ptr(), scratch.len()) };
    assert_eq!(status, 0, "decode spill IPC message");
    m
}
pub struct Batch {
    pub rows: usize,
    columns: [Vec<u8>; 16],
}
impl Batch {
    pub fn integer(&self, slot: usize, i: usize) -> u32 {
        u32::from_ne_bytes(self.columns[slot][4 * i..4 * i + 4].try_into().unwrap())
    }
    pub fn value(&self, i: usize) -> f32 {
        f32::from_bits(self.integer(15, i))
    }
    #[allow(dead_code)]
    pub fn component(&self, i: usize) -> &str {
        let start = self.integer(10, i) as usize;
        let end = self.integer(10, i + 1) as usize;
        std::str::from_utf8(&self.columns[11][start..end]).unwrap()
    }
}
pub fn read(path: impl AsRef<Path>) -> (HashMap<String, String>, Vec<Batch>) {
    let file = std::fs::read(path).unwrap();
    let mut scratch = vec![0; 128 * 1024];
    let schema = decode(&file, &[], &mut scratch);
    let meta = schema.metadata[..schema.pairs as usize * 2]
        .chunks_exact(2)
        .map(|pair| {
            (
                String::from_utf8(pair[0].copy()).unwrap(),
                String::from_utf8(pair[1].copy()).unwrap(),
            )
        })
        .collect();
    let schema_len = usize::try_from(schema.consumed).unwrap();
    let mut remaining = &file[schema_len..];
    let mut batches = Vec::new();
    while remaining != [255, 255, 255, 255, 0, 0, 0, 0] {
        assert!(remaining.len() > 8);
        let m = decode(&file[..schema_len], remaining, &mut scratch);
        batches.push(Batch {
            rows: usize::try_from(m.rows).unwrap(),
            columns: m.columns.map(Bytes::copy),
        });
        remaining = &remaining[usize::try_from(m.consumed).unwrap()..];
    }
    (meta, batches)
}
