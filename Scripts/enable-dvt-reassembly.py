# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Apply bounded multipart DTX decoding only to the verified disposable overlay."""
from pathlib import Path

root = Path("Vendor/idevice/idevice/src/services/dvt")
def once(s, old, new):
    if s.count(old) != 1:
        raise ValueError("Unexpected fixed DTX anchor: " + old)
    return s.replace(old,new)

msg = root / "message.rs"
part = Path(__file__).resolve().parents[1] / "Patches/dvt-reassembly.rs"
msg.write_text(msg.read_text() + "\n" + part.read_text())

server = root / "remote_server.rs"
s = server.read_text()
s = once(s, "    sky_received: Arc<std::sync::atomic::AtomicU64>,",
    "    sky_received: Arc<std::sync::atomic::AtomicU64>,\n    sky_fragments: Arc<std::sync::atomic::AtomicU64>,")
s = once(s, "            sky_received: Arc::new(std::sync::atomic::AtomicU64::new(0)),",
    "            sky_received: Arc::new(std::sync::atomic::AtomicU64::new(0)),\n            sky_fragments: Arc::new(std::sync::atomic::AtomicU64::new(0)),")
s = once(s, "        self.shared.sky_received.clone()\n    }",
    "        self.shared.sky_received.clone()\n    }\n    pub fn skydive_fragment_stats(&self) -> Arc<std::sync::atomic::AtomicU64> {\n        self.shared.sky_fragments.clone()\n    }")
s = once(s, "            loop {\n                match Message::from_reader(&mut counted).await {",
    "            let mut assembler = super::message::SkydiveMessageReader::default();\n            loop {\n                match assembler.next(&mut counted, &shared.sky_fragments).await {")
# DTX root message arrival could happen between checking an empty queue and
# installing a waiter. Create the Notified futures before the predicates.
s = once(s, """            {
                let mut messages = queue.messages.lock().await;
                if let Some(msg) = messages.pop_front() {
                    return Ok(msg);
                }
            }

            if self.shared.closed.load(Ordering::Relaxed) {
                return Err(Self::closed_error());
            }

            tokio::select! {
                _ = queue.notify.notified() => {}
                _ = self.shared.closed_notify.notified() => return Err(Self::closed_error()),
            }""", """            let queued = queue.notify.notified();
            let closed = self.shared.closed_notify.notified();
            {
                let mut messages = queue.messages.lock().await;
                if let Some(msg) = messages.pop_front() {
                    return Ok(msg);
                }
            }
            if self.shared.closed.load(Ordering::Relaxed) {
                return Err(Self::closed_error());
            }
            tokio::select! {
                _ = queued => {}
                _ = closed => return Err(Self::closed_error()),
            }""")
# The screenshot reply is already correlated by identifier. Move the large
# decoded image to its waiter instead of cloning it (and the archive) twice.
s = once(s, """                        if Self::dispatch_pending_reply(&shared, msg.clone()).await {
                            continue;
                        }""", """                        let Some(msg) = Self::dispatch_pending_reply(&shared, msg).await else {
                            continue;
                        };""")
s = once(s, """        msg: Message,
    ) -> bool {
        if msg.message_header.conversation_index() == 0 {
            return false;
        }

        let pending""", """        msg: Message,
    ) -> Option<Message> {
        if msg.message_header.conversation_index() == 0 {
            return Some(msg);
        }

        let pending""")
s = once(s, """        let Some(sender) = pending else {
            return false;
        };""", """        let Some(sender) = pending else {
            return Some(msg);
        };""")
s = once(s, """            warn!("Reply waiter dropped before correlated reply was delivered");
        }

        true""", """            warn!("Reply waiter dropped before correlated reply was delivered");
        }

        None""")
server.write_text(s)

p = Path("Rust/DeviceHubFFI/src/protocol.rs")
s = p.read_text()
s = once(s, "            let rx_bytes = server.skydive_received_bytes();",
    "            let rx_bytes = server.skydive_received_bytes();\n            let fragments = server.skydive_fragment_stats();")
# Retain fragment progress even for timeout/error, rather than returning before
# recording diagnostics. Preserve the single-request lifecycle and no-replay policy.
s = once(s, """            let bytes = measured_dvt_request(camera.take_screenshot(), &rx_bytes, Duration::from_millis(1200), Duration::from_millis(2500), &SKY_DVT_REQUEST).await
                .map_err(|_| reason)?.map_err(|_| CaptureSource::Capture)?;""",
    """            let result = measured_dvt_request(camera.take_screenshot(), &rx_bytes, Duration::from_millis(1200), Duration::from_millis(2500), &SKY_DVT_REQUEST).await;
            SKY_DVT_FRAGMENTS.store(fragments.load(std::sync::atomic::Ordering::Relaxed), std::sync::atomic::Ordering::Relaxed);
            let bytes = result.map_err(|_| reason)?.map_err(|_| CaptureSource::Capture)?;""")
s = once(s, 'pub extern "C" fn skydive_reset_sample() {',
    'pub extern "C" fn skydive_reset_sample() {\n    SKY_DVT_FRAGMENTS.store(0, std::sync::atomic::Ordering::Relaxed);')
s = once(s, "                    input_suspended = true;\n                    stable.expire_input();",
    """                    input_suspended = true;
                    // Preserve old dimensions for diagnosis, not as a valid sample.
                    let old_sample = skydive_frame_sample();
                    sky_sample((old_sample & !255) | 20);
                    stable.expire_input();""")
s += """
static SKY_DVT_FRAGMENTS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
#[unsafe(no_mangle)]
pub extern "C" fn skydive_dvt_fragment_stats() -> u64 {
    SKY_DVT_FRAGMENTS.load(std::sync::atomic::Ordering::Relaxed)
}
"""
tests = Path(__file__).resolve().parents[1] / "Patches/dvt-reassembly-tests.rs"
p.write_text(s + "\n" + tests.read_text())
