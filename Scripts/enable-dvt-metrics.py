# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Instrument only the disposable, pinned build copy; never store DTX contents."""
from pathlib import Path

def once(text, anchor, replacement):
    if text.count(anchor) != 1:
        raise ValueError("Unexpected pinned source anchor: " + anchor)
    return text.replace(anchor, replacement)

p = Path("Vendor/idevice/idevice/src/services/dvt/remote_server.rs")
s = p.read_text()
s = once(s, "    current_message: AtomicU32,", """    current_message: AtomicU32,
    sky_received: Arc<std::sync::atomic::AtomicU64>,""")
s = once(s, "            current_message: AtomicU32::new(0),", """            current_message: AtomicU32::new(0),
            sky_received: Arc::new(std::sync::atomic::AtomicU64::new(0)),""")
anchor = "impl<R: ReadWrite> RemoteServerClient<R> {"
i = s.index(anchor)
s = s[:i] + """struct SkyCountedReader<'a, R> {
    inner: &'a mut R,
    received: Arc<std::sync::atomic::AtomicU64>,
}

impl<R: tokio::io::AsyncRead + Unpin> tokio::io::AsyncRead for SkyCountedReader<'_, R> {
    fn poll_read(self: Pin<&mut Self>, cx: &mut std::task::Context<'_>,
                 buf: &mut tokio::io::ReadBuf<'_>) -> std::task::Poll<std::io::Result<()>> {
        let this = self.get_mut();
        let before = buf.filled().len();
        let outcome = Pin::new(&mut *this.inner).poll_read(cx, buf);
        let n = buf.filled().len() - before;
        if n != 0 { this.received.fetch_add(n as u64, Ordering::Relaxed); }
        outcome
    }
}

impl<R: ReadWrite> RemoteServerClient<R> {
    /// Monotonic number of DTX bytes actually read on *this* connection.
    pub fn skydive_received_bytes(&self) -> Arc<std::sync::atomic::AtomicU64> {
        self.shared.sky_received.clone()
    }
}

""" + s[i:]
s = once(s, """        let fut = async move {
            loop {
                match Message::from_reader(&mut reader).await {""", """        let fut = async move {
            let mut counted = SkyCountedReader { inner: &mut reader, received: shared.sky_received.clone() };
            loop {
                match Message::from_reader(&mut counted).await {""")
p.write_text(s)

p = Path("Rust/DeviceHubFFI/src/protocol.rs")
s = p.read_text()
s = once(s, "            let mut camera = timeout(Duration::from_secs(3), ScreenshotClient::new(&mut server))", """            let rx_bytes = server.skydive_received_bytes();
            let mut camera = timeout(Duration::from_secs(3), ScreenshotClient::new(&mut server))""")
s = once(s, "            let wait = if first { 8 } else { 4 };\n", "")
s = once(s, "timeout(Duration::from_secs(wait), camera.take_screenshot()).await",
    "measured_dvt_request(camera.take_screenshot(), &rx_bytes, Duration::from_millis(1200), Duration::from_millis(2500), &SKY_DVT_REQUEST).await")
s = once(s, 'pub extern "C" fn skydive_reset_sample() {', '''pub extern "C" fn skydive_reset_sample() {
    SKY_DVT_GAPS.store(0, std::sync::atomic::Ordering::Relaxed);
    SKY_DVT_REQUEST.store(0, std::sync::atomic::Ordering::Relaxed);''')
sample = Path(__file__).resolve().parents[1] / "Patches/dvt-request-metrics.rs"
p.write_text(s + "\n" + sample.read_text())
