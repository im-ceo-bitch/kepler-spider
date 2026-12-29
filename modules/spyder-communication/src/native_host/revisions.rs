//! Single-writer invalidations. One worker turn can ingest a mailbox batch,
//! deliver receipts and change activity before the next network poll. Publish
//! only the final revision. No message data or peer identifiers cross the ABI.
use std::ffi::c_void;

pub type Changed = unsafe extern "C" fn(*mut c_void, u64);

#[derive(Default)]
pub(super) struct Revisions {
    observer: Option<(Changed, usize)>,
    current: u64,
    pending: bool,
}

impl Revisions {
    /// The caller owns the context until the worker is joined. A callback
    /// must be non-blocking, must not unwind and must not re-enter this host.
    pub(super) unsafe fn observed(callback: Changed, context: *mut c_void) -> Self {
        Self {
            observer: Some((callback, context as usize)),
            ..Self::default()
        }
    }

    pub(super) fn current(&self) -> u64 {
        self.current
    }

    /// Preserve the diagnostic "changes" command for existing transport
    /// consumers, independently of what needs a UI refresh.
    pub(super) fn transport_progress(&mut self) {
        self.current = self.current.wrapping_add(1);
    }

    pub(super) fn mark(&mut self) {
        self.transport_progress();
        self.pending = true;
    }

    pub(super) fn flush(&mut self) {
        if !std::mem::take(&mut self.pending) {
            return;
        }
        if let Some((callback, context)) = self.observer {
            // SAFETY: observed() is installed once at open. Only the worker
            // invokes it and close joins that worker before releasing context.
            unsafe { callback(context as *mut c_void, self.current) }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    type Log = Mutex<Vec<u64>>;
    unsafe extern "C" fn record(ctx: *mut c_void, revision: u64) {
        let log = unsafe { &*ctx.cast::<Log>() };
        log.lock().unwrap().push(revision);
    }

    #[test]
    fn idle_and_batched_changes() {
        let calls = Log::default();
        let mut revisions =
            unsafe { Revisions::observed(record, (&raw const calls).cast_mut().cast()) };
        revisions.flush();
        for _ in 0..10_000 {
            revisions.mark();
        }
        assert!(calls.lock().unwrap().is_empty());
        revisions.flush();
        revisions.flush();
        revisions.mark();
        revisions.flush();
        revisions.transport_progress();
        revisions.flush();
        assert_eq!(revisions.current(), 10_002);
        assert_eq!(*calls.lock().unwrap(), [10_000, 10_001]);
    }

    #[test]
    fn independent_workers_and_legacy_reader() {
        let calls = [Log::default(), Log::default()];
        std::thread::scope(|scope| {
            for (index, log) in calls.iter().enumerate() {
                let mut feed = unsafe {
                    Revisions::observed(record, std::ptr::from_ref(log).cast_mut().cast())
                };
                scope.spawn(move || {
                    for _ in 0..=index {
                        feed.mark();
                    }
                    feed.flush();
                });
            }
        });
        assert_eq!(*calls[0].lock().unwrap(), [1]);
        assert_eq!(*calls[1].lock().unwrap(), [2]);
        let mut legacy = Revisions::default();
        legacy.mark();
        legacy.flush();
        assert_eq!(legacy.current(), 1);
    }
}
