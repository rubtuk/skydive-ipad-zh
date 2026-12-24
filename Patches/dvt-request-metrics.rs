// Per-request diagnostics for the paired screenshot session. Only an elapsed
// time, byte count and outcome leave this module, never images or message data.
static SKY_DVT_REQUEST: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[unsafe(no_mangle)]
pub extern "C" fn skydive_dvt_request_stats() -> u64 {
    SKY_DVT_REQUEST.load(std::sync::atomic::Ordering::Relaxed)
}

static SKY_DVT_GAPS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[unsafe(no_mangle)]
pub extern "C" fn skydive_dvt_gaps() -> u64 {
    SKY_DVT_GAPS.load(std::sync::atomic::Ordering::Relaxed)
}

// Sample byte progress on the same pinned camera request. No additional
// requests are sent. The deadline for a usable screenshot is still 1500 ms.
async fn measured_dvt_request<F, T, E>(
    request: F, received: &std::sync::atomic::AtomicU64,
    idle: Duration, hard: Duration, output: &std::sync::atomic::AtomicU64,
) -> Result<Result<T, E>, ()>
where F: std::future::Future<Output = Result<T, E>> {
    use std::sync::atomic::Ordering::Relaxed;
    let started = tokio::time::Instant::now();
    let baseline = received.load(Relaxed);
    let mut seen = baseline;
    let mut last = started;
    let mut first = None;
    let mut gap = Duration::ZERO;
    let period = (idle / 4).min(Duration::from_millis(100)).max(Duration::from_millis(1));
    tokio::pin!(request);
    let result = loop {
        let until = (tokio::time::Instant::now()+period).min(started+hard).min(last+idle);
        let reply = tokio::time::timeout_at(until, &mut request).await;
        let now = tokio::time::Instant::now();
        gap = gap.max(now-last);
        let count = received.load(Relaxed);
        if count != seen {
            first.get_or_insert(now-started);
            seen = count;
            last = now;
        }
        if let Ok(value) = reply { break Ok(value); }
        if now >= started+hard || now >= last+idle { break Err(()); }
    };
    let bytes = seen.saturating_sub(baseline).min(u32::MAX as u64);
    let ms = started.elapsed().as_millis().min(0x3fff_ffff) as u64;
    let outcome: u64 = match &result { Ok(Ok(_)) => 1, Ok(Err(_)) => 2, Err(()) => 3 };
    let millis = |duration:Duration| duration.as_millis().min(65535) as u64;
    SKY_DVT_GAPS.store((millis(first.unwrap_or_default())<<32) | (millis(gap)<<16)
        | millis(last.elapsed()),Relaxed);
    output.store((outcome << 62) | (ms << 32) | bytes, Relaxed);
    result
}

#[cfg(test)]
mod screenshot_request_tests {
    use super::*;
    use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
    #[test]
    fn distinguishes_zero_bytes_partial_deadline_and_slow_complete_reply() {
        tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap().block_on(async {
            let rx = AtomicU64::new(100);
            let out = AtomicU64::new(0);
            let soft = Duration::from_millis(40);
            let hard = Duration::from_millis(350);
            let no_reply = std::future::pending::<Result<(), ()>>();
            assert_eq!(measured_dvt_request(no_reply, &rx, soft, hard, &out).await, Err(()));
            assert_eq!((out.load(Relaxed) >> 62, out.load(Relaxed) as u32), (3, 0));
            let partial = async {
                rx.fetch_add(80, Relaxed);
                std::future::pending::<Result<(), ()>>().await
            };
            assert_eq!(measured_dvt_request(partial, &rx, soft, hard, &out).await, Err(()));
            let snapshot = out.load(Relaxed);
            assert_eq!((snapshot >> 62, snapshot as u32), (3, 80));
            let elapsed = (snapshot >> 32) & 0x3fff_ffff;
            assert!(elapsed >= soft.as_millis() as u64 && elapsed < hard.as_millis() as u64);
            let last_idle = skydive_dvt_gaps() & 65535;
            assert!(last_idle >= soft.as_millis() as u64);
            let slow = async {
                rx.fetch_add(32, Relaxed);
                for _ in 0..6 {
                    tokio::time::sleep(Duration::from_millis(12)).await;
                    rx.fetch_add(10, Relaxed);
                }
                rx.fetch_add(144, Relaxed);
                Ok::<_, ()>(42)
            };
            assert_eq!(measured_dvt_request(slow, &rx, soft, hard, &out).await, Ok(Ok(42)));
            assert_eq!((out.load(Relaxed) >> 62, out.load(Relaxed) as u32), (1, 236));
            let endless = async {
                loop {
                    rx.fetch_add(10, Relaxed);
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
                #[allow(unreachable_code)]
                Ok::<(),()>(())
            };
            assert_eq!(measured_dvt_request(endless,&rx,soft,hard,&out).await,Err(()));
            assert!((out.load(Relaxed)>>32)&0x3fff_ffff >= hard.as_millis() as u64);
        });
    }
}
