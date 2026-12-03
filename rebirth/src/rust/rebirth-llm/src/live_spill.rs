//! One completed live Arrow stream per source state. Only the generation worker
//! joins this writer. Queue predicates and cancellation use the same mutex.
use crate::live_file::OwnedLiveFile;
use crate::live_state::{
    trace_error, LiveEstimate, LiveRequest, LiveSpillReport, LIVE_BATCH_ROWS, LIVE_SPILL_BYTES,
    LIVE_TRANSPORT_BYTES,
};
use crate::spill_ipc::{self, Metadata};
use crate::{CaptureRow, RebirthError, SpillReport};
use std::collections::VecDeque;
use std::fs::{File, OpenOptions};
use std::io::{self, Write};
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex, PoisonError, Weak};
use std::thread::JoinHandle;

#[derive(Default)]
pub(crate) struct LiveCancel {
    cancelled: std::sync::atomic::AtomicBool,
    writer: Mutex<Option<Weak<Queue>>>,
}
impl LiveCancel {
    pub(crate) fn cancel(&self) {
        self.cancelled
            .store(true, std::sync::atomic::Ordering::Release);
        if let Some(queue) = self
            .writer
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .as_ref()
            .and_then(Weak::upgrade)
        {
            queue.abort();
        }
    }
    pub(crate) fn is_cancelled(&self) -> bool {
        self.cancelled.load(std::sync::atomic::Ordering::Acquire)
    }
    fn register(&self, queue: &Arc<Queue>) {
        let mut registered = self.writer.lock().unwrap_or_else(PoisonError::into_inner);
        *registered = Some(Arc::downgrade(queue));
        if self.is_cancelled() {
            queue.abort();
        }
    }
}
struct QueueState {
    rows: VecDeque<CaptureRow>,
    bytes: usize,
    closed: bool,
    cancelled: bool,
    error: Option<RebirthError>,
}
struct Queue {
    limit: usize,
    #[cfg(test)]
    blocked: Mutex<Option<std::sync::mpsc::Sender<()>>>,
    state: Mutex<QueueState>,
    ready: Condvar,
    space: Condvar,
}
impl Queue {
    fn abort(&self) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .cancelled = true;
        self.ready.notify_all();
        self.space.notify_all();
    }
    fn failure(&self, error: RebirthError) {
        self.state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .error = Some(error);
        self.ready.notify_all();
        self.space.notify_all();
    }
}

struct LimitedFile {
    file: File,
    written: u64,
    limit: u64,
}
impl Write for LimitedFile {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        if (buf.len() as u64)
            .checked_add(self.written)
            .is_none_or(|n| n > self.limit)
        {
            return Err(io::Error::other("live serialized byte limit exceeded"));
        }
        let count = self.file.write(buf)?;
        self.written += count as u64;
        Ok(count)
    }
    fn flush(&mut self) -> io::Result<()> {
        self.file.flush()
    }
}
struct Complete {
    file: OwnedLiveFile,
    rows: u64,
    bytes: u64,
}
pub(crate) struct LiveSpillSink {
    queue: Arc<Queue>,
    handle: Option<JoinHandle<Result<Complete, RebirthError>>>,
    report: Option<LiveSpillReport>,
}

impl LiveSpillSink {
    pub(crate) fn new(
        request: &LiveRequest,
        estimate: &LiveEstimate,
        state_id: usize,
        prompt_count: usize,
        source_pos: u32,
        written: u64,
        cancel: Arc<LiveCancel>,
    ) -> Result<Self, RebirthError> {
        let nonce = format!("{}-{state_id}", request.trace_id)
            .into_boxed_str()
            .into_string();
        let path = PathBuf::from(&request.spill_dir).join(format!("{nonce}.arrow"));
        let file = if let Some(file) = crate::spill_lease::open_managed_spill(&path)? {
            file
        } else {
            std::fs::create_dir_all(&request.spill_dir)
                .map_err(|e| trace_error(format!("Could not create live spill directory: {e}")))?;
            OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(&path)
                .map_err(|e| {
                    trace_error(format!("Could not exclusively create live spill file: {e}"))
                })?
        };
        let owner = OwnedLiveFile::new(&path, &file).map_err(|e| trace_error(e.to_string()))?;
        let spec = request.state_spec(state_id, prompt_count, source_pos, estimate.batch_bytes);
        let schema = schema(
            &nonce,
            &request.model,
            &spec,
            state_id,
            prompt_count,
            source_pos,
            estimate.batch_bytes,
        );
        let rows = VecDeque::with_capacity(64);
        let descriptor_bytes = rows.capacity() * std::mem::size_of::<CaptureRow>();
        let queue = Arc::new(Queue {
            limit: (LIVE_TRANSPORT_BYTES - estimate.capture_control_bytes) as usize,
            #[cfg(test)]
            blocked: Mutex::new(None),
            state: Mutex::new(QueueState {
                rows,
                bytes: descriptor_bytes,
                closed: false,
                cancelled: false,
                error: None,
            }),
            ready: Condvar::new(),
            space: Condvar::new(),
        });
        cancel.register(&queue);
        let worker_queue = queue.clone();
        let maximum_batch = estimate.batch_bytes;
        let record_frame = estimate.record_frame_bytes;
        let maximum_piece = estimate.max_piece_bytes;
        let limit = LIVE_SPILL_BYTES
            .min(estimate.spill_bytes)
            .checked_sub(written)
            .ok_or_else(|| trace_error("live spill byte accounting overflow"))?;
        let handle = std::thread::Builder::new()
            .name("relm-live-spill".into())
            .spawn(move || {
                let result = crate::async_job::catch_background(|| {
                    writer_loop(
                        file,
                        owner,
                        &worker_queue,
                        schema,
                        maximum_batch,
                        record_frame,
                        maximum_piece,
                        limit,
                    )
                })
                .unwrap_or_else(|_| {
                    Err(RebirthError::Internal {
                        context: "live spill writer panicked".into(),
                    })
                });
                if let Err(error) = &result {
                    worker_queue.failure(error.clone());
                }
                result
            })
            .map_err(|e| trace_error(format!("Could not start live spill writer: {e}")))?;
        Ok(Self {
            queue,
            handle: Some(handle),
            report: Some(LiveSpillReport {
                report: SpillReport {
                    path: path.to_string_lossy().into_owned(),
                    n_rows: estimate.n_values,
                    n_positions: 1,
                    layers: request.layers.clone(),
                    positions: vec![source_pos],
                    components: request.components.clone(),
                    n_embd: estimate.hidden_size,
                    trace_id: nonce,
                    positions_recycled: false,
                },
                spec_key: spec,
                batch_bytes: estimate.batch_bytes,
                serialized_bytes: 0,
                owned: None,
            }),
        })
    }
    pub(crate) fn push(&self, row: CaptureRow) -> Result<(), RebirthError> {
        let bytes = row
            .values
            .capacity()
            .checked_mul(4)
            .and_then(|n| n.checked_add(row.token.as_ref().map_or(0, String::capacity)))
            .ok_or_else(|| trace_error("live writer payload overflow"))?;
        if bytes
            .checked_add(64 * std::mem::size_of::<CaptureRow>())
            .is_none_or(|n| n > self.queue.limit)
        {
            return Err(trace_error(
                "one live writer row exceeds the transport bound",
            ));
        }
        let mut state = self
            .queue
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        loop {
            if let Some(error) = &state.error {
                return Err(error.clone());
            }
            if state.cancelled || state.closed {
                return Err(trace_error("live writer cancelled"));
            }
            if state.rows.len() < state.rows.capacity()
                && state
                    .bytes
                    .checked_add(bytes)
                    .is_some_and(|n| n <= self.queue.limit)
            {
                break;
            }
            #[cfg(test)]
            if let Some(observer) = self.queue.blocked.lock().unwrap().take() {
                observer.send(()).expect("live queue observer");
            }
            state = self
                .queue
                .space
                .wait(state)
                .unwrap_or_else(PoisonError::into_inner);
        }
        state.bytes += bytes;
        state.rows.push_back(row);
        self.queue.ready.notify_one();
        Ok(())
    }
    pub(crate) fn finish(mut self) -> Result<LiveSpillReport, RebirthError> {
        self.queue
            .state
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .closed = true;
        self.queue.ready.notify_all();
        let complete = self
            .handle
            .take()
            .ok_or_else(|| trace_error("live writer ownership lost"))?
            .join()
            .map_err(|_| trace_error("live writer panicked"))??;
        let mut report = self
            .report
            .take()
            .ok_or_else(|| trace_error("live spill report missing"))?;
        if complete.rows != report.report.n_rows {
            return Err(trace_error("live spill emitted the wrong activation count"));
        }
        report.serialized_bytes = complete.bytes;
        report.owned = Some(complete.file);
        Ok(report)
    }
}
impl Drop for LiveSpillSink {
    fn drop(&mut self) {
        self.queue.abort();
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}
impl LiveSpillReport {
    pub(crate) fn delivered(&mut self) {
        if let Some(mut owner) = self.owned.take() {
            owner.retain();
        }
    }
}

fn schema(
    nonce: &str,
    model: &str,
    spec: &str,
    state_id: usize,
    prompt_count: usize,
    source_pos: u32,
    batch_bytes: u64,
) -> Metadata {
    vec![
        ("relm.spill_format", "1".into()),
        ("relm.trace_id", nonce.into()),
        ("relm.model", model.into()),
        ("relm.spec", spec.into()),
        ("relm.position_space", "model_context".into()),
        ("relm.prompt_token_count", prompt_count.to_string()),
        ("relm.state_id", state_id.to_string()),
        ("relm.source_pos", (source_pos + 1).to_string()),
        ("relm.live_batch_rows", LIVE_BATCH_ROWS.to_string()),
        ("relm.live_batch_bytes", batch_bytes.to_string()),
    ]
}
/// Upper bounds on the seven-column IPC schema, batch and per-call resources.
#[derive(Default)]
pub(crate) struct ArrowBounds {
    pub schema_frame: u64,
    pub record_frame: u64,
    pub batch_bytes: u64,
    pub body_bytes: u64,
    pub per_file: u64,
    pub workspace: u64,
    pub fixed: u64,
}
fn align64(value: u64) -> Result<u64, RebirthError> {
    Ok(crate::live_state::add(value, 63)? / 64 * 64)
}
pub(crate) fn body_bound(n: u64, token: u64, component: u64) -> Result<u64, RebirthError> {
    use crate::live_state::{add, mul, sum};
    sum(&[
        mul(5, align64(mul(4, n)?)?)?,
        mul(2, align64(mul(4, add(n, 1)?)?)?)?,
        align64(mul(n, token)?)?,
        align64(mul(n, component)?)?,
        mul(7, align64(n.div_ceil(8))?)?,
    ])
}
pub(crate) fn chunk_rows(
    width: usize,
    token: u64,
    component: u64,
    frame: u64,
    limit: u64,
) -> Result<usize, RebirthError> {
    let mut low = 1;
    let mut high = width.min(LIVE_BATCH_ROWS);
    if high == 0 || crate::live_state::add(frame, body_bound(1, token, component)?)? > limit {
        return Err(trace_error("live Arrow single-row bound is inconsistent"));
    }
    while low < high {
        let mid = low + (high - low).div_ceil(2);
        if crate::live_state::add(frame, body_bound(mid as u64, token, component)?)? <= limit {
            low = mid;
        } else {
            high = mid - 1;
        }
    }
    Ok(low)
}
pub(crate) fn arrow_bounds(
    request: &LiveRequest,
    width: usize,
    token: u64,
) -> Result<ArrowBounds, RebirthError> {
    use crate::live_state::{add, mul, sum, LIVE_BATCH_BYTES, LIVE_MAX_STATES};
    use std::mem::size_of;
    let record_frame = spill_ipc::RECORD_FRAME as u64;
    let mut batch_bytes = LIVE_BATCH_BYTES;
    for component in &request.components {
        batch_bytes = batch_bytes.max(add(
            record_frame,
            body_bound(1, token, component.as_str().len() as u64)?,
        )?);
    }
    let nonce = format!("{}-{LIVE_MAX_STATES}", request.trace_id);
    let spec = request.state_spec(
        LIVE_MAX_STATES,
        i32::MAX as usize,
        i32::MAX as u32 - 1,
        batch_bytes,
    );
    let maximum_schema = schema(
        &nonce,
        &request.model,
        &spec,
        LIVE_MAX_STATES,
        i32::MAX as usize,
        i32::MAX as u32 - 1,
        batch_bytes,
    );
    let (schema_capacity, schema_scratch) = spill_ipc::schema_sizes(&maximum_schema)?;
    let schema_frame = schema_capacity as u64;
    let mut records = 0;
    // Reserve the complete admitted frame remainder for every encoded body,
    // including encoded-vector growth. Runtime rows per fragment are fixed from
    // the same maximum label used below for the whole-call serialized bound.
    let body_bytes = batch_bytes
        .checked_sub(record_frame)
        .ok_or_else(|| trace_error("live Arrow frame exceeds its admitted batch"))?;
    for component in &request.components {
        let c = component.as_str().len() as u64;
        let n = chunk_rows(width, token, c, record_frame, batch_bytes)? as u64;
        let body = body_bound(n, token, c)?;
        records = add(records, mul(width as u64 / n, add(record_frame, body)?)?)?;
        let remainder = width as u64 % n;
        if remainder != 0 {
            records = add(
                records,
                add(record_frame, body_bound(remainder, token, c)?)?,
            )?;
        }
    }
    let per_file = sum(&[schema_frame, 8, mul(request.layers.len() as u64, records)?])?;
    // The encoder owns one capped C arena for a single message. Input and
    // output column bodies coexist and are charged separately by preflight.
    let workspace = add(schema_capacity as u64, schema_scratch as u64)?
        .max(spill_ipc::record_workspace() as u64);
    let metadata_heap = maximum_schema
        .iter()
        .try_fold(0u64, |n, (_, v)| add(n, v.capacity() as u64))?;
    let fixed = sum(&[
        size_of::<Queue>() as u64 + 2 * size_of::<usize>() as u64,
        size_of::<LiveSpillSink>() as u64,
        size_of::<LiveSpillReport>() as u64,
        size_of::<Complete>() as u64,
        size_of::<OwnedLiveFile>() as u64,
        size_of::<LimitedFile>() as u64,
        size_of::<Metadata>() as u64,
        (maximum_schema.capacity() * size_of::<(&str, String)>()) as u64,
        // Two C slice descriptors per metadata entry, plus both stack-only
        // descriptor arrays for column offsets, lengths, and buffer views.
        spill_ipc::metadata_descriptor_bytes(maximum_schema.len()) as u64,
        16 * (5 * size_of::<usize>() as u64 + 8),
        metadata_heap,
    ])?;
    Ok(ArrowBounds {
        schema_frame,
        record_frame,
        batch_bytes,
        body_bytes,
        per_file,
        workspace,
        fixed,
    })
}

#[allow(clippy::too_many_arguments)]
fn writer_loop(
    file: File,
    owner: OwnedLiveFile,
    queue: &Queue,
    schema: Metadata,
    batch_bytes: u64,
    record_frame: u64,
    maximum_piece: u64,
    limit: u64,
) -> Result<Complete, RebirthError> {
    let mut writer = LimitedFile {
        file,
        written: 0,
        limit,
    };
    spill_ipc::write_schema(&mut writer, &schema)?;
    let mut total = 0_u64;
    loop {
        let row = {
            let mut state = queue.state.lock().unwrap_or_else(PoisonError::into_inner);
            loop {
                if state.cancelled {
                    return Err(trace_error("live writer cancelled"));
                }
                if let Some(row) = state.rows.pop_front() {
                    state.bytes -=
                        row.values.capacity() * 4 + row.token.as_ref().map_or(0, String::capacity);
                    queue.space.notify_all();
                    break Some(row);
                }
                if state.closed {
                    break None;
                }
                state = queue
                    .ready
                    .wait(state)
                    .unwrap_or_else(PoisonError::into_inner);
            }
        };
        let Some(row) = row else {
            break;
        };
        let label = row.token.as_deref().unwrap_or("");
        let component = row.component.as_str();
        if label.len() as u64 > maximum_piece {
            return Err(trace_error(
                "live source label exceeded its admitted display bound",
            ));
        }
        // Use the admission-time maximum label for every fragment. Recomputing
        // with a shorter actual label changes the row count and64-byte padding;
        // that can increase total serialized bytes despite the shorter label.
        let chunk = chunk_rows(
            row.values.len(),
            maximum_piece,
            component.len() as u64,
            record_frame,
            batch_bytes,
        )?;
        for (chunk_id, values) in row.values.chunks(chunk).enumerate() {
            if queue
                .state
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .cancelled
            {
                return Err(trace_error("live writer cancelled"));
            }
            let n = values.len();
            let before = writer.written;
            spill_ipc::write_batch(
                &mut writer,
                std::iter::once((&row, chunk_id * chunk, values)),
            )?;
            if writer.written - before > batch_bytes {
                return Err(trace_error(
                    "encoded live Arrow batch exceeds its advertised bound",
                ));
            }
            total = total
                .checked_add(n as u64)
                .ok_or_else(|| trace_error("live Arrow row count overflow"))?;
        }
    }
    spill_ipc::finish(&mut writer)?;
    Ok(Complete {
        file: owner,
        rows: total,
        bytes: writer.written,
    })
}

#[cfg(test)]
#[path = "../tests/support/ipc_reader.rs"]
mod ipc_reader;

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(1);
    fn setup() -> (LiveRequest, LiveEstimate, PathBuf) {
        let mut req = crate::live_state::tests::request();
        let dir = std::env::temp_dir().join(format!(
            "relm-live-spill-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        req.spill_dir = dir.to_string_lossy().into_owned();
        req.spill = true;
        req.top = 0;
        req.budget_bytes = req.r_fixed_bytes;
        let mut meta = crate::live_state::tests::metadata();
        meta.hidden_size = 5000;
        meta.max_token_piece_bytes = 9;
        let estimate = req.preflight(&meta, 2).unwrap();
        assert!(estimate.spilled);
        (req, estimate, dir)
    }
    fn row(layer: u32, component: crate::Component, width: usize) -> CaptureRow {
        CaptureRow {
            prompt_id: 0,
            token_pos: 11,
            layer,
            component,
            token: Some("<x>".into()),
            values: (0..width)
                .map(|n| n as f32 + layer as f32 * 10000.0)
                .collect(),
        }
    }
    #[test]
    fn live_spill_completed_fragments_and_delivery_ownership() {
        let (req, e, dir) = setup();
        let writer = LiveSpillSink::new(&req, &e, 1, 12, 11, 0, Arc::default()).unwrap();
        for &layer in &req.layers {
            for &comp in &req.components {
                writer.push(row(layer, comp, e.hidden_size)).unwrap();
            }
        }
        let mut completed = writer.finish().unwrap();
        let path = PathBuf::from(&completed.report.path);
        assert!(path.exists());
        assert!(completed.serialized_bytes <= e.spill_bytes / 2);
        let (metadata, batches) = ipc_reader::read(&path);
        assert_eq!(metadata["relm.position_space"], "model_context");
        assert_eq!(metadata["relm.source_pos"], "12");
        assert_eq!(metadata["relm.prompt_token_count"], "12");
        assert_eq!(metadata["relm.state_id"], "1");
        assert_eq!(metadata["relm.spec"], completed.spec_key);
        assert_eq!(metadata["relm.live_batch_bytes"], e.batch_bytes.to_string());
        let mut total = 0;
        for batch in batches {
            assert!(batch.rows <= LIVE_BATCH_ROWS);
            for i in 0..batch.rows {
                let neuron = batch.integer(13, i);
                let layer = batch.integer(8, i);
                assert_eq!(neuron as usize, total % e.hidden_size);
                assert_eq!(batch.value(i), neuron as f32 + layer as f32 * 10000.0);
                total += 1;
            }
        }
        assert_eq!(total as u64, e.n_values);
        completed.delivered();
        drop(completed);
        assert!(path.exists());
        std::fs::remove_file(&path).unwrap();
        let writer = LiveSpillSink::new(&req, &e, 2, 12, 11, 0, Arc::default()).unwrap();
        for &layer in &req.layers {
            for &comp in &req.components {
                writer.push(row(layer, comp, e.hidden_size)).unwrap();
            }
        }
        let undelivered = writer.finish().unwrap();
        let path = PathBuf::from(&undelivered.report.path);
        drop(undelivered);
        assert!(!path.exists());
        std::fs::remove_dir(dir).unwrap();
    }
    #[test]
    fn live_spill_writer_failure_and_cancel_remove_unpublished_files() {
        let (req, mut e, dir) = setup();
        e.spill_bytes = 1;
        let writer = LiveSpillSink::new(&req, &e, 1, 12, 11, 0, Arc::default()).unwrap();
        assert!(writer.finish().is_err());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        let (_, e, _) = setup();
        let cancel = Arc::new(LiveCancel::default());
        let writer = LiveSpillSink::new(&req, &e, 2, 12, 11, 0, cancel.clone()).unwrap();
        cancel.cancel();
        assert!(writer
            .push(row(0, crate::Component::Residual, e.hidden_size))
            .is_err());
        drop(writer);
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        std::fs::remove_dir(dir).unwrap();
    }
    #[test]
    fn live_spill_padding_boundary_preserves_per_file_and_call_bounds() {
        let (mut req, _, dir) = setup();
        req.layers = vec![0];
        req.components = vec![crate::Component::Residual];
        let mut meta = crate::live_state::tests::metadata();
        meta.hidden_size = 4096;
        meta.max_token_piece_bytes = 8082;
        let e = req.preflight(&meta, 2).unwrap();
        let component = crate::Component::Residual.as_str();
        let admitted_n = chunk_rows(
            e.hidden_size,
            8082,
            component.len() as u64,
            e.record_frame_bytes,
            e.batch_bytes,
        )
        .unwrap();
        let adaptive_n = chunk_rows(
            e.hidden_size,
            8080,
            component.len() as u64,
            e.record_frame_bytes,
            e.batch_bytes,
        )
        .unwrap();
        assert_eq!(admitted_n, 128);
        assert_eq!(adaptive_n, 129);
        let mut total = 0;
        for state_id in 1..=2 {
            let writer =
                LiveSpillSink::new(&req, &e, state_id, 12, 11, total, Arc::default()).unwrap();
            let mut value = row(0, crate::Component::Residual, e.hidden_size);
            value.token = Some("x".repeat(8080));
            writer.push(value).unwrap();
            let completed = writer.finish().unwrap();
            // These are bytes from actual IPC encoding/writes, including schema,
            // record padding and EOS. The old adaptive129-row writer exceeds
            // the per-file estimate by4,480 body bytes for this boundary.
            assert!(completed.serialized_bytes <= e.spill_bytes / 2);
            total += completed.serialized_bytes;
            assert!(total <= e.spill_bytes);
            let (_, records) = ipc_reader::read(&completed.report.path);
            let mut batches = 0;
            let mut rows = 0;
            for batch in records {
                assert_eq!(batch.rows, admitted_n);
                batches += 1;
                rows += batch.rows;
            }
            assert_eq!(batches, 32);
            assert_eq!(rows, e.hidden_size);
            drop(completed);
        }
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        std::fs::remove_dir(dir).unwrap();
    }
    #[test]
    fn live_spill_shorter_label_body_fits_reserved_workspace() {
        let (mut req, _, _) = setup();
        req.layers = vec![0];
        req.components = vec![crate::Component::Residual];
        let mut meta = crate::live_state::tests::metadata();
        meta.hidden_size = 64;
        meta.max_token_piece_bytes = 600_000;
        let e = req.preflight(&meta, 1).unwrap();
        let component = crate::Component::Residual.as_str();
        let worst_n = chunk_rows(
            e.hidden_size,
            600_000,
            component.len() as u64,
            e.record_frame_bytes,
            e.batch_bytes,
        )
        .unwrap();
        let actual_n = chunk_rows(
            e.hidden_size,
            250_000,
            component.len() as u64,
            e.record_frame_bytes,
            e.batch_bytes,
        )
        .unwrap();
        assert!(actual_n > worst_n);
        let mut capture = row(0, crate::Component::Residual, actual_n);
        capture.token = Some("x".repeat(250_000));
        let mut actual = Vec::new();
        spill_ipc::write_batch(
            &mut actual,
            std::iter::once((&capture, 0, capture.values.as_slice())),
        )
        .unwrap();
        let frame = 8 + u32::from_le_bytes(actual[4..8].try_into().unwrap()) as usize;
        let encoded_body = (actual.len() - frame) as u64;
        assert!(
            encoded_body > body_bound(worst_n as u64, 600_000, component.len() as u64).unwrap()
        );
        assert_eq!(e.arrow_body_bytes, e.batch_bytes - e.record_frame_bytes);
        assert!(encoded_body <= e.arrow_body_bytes);
    }
    #[test]
    fn live_spill_long_label_uses_one_row_above_internal_target() {
        let (mut req, _, dir) = setup();
        req.layers = vec![0];
        req.components = vec![crate::Component::Residual];
        let mut meta = crate::live_state::tests::metadata();
        meta.hidden_size = 1;
        meta.max_token_piece_bytes = 3 * 400_000;
        let e = req.preflight(&meta, 1).unwrap();
        assert!(e.batch_bytes > crate::LIVE_BATCH_BYTES);
        let writer = LiveSpillSink::new(&req, &e, 1, 12, 11, 0, Arc::default()).unwrap();
        let mut value = row(0, crate::Component::Residual, 1);
        value.token = Some("x".repeat(1_100_000));
        writer.push(value).unwrap();
        let completed = writer.finish().unwrap();
        assert!(completed.serialized_bytes > crate::LIVE_BATCH_BYTES);
        assert!(completed.serialized_bytes <= e.spill_bytes);
        let (_, batches) = ipc_reader::read(&completed.report.path);
        assert_eq!(batches.iter().map(|b| b.rows).sum::<usize>(), 1);
        drop(completed);
        std::fs::remove_dir(dir).unwrap();
    }
    #[test]
    fn live_spill_full_queue_cancel_wakes_producer() {
        let (tx, rx) = std::sync::mpsc::channel();
        let mut rows = VecDeque::with_capacity(1);
        rows.push_back(row(0, crate::Component::Residual, 1));
        let queue = Arc::new(Queue {
            limit: LIVE_TRANSPORT_BYTES as usize,
            blocked: Mutex::new(Some(tx)),
            state: Mutex::new(QueueState {
                bytes: std::mem::size_of::<CaptureRow>() + 7,
                rows,
                closed: false,
                cancelled: false,
                error: None,
            }),
            ready: Condvar::new(),
            space: Condvar::new(),
        });
        let cancel = LiveCancel::default();
        cancel.register(&queue);
        let sink = LiveSpillSink {
            queue,
            handle: None,
            report: None,
        };
        let worker = std::thread::spawn(move || sink.push(row(0, crate::Component::Residual, 1)));
        rx.recv_timeout(std::time::Duration::from_secs(5)).unwrap();
        cancel.cancel();
        assert!(worker.join().unwrap().is_err());
    }
}
