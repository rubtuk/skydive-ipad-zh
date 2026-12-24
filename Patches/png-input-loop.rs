// Phone Probe: PNG capture and authenticated input share one owned session.
// The capture future is retained while input is serviced, never restarted by a tap.
async fn run_png_input_probe(
    readiness: &DeveloperReady,
    adapter: &mut tcp::handle::AdapterHandle,
    handshake: &mut RsdHandshake,
    emitter: &EventEmitter,
    mut controls: ControlGate,
    mut cancellation: tokio::sync::watch::Receiver<bool>,
) -> Result<(), PublicFailure> {
    for name in [UNIVERSAL_HID_SERVICE, INDIGO_HID_SERVICE, ORIENTATION_SERVICE] {
        require_prepared_service(handshake, name)?;
    }
    emitter.phase(DhConnectionPhase::OpeningInput, DhSessionState::Connected)?;
    let mut universal_hid = stage(INPUT_TIMEOUT, input_service_connection_failed(),
        UniversalHidServiceClient::connect_rsd(adapter, handshake)).await?;
    let mut indigo_hid = stage(INPUT_TIMEOUT, input_service_connection_failed(),
        IndigoHidClient::connect_rsd(adapter, handshake)).await?;
    let mut orientation = stage(INPUT_TIMEOUT, orientation_service_connection_failed(),
        OrientationServiceClient::connect_rsd(adapter, handshake)).await?;
    let mut keyboard = PngKeyboard::new();
    let mut keyboard_adapter = adapter.clone();
    let mut keyboard_handshake = handshake.clone();
    // No keyboard is registered on the touch client. The shared non-keyboard
    // dispatcher and its cleanup state never receive a keyboard intent.
    const NO_KEYBOARD: u64 = 0;
    let mut screen = open_screenshot_service(readiness, adapter, handshake).await?;
    let mut previous_orientation = stage(INPUT_TIMEOUT, orientation_state_failed(),
        orientation.current_orientation()).await?;
    let mut stable = FrameStability::default();
    let (request, rx) = tokio::sync::mpsc::channel(1);
    // The worker waits for an explicit request before opening a second service.
    // Both futures and the Instruments connection are dropped on session exit.
    let mut worker = Box::pin(instruments_capture(adapter.clone(), handshake.clone(), rx));
    let mut source = CaptureSource::CoreDevice;
    let mut dvt_retries = 0u8;
    let mut recovery = DvtRecovery::default();
    let mut input_suspended = true;
    let mut last_valid_frame = tokio::time::Instant::now();
    let mut cleanup = InputCleanupState::default();
    let mut next_capture = tokio::time::Instant::now();
    let result = 'probe: loop {
        let capture_at = next_capture;
        let selected = source;
        let retries = dvt_retries;
        let capture = async {
            if matches!(selected, CaptureSource::Switching | CaptureSource::Instruments) {
                tokio::time::sleep_until(capture_at).await;
                let (reply, result) = tokio::sync::oneshot::channel();
                let attempt = async {
                    request.send(reply).await.map_err(|_| CaptureSource::Disconnected)?;
                    result.await.map_err(|_| CaptureSource::Disconnected)?
                };
                let result = tokio::time::timeout(Duration::from_secs(24), attempt).await
                    .unwrap_or(Err(CaptureSource::Timeout));
                match result {
                    Ok((bytes, size, started)) => return Ok((Some((bytes, size)), CaptureSource::Instruments, Some(started))),
                    Err(reason) if retry_dvt(selected, reason, retries) => return Ok((None, reason, None)),
                    Err(reason) => {
                        // The original service may have closed while waiting for DTX.
                        let image = match read_screenshot(&mut screen).await {
                            Ok(image) => image,
                            Err(_) => {
                                screen = open_screenshot_service(readiness, adapter, handshake).await?;
                                read_screenshot(&mut screen).await?
                            }
                        };
                        return Ok((Some(image), reason, None));
                    }
                }
            }
            tokio::time::sleep_until(capture_at).await;
            // Reuse the service between frames. Reconnect if iOS closes it.
            match read_screenshot(&mut screen).await {
                Ok(frame) => Ok(frame),
                Err(_) => {
                    screen = open_screenshot_service(readiness, adapter, handshake).await?;
                    read_screenshot(&mut screen).await
                }
            }.map(|image| (Some(image), selected, None))
        };
        tokio::pin!(capture);
        loop {
            tokio::select! {
                biased;
                _ = cancellation.changed() => break 'probe Ok(()),
                _ = &mut worker => unreachable!("capture worker never completes"),
                // The Swift sender checks freshness too. Guard the native queue
                // while a slow capture is still in flight; do not wait for its timeout.
                _ = tokio::time::sleep_until(last_valid_frame + FRAME_LIFETIME),
                    if !input_suspended => {
                    input_suspended = true;
                    stable.expire_input();
                    if controls.suspend_input() {
                        if let Err(failure) = emitter.input_suspended() {
                            break 'probe Err(failure);
                        }
                        if let Err(failure) = keyboard.detach().await { break 'probe Err(failure); }
                        if let Err(failure) = release_all_inputs_bounded(
                            &mut cleanup, &mut universal_hid, NO_KEYBOARD, &mut indigo_hid,
                        ).await {
                            break 'probe Err(failure);
                        }
                    }
                }
                _ = tokio::time::sleep_until(keyboard.idle_at),
                    if keyboard.connection.is_some() && keyboard.cleanup.pressed_keys.is_empty() => {
                    if let Err(failure) = keyboard.detach().await { break 'probe Err(failure); }
                }
                command = controls.receive() => {
                    let Some(command) = command else {
                        break 'probe Err(PublicFailure::new("control_channel_closed",
                            "png_input", false, "The input channel closed."));
                    };
                    // The PNG runtime admits touch, keyboard and cleanup only.
                    if !png_input_command_allowed(&command) {
                        break 'probe Err(PublicFailure::new("unsupported_probe_command",
                            "png_input", false, "This runtime accepts touch, keyboard and cleanup."));
                    }
                    if let ControlCommand::Keyboard(intent) = command {
                        let deadline = last_valid_frame + FRAME_LIFETIME;
                        let result = keyboard.send(intent, async {
                            let attach = Box::pin(PngKeyboardHid::connect(
                                &mut keyboard_adapter, &mut keyboard_handshake));
                            tokio::time::timeout_at(deadline, attach).await
                                .map_err(|_| input_service_connection_failed())?
                        }, || controls.keyboard_allowed() && tokio::time::Instant::now() < deadline).await;
                        if let Err(failure) = result {
                            // Registration lost the race with frame expiry. The
                            // priority timer above suspends and drains stale input.
                            if tokio::time::Instant::now() < deadline || keyboard.connection.is_some() {
                                break 'probe Err(failure);
                            }
                        }
                        continue;
                    }
                    if matches!(command, ControlCommand::ReleaseAllInput | ControlCommand::HardwareButton(_)) {
                        if let Err(failure) = keyboard.detach().await { break 'probe Err(failure); }
                    }
                    if let Err(failure) = handle_control_command(command, None, 0,
                        &mut universal_hid, NO_KEYBOARD, &mut indigo_hid,
                        &mut orientation, &mut cleanup).await {
                        break 'probe Err(failure);
                    }
                }
                outcome = &mut capture => {
                    let (image, received, requested) = match outcome {
                        Ok(capture) => capture,
                        Err(failure) => break 'probe Err(failure),
                    };
                    let Some((screenshot, dimensions)) = image else {
                        // After a previously good DVT frame, reconnect the camera
                        // only. Do not resend Home, launch or any pending input.
                        dvt_retries += 1;
                        // A timeout did not supply an image. It cannot count as
                        // evidence or authorize input. On this same DVT path
                        // preserve only a fully verified display configuration.
                        if matches!(received, CaptureSource::FirstImageTimeout | CaptureSource::NextImageTimeout) {
                            stable.expire_input();
                        } else {
                            stable = FrameStability::default();
                        }
                        if controls.suspend_input() {
                            input_suspended = true;
                            if let Err(failure) = emitter.input_suspended() {
                                break 'probe Err(failure);
                            }
                            if let Err(failure) = keyboard.detach().await { break 'probe Err(failure); }
                            if let Err(failure) = release_all_inputs_bounded(
                                &mut cleanup, &mut universal_hid, NO_KEYBOARD, &mut indigo_hid,
                            ).await {
                                break 'probe Err(failure);
                            }
                        }
                        next_capture = tokio::time::Instant::now()
                            + Duration::from_millis(250 * u64::from(dvt_retries));
                        break;
                    };
                    let after = match stage(INPUT_TIMEOUT, orientation_state_failed(),
                        orientation.current_orientation()).await {
                        Ok(state) => state,
                        Err(failure) => break 'probe Err(failure),
                    };
                    let now = std::time::Instant::now();
                    // Record a failure only on the actual DVT -> CoreDevice transition,
                    // not on every subsequent fallback frame carrying that reason.
                    if matches!(selected, CaptureSource::Switching | CaptureSource::Instruments)
                        && received != CaptureSource::Instruments {
                        recovery.failed(now);
                    }
                    if received != source {
                        stable = FrameStability::default();
                        source = received;
                    }
                    // A delayed screenshot cannot acquire a new lease by
                    // merely reaching the decoder. Retain only geometry evidence.
                    let age = requested.map(|t| t.elapsed()).unwrap_or_default();
                    let late = age >= FRAME_LIFETIME;
                    let mut ready = stable.qualify(dimensions, &previous_orientation, &after, age);
                    if ready {
                        let decision = recovery.frame(source, axes_conflict(dimensions, &after), now);
                        if decision == FrameDecision::ProbeDvt {
                            stable = FrameStability::default();
                            source = CaptureSource::Switching;
                        }
                        ready = decision == FrameDecision::Publish;
                    }
                    if ready {
                        dvt_retries = 0;
                        if let Err(failure) = publish_probe_screenshot(emitter, screenshot, dimensions, &after) {
                            break 'probe Err(failure);
                        }
                        last_valid_frame = tokio::time::Instant::now();
                        if input_suspended {
                            controls.enable_input();
                            if let Err(failure) = emitter.input_ready() {
                                break 'probe Err(failure);
                            }
                            input_suspended = false;
                        }
                    } else if controls.suspend_input() {
                        input_suspended = true;
                        if let Err(failure) = emitter.input_suspended() {
                            break 'probe Err(failure);
                        }
                        if let Err(failure) = keyboard.detach().await { break 'probe Err(failure); }
                        if let Err(failure) = release_all_inputs_bounded(
                            &mut cleanup, &mut universal_hid, NO_KEYBOARD, &mut indigo_hid,
                        ).await {
                            break 'probe Err(failure);
                        }
                    }
                    previous_orientation = after;
                    // Limit service setup churn on the isolated DVT path.
                    let delay = capture_gap(source, age);
                    next_capture = tokio::time::Instant::now() + Duration::from_millis(delay);
                    break;
                }
            }
        }
    };
    let _ = keyboard.detach().await;
    cleanup_inputs(&mut cleanup, &mut universal_hid, NO_KEYBOARD, &mut indigo_hid).await;
    result
}

// The pinned API has no unregister call. Zeroing a HID report releases keys,
// but leaves a hardware keyboard attached. Own that registration on a separate
// connection so dropping it never tears down the touchscreen or paired tunnel.
struct PngKeyboardHid {
    client: UniversalHidServiceClient<Box<dyn idevice::ReadWrite>>,
    id: u64,
}

// Local registration lifetime only. This cannot tell whether iPadOS has
// displayed the software keyboard or which app has focus.
static REGISTERED_KEYBOARDS: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);

#[unsafe(no_mangle)]
pub extern "C" fn skydive_keyboard_registered() -> bool {
    REGISTERED_KEYBOARDS.load(std::sync::atomic::Ordering::Relaxed) != 0
}

impl Drop for PngKeyboardHid {
    fn drop(&mut self) {
        REGISTERED_KEYBOARDS.fetch_sub(1, std::sync::atomic::Ordering::Relaxed);
    }
}

impl PngKeyboardHid {
    async fn connect(adapter: &mut tcp::handle::AdapterHandle,
                     handshake: &mut RsdHandshake) -> Result<Self, PublicFailure> {
        let mut client = UniversalHidServiceClient::connect_rsd(adapter, handshake).await
            .map_err(|_| input_service_connection_failed())?;
        let id = client.create_keyboard_service(&KeyboardServiceConfiguration::default()).await
            .map_err(|_| input_service_connection_failed())?;
        REGISTERED_KEYBOARDS.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let keyboard = Self { client, id };
        // Preserve the device registration delay before the first key of a burst.
        tokio::time::sleep(Duration::from_millis(300)).await;
        Ok(keyboard)
    }
}

impl KeyboardStateSink for PngKeyboardHid {
    async fn replace(&mut self, pressed: BTreeSet<KeyboardUsage>) -> Result<(), HidError> {
        self.client.set_keyboard_usages(self.id, pressed, None).await
    }
}

struct PngKeyboard<S> {
    connection: Option<S>,
    cleanup: InputCleanupState,
    idle_at: tokio::time::Instant,
}

impl<S: KeyboardStateSink> PngKeyboard<S> {
    fn new() -> Self {
        Self { connection: None, cleanup: InputCleanupState::default(),
               idle_at: tokio::time::Instant::now() }
    }

    async fn send(&mut self, intent: KeyboardIntent,
                  connect: impl Future<Output = Result<S, PublicFailure>>,
                  allowed: impl Fn() -> bool) -> Result<(), PublicFailure> {
        if intent == KeyboardIntent::CancelAll || !allowed() {
            return self.detach().await;
        }
        if self.connection.is_none() {
            self.connection = Some(connect.await?);
        }
        // A pause, app switch or expired frame during setup invalidates even
        // the first character. Do not replay it on the next attachment.
        if !allowed() { return self.detach().await; }
        if let Some(sink) = &mut self.connection {
            handle_keyboard_intent_with_sink(intent, &mut self.cleanup, sink).await?;
            self.idle_at = tokio::time::Instant::now() + Duration::from_millis(650);
        }
        Ok(())
    }

    async fn detach(&mut self) -> Result<(), PublicFailure> {
        self.cleanup.pressed_keys.clear();
        if let Some(mut sink) = self.connection.take() {
            tokio::time::timeout(INPUT_CLEANUP_TIMEOUT, sink.replace(BTreeSet::new())).await
                .map_err(|_| PublicFailure::new("input_cleanup_timeout", "input_cleanup", true,
                    "Keyboard release timed out."))?
                .map_err(|e| classify_hid_error(e, "input_cleanup"))?;
        }
        Ok(())
    }
}

fn publish_probe_screenshot(
    emitter: &EventEmitter,
    screenshot: Vec<u8>,
    dimensions: crate::png::PngDimensions,
    after: &OrientationState,
) -> Result<(), PublicFailure> {
    let mut geometry = DhDisplayGeometry {
        pixel_width: dimensions.width,
        pixel_height: dimensions.height,
        orientation: DhOrientation::Unknown as u32,
        non_flat_orientation: DhOrientation::Unknown as u32,
        orientation_locked: 0,
        reserved: [0; 7],
    };
    update_geometry_orientation(&mut geometry, after)?;
    emitter.display_geometry(geometry)?;
    emitter.screenshot(screenshot, dimensions)?;
    emitter.phase(DhConnectionPhase::Ready, DhSessionState::Connected)
}

// These codes are also displayed in FrameSample.swift. Errors are fixed labels,
// never transport payloads. A failed initial switch still falls back immediately.
#[repr(u8)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum CaptureSource {
    CoreDevice = 0, Switching = 1, Instruments = 2, Missing = 3,
    Connect = 4, Channel = 5, Capture = 6, InvalidPng = 7, Timeout = 8, Disconnected = 9,
    Greeting = 10, ConnectTimeout = 11, GreetingTimeout = 12, ChannelTimeout = 13,
    FirstImageTimeout = 14, NextImageTimeout = 15, Video = 16,
}

// Count against the retry budget until a validated new image restores input.
// A missing service, closed worker or outer timeout cannot be retried here.
fn retry_dvt(source: CaptureSource, reason: CaptureSource, retries: u8) -> bool {
    source == CaptureSource::Instruments && retries < 2 && matches!(reason,
        CaptureSource::Connect | CaptureSource::ConnectTimeout | CaptureSource::GreetingTimeout |
        CaptureSource::Channel | CaptureSource::ChannelTimeout | CaptureSource::Capture |
        CaptureSource::FirstImageTimeout | CaptureSource::NextImageTimeout)
}

// Routing state is separate from the last error displayed as CaptureSource.
#[derive(PartialEq, Eq, Debug)]
enum FrameDecision { Publish, Hold, ProbeDvt }

#[derive(Default)]
struct DvtRecovery {
    next: Option<std::time::Instant>,
    failures: u8,
}

impl DvtRecovery {
    fn failed(&mut self, now: std::time::Instant) {
        let delay = 2u64 << self.failures.min(3); // 2, 4, 8, then 16 s
        self.next = Some(now + Duration::from_secs(delay));
        self.failures = self.failures.saturating_add(1);
    }

    // Called only after the dimensions and physical orientation have been
    // stable for 3 samples. Never guess the rotation or wake input on a mismatch.
    fn frame(&mut self, source: CaptureSource, mismatch: bool,
             now: std::time::Instant) -> FrameDecision {
        use CaptureSource::*;
        if !mismatch {
            if source == Instruments { *self = Self::default(); }
            return FrameDecision::Publish;
        }
        let eligible = matches!(source, CoreDevice | Connect | Channel | Capture |
            Timeout | ConnectTimeout | GreetingTimeout | ChannelTimeout |
            FirstImageTimeout | NextImageTimeout);
        if eligible && self.next.is_none_or(|due| now >= due) {
            FrameDecision::ProbeDvt
        } else {
            FrameDecision::Hold
        }
    }
}

const FRAME_LIFETIME: Duration = Duration::from_millis(1500);

// Keep the idle gap for cheap captures. Slow transfers already pace their
// own service setup. Start the next request promptly, still one at a time.
fn capture_gap(source:CaptureSource, age:Duration) -> u64 {
    match source {
        CaptureSource::Instruments if age >= Duration::from_millis(650) => 25,
        CaptureSource::Instruments => 180,
        _ => 65,
    }
}

type ScreenReply = tokio::sync::oneshot::Sender<
    Result<(Vec<u8>, crate::png::PngDimensions, tokio::time::Instant), CaptureSource>
>;

async fn instruments_capture(mut adapter: tcp::handle::AdapterHandle, mut handshake: RsdHandshake,
                             mut rx: tokio::sync::mpsc::Receiver<ScreenReply>) {
    use idevice::dvt::{remote_server::RemoteServerClient, screenshot::ScreenshotClient, message::AuxValue};
    use tokio::time::timeout;
    // Some iPads return a valid first image, then stall on the same DTX
    // channel. Reuse the paired tunnel, but drop the reader and channel
    // after each image. There is only one outstanding request at a time.
    let mut first = true;
    while let Some(reply) = rx.recv().await {
        let attempt = async {
            if !handshake.services.contains_key(RemoteServerClient::rsd_service_name().as_ref()) {
                return Err(CaptureSource::Missing);
            }
            let mut server = timeout(Duration::from_secs(3),
                RemoteServerClient::connect_rsd(&mut adapter, &mut handshake)).await
                .map_err(|_| CaptureSource::ConnectTimeout)?
                .map_err(|_| CaptureSource::Connect)?;

            // Match the DTX greeting in idevice's RSD client. Consume the daemon's
            // capabilities on channel zero before asking for the screenshot service.
            let mut caps = plist::Dictionary::new();
            caps.insert("com.apple.private.DTXBlockCompression".into(), 0i64.into());
            caps.insert("com.apple.private.DTXConnection".into(), 1i64.into());
            let hello = async {
                server.root_channel().call_method(Some("_notifyOfPublishedCapabilities:"),
                    Some(vec![AuxValue::archived_value(plist::Value::Dictionary(caps))]), false).await?;
                server.read_message(0).await
            };
            let greeting = timeout(Duration::from_secs(3), hello).await
                .map_err(|_| CaptureSource::GreetingTimeout)?
                .map_err(|_| CaptureSource::Greeting)?;
            if greeting.data.as_ref().and_then(plist::Value::as_string) != Some("_notifyOfPublishedCapabilities:") {
                return Err(CaptureSource::Greeting);
            }
            let mut camera = timeout(Duration::from_secs(3), ScreenshotClient::new(&mut server)).await
                .map_err(|_| CaptureSource::ChannelTimeout)?
                .map_err(|_| CaptureSource::Channel)?;
            let wait = if first { 8 } else { 4 };
            let reason = if first { CaptureSource::FirstImageTimeout } else { CaptureSource::NextImageTimeout };
            let started = tokio::time::Instant::now();
            let bytes = timeout(Duration::from_secs(wait), camera.take_screenshot()).await
                .map_err(|_| reason)?.map_err(|_| CaptureSource::Capture)?;
            let size = validate_png(&bytes).map_err(|_| CaptureSource::InvalidPng)?;
            Ok((bytes, size, started))
        };
        let result = attempt.await;
        // Classify the next attempt separately when reopening after failure.
        first = result.is_err();
        // If the owner timed out, discard this reply. A late reply cannot satisfy
        // a new request; keep serving the next one until the session closes.
        let _ = reply.send(result);
    }
    std::future::pending().await
}

fn axes_conflict(d:crate::png::PngDimensions, state:&OrientationState) -> bool {
    let Ok(o) = effective_orientation(&state.orientation,&state.non_flat_orientation) else { return false };
    matches!(o, DhOrientation::LandscapeLeft | DhOrientation::LandscapeRight) != (d.width > d.height)
}

// A panel-order PNG can be wide in portrait. Require three stable samples
// instead of guessing orientation from IHDR. Swift aligns the actual pixels.
#[derive(Default)]
struct FrameStability {
    last: Option<(u32,u32,u32,bool)>,
    count: u8,
}
impl FrameStability {
    // Expiry revokes input, not the last verified display configuration.
    // Never retain a partial warmup, image, command, or HID state here.
    fn expire_input(&mut self) {
        if self.count < 3 { *self = Self::default(); }
    }

    fn qualify(&mut self, d:crate::png::PngDimensions, before:&OrientationState,
               after:&OrientationState, age:Duration) -> bool {
        if age >= FRAME_LIFETIME {
            // A slow request can invalidate an old match but cannot establish one.
            self.expire_input();
            if self.count >= 3 && !self.accept(d, before, after) { *self = Self::default(); }
            return false;
        }
        self.accept(d, before, after)
    }

    fn accept(&mut self, d: crate::png::PngDimensions,
              before: &OrientationState, after: &OrientationState) -> bool {
        let a = effective_orientation(&before.orientation,&before.non_flat_orientation).ok();
        let b = effective_orientation(&after.orientation,&after.non_flat_orientation).ok();
        if a.is_none() || a != b || before.locked != after.locked ||
           d.width < 2 || d.height < 2 || d.width == d.height {
            *self = Self::default();
            return false;
        }
        let key = (d.width as u32,d.height as u32,b.unwrap() as u32,after.locked);
        if self.last != Some(key) {
            self.last = Some(key);
            self.count = 0;
        }
        self.count = self.count.saturating_add(1);
        self.count >= 3
    }
}

fn png_input_command_allowed(command: &ControlCommand) -> bool {
    matches!(command, ControlCommand::Touch(_) | ControlCommand::Keyboard(_) |
                     ControlCommand::HardwareButton(crate::model::HardwareButtonIntent {
                         button: DhHardwareButton::Home, phase: DhButtonPhase::Tap
                     }) | ControlCommand::ReleaseAllInput)
}

#[cfg(test)]
mod png_input_tests {
    use super::*;
    #[test]
    fn bounded_dvt_recovery_only_after_success() {
        use CaptureSource::*;
        for reason in [Capture, NextImageTimeout, Connect, ChannelTimeout] {
            assert!(!retry_dvt(Switching, reason, 0));
            assert!(retry_dvt(Instruments, reason, 0));
            assert!(retry_dvt(Instruments, reason, 1));
            assert!(!retry_dvt(Instruments, reason, 2));
        }
        for reason in [Missing, Timeout, Disconnected, InvalidPng, Greeting] {
            assert!(!retry_dvt(Instruments, reason, 0));
        }
    }

    #[test]
    fn mismatched_fallback_reacquires_dvt_but_never_enables_input() {
        use CaptureSource::*;
        use FrameDecision::*;
        let start = std::time::Instant::now();
        let mut r = DvtRecovery::default();
        assert_eq!(r.frame(CoreDevice, true, start), ProbeDvt);
        assert_eq!(r.frame(Instruments, false, start), Publish);
        r.failed(start);
        assert_eq!(r.frame(NextImageTimeout, true, start), Hold);
        assert_eq!(r.frame(NextImageTimeout, false, start), Publish); // viable fallback
        let next = start + Duration::from_secs(2);
        assert_eq!(r.frame(NextImageTimeout, true, next), ProbeDvt);
        r.failed(next);
        assert_eq!(r.frame(FirstImageTimeout, true, next + Duration::from_secs(3)), Hold);
        assert_eq!(r.frame(FirstImageTimeout, true, next + Duration::from_secs(4)), ProbeDvt);
        assert_eq!(r.frame(Instruments, true, next), Hold);
        assert_eq!(r.frame(Instruments, false, next), Publish);
        assert!(r.next.is_none());
        for permanent in [Missing, Disconnected, InvalidPng, Greeting] {
            assert_eq!(r.frame(permanent, true, start), Hold);
        }
        for _ in 0..32 { r.failed(start); }
        assert_eq!(r.frame(Timeout, true, start + Duration::from_secs(15)), Hold);
        assert_eq!(r.frame(Timeout, true, start + Duration::from_secs(16)), ProbeDvt);
    }

    #[test]
    fn home_recovery_requires_three_new_usable_samples_before_input() {
        let o = OrientationState { orientation: Orientation::LandscapeLeft,
            non_flat_orientation: Orientation::LandscapeLeft, locked: false };
        let wide = crate::png::PngDimensions { width: 2420, height: 1668 };
        let tall = crate::png::PngDimensions { width: 1668, height: 2420 };
        let mut gate = FrameStability::default();
        let mut policy = DvtRecovery::default();
        let now = std::time::Instant::now();
        policy.failed(now); // Home -> DVT timeout -> CoreDevice
        for i in 0..5 {
            let fresh = gate.accept(tall, &o, &o);
            if fresh {
                assert_eq!(policy.frame(CaptureSource::NextImageTimeout,
                    axes_conflict(tall, &o), now), FrameDecision::Hold);
            } else { assert!(i < 2); }
        }
        assert_eq!(policy.frame(CaptureSource::NextImageTimeout, true,
            now + Duration::from_secs(2)), FrameDecision::ProbeDvt);
        // A source change always needs three samples, unlike age-only suspension.
        gate = FrameStability::default();
        assert!(!gate.accept(wide, &o, &o));
        assert!(!gate.accept(wide, &o, &o));
        assert!(gate.accept(wide, &o, &o));
        assert_eq!(policy.frame(CaptureSource::Instruments,
            axes_conflict(wide, &o), now), FrameDecision::Publish);
    }

    #[test]
    fn home_stall_recovers_only_on_a_fresh_image_of_the_same_display() {
        let state = |o:Orientation| OrientationState { orientation:o.clone(), non_flat_orientation:o, locked:false };
        let left = state(Orientation::LandscapeLeft);
        let right = state(Orientation::LandscapeRight);
        let wide = crate::png::PngDimensions { width:2420,height:1668 };
        let tall = crate::png::PngDimensions { width:1668,height:2420 };
        let ms = Duration::from_millis;
        let mut gate = FrameStability::default();
        for i in 1..=14 { assert_eq!(gate.qualify(wide,&left,&left,ms(158)), i >= 3); }
        gate.expire_input();
        assert!(!gate.qualify(wide,&left,&left,ms(4239)));
        assert!(gate.qualify(wide,&left,&left,ms(1211)));
        assert_eq!(capture_gap(CaptureSource::Instruments,ms(1211)),25);
        assert_eq!(capture_gap(CaptureSource::Instruments,ms(158)),180);
        gate.expire_input();
        assert!(!gate.qualify(wide,&left,&left,ms(1500)));
        assert!(!gate.qualify(wide,&left,&right,ms(100)));
        for i in 1..=3 { assert_eq!(gate.qualify(wide,&right,&right,ms(150)),i==3); }
        gate.expire_input();
        assert!(!gate.qualify(tall,&right,&right,ms(100)));
        assert!(!gate.qualify(wide,&right,&right,ms(100)));
        gate.expire_input();
        for i in 1..=3 { assert_eq!(gate.qualify(wide,&right,&right,ms(100)),i==3); }
        let mut locked = state(Orientation::LandscapeRight);
        locked.locked = true;
        assert!(!gate.qualify(wide,&right,&locked,ms(4200)));
        for i in 1..=3 { assert_eq!(gate.qualify(wide,&locked,&locked,ms(150)),i==3); }
    }

    #[test]
    fn screenshot_requires_stable_orientation_and_matching_dimensions() {
        fn state(orientation: Orientation) -> OrientationState {
            OrientationState {
                orientation: orientation.clone(),
                non_flat_orientation: orientation,
                locked: false,
            }
        }
        let left = state(Orientation::LandscapeLeft);
        let right = state(Orientation::LandscapeRight);
        let portrait = state(Orientation::Portrait);
        let wide = crate::png::PngDimensions { width: 2400, height: 1000 };
        let tall = crate::png::PngDimensions { width: 1000, height: 2400 };
        assert!(axes_conflict(wide,&portrait));
        assert!(axes_conflict(wide,&state(Orientation::PortraitUpsideDown)));
        assert!(axes_conflict(tall,&left) && axes_conflict(tall,&right));
        assert!(!axes_conflict(tall,&portrait) && !axes_conflict(wide,&left) && !axes_conflict(wide,&right));
        let mut gate = FrameStability::default();
        let panel = crate::png::PngDimensions { width: 2420, height: 1668 };
        for (image, orientation) in [(panel, &portrait), (tall, &portrait),
                (wide, &left), (wide, &right), (tall, &right)] {
            assert!(!gate.accept(image,orientation,orientation));
            assert!(!gate.accept(image,orientation,orientation));
            assert!(gate.accept(image,orientation,orientation));
            assert!(gate.accept(image,orientation,orientation));
        }
        assert!(!gate.accept(wide,&left,&right));
        assert!(!gate.accept(wide,&right,&right));
        assert!(!gate.accept(panel,&portrait,&portrait));
        assert!(!gate.accept(panel,&portrait,&portrait));
        assert!(gate.accept(panel,&portrait,&portrait));
        let mut locked = state(Orientation::Portrait);
        locked.locked = true;
        assert!(!gate.accept(panel,&portrait,&locked));
    }

    #[tokio::test]
    async fn keyboard_detaches_between_bursts_and_cancels_modifiers() {
        use std::{cell::RefCell, rc::Rc};
        #[derive(Default)]
        struct State { opens: usize, drops: usize, reports: Vec<Vec<u8>> }
        struct Sink(Rc<RefCell<State>>);
        impl Drop for Sink {
            fn drop(&mut self) { self.0.borrow_mut().drops += 1; }
        }
        impl KeyboardStateSink for Sink {
            async fn replace(&mut self, pressed: BTreeSet<KeyboardUsage>) -> Result<(), HidError> {
                self.0.borrow_mut().reports.push(pressed.into_iter().map(KeyboardUsage::raw).collect());
                Ok(())
            }
        }
        let state = Rc::new(RefCell::new(State::default()));
        let connect = || async {
            state.borrow_mut().opens += 1;
            Ok(Sink(state.clone()))
        };
        let mut keyboard = PngKeyboard::new();
        keyboard.send(KeyboardIntent::CancelAll, connect(), || true).await.unwrap();
        assert_eq!(state.borrow().opens, 0);
        let tap = KeyboardIntent::Tap { usage: 44, modifiers: 1 };
        keyboard.send(tap, connect(), || true).await.unwrap();
        let first_idle = keyboard.idle_at;
        keyboard.send(KeyboardIntent::Tap { usage: 4, modifiers: 0 }, connect(), || true).await.unwrap();
        assert!(keyboard.idle_at > first_idle);
        assert_eq!(state.borrow().opens, 1);
        assert_eq!(state.borrow().reports, vec![vec![44,224],vec![],vec![4],vec![]]);
        keyboard.detach().await.unwrap();
        assert_eq!(state.borrow().drops, 1);
        keyboard.send(KeyboardIntent::Down { usage: 44, modifiers: 8 }, connect(), || true).await.unwrap();
        keyboard.send(KeyboardIntent::CancelAll, connect(), || true).await.unwrap();
        assert_eq!(state.borrow().opens, 2);
        assert_eq!(state.borrow().drops, 2);
        assert!(keyboard.cleanup.pressed_keys.is_empty());
        assert_eq!(state.borrow().reports.last(), Some(&vec![]));
        let before = state.borrow().reports.len();
        keyboard.send(tap, connect(), || state.borrow().opens < 3).await.unwrap();
        assert_eq!(state.borrow().drops, 3);
        assert_eq!(&state.borrow().reports[before..], &[Vec::<u8>::new()]);
        keyboard.send(tap, connect(), || true).await.unwrap();
        keyboard.detach().await.unwrap();
        assert_eq!(state.borrow().drops, 4);
    }

    #[test]
    fn admits_gestures_keyboard_cleanup_but_not_video() {
        for intent in [TouchIntent::Down { x: 1, y: 2 }, TouchIntent::Move { x: 2, y: 3 },
                       TouchIntent::Up { x: 2, y: 3 }, TouchIntent::Cancel, TouchIntent::Tap { x: 1, y: 2 }] {
            assert!(png_input_command_allowed(&ControlCommand::Touch(intent)));
        }
        assert!(png_input_command_allowed(&ControlCommand::Keyboard(KeyboardIntent::Tap { usage: 4, modifiers: 0 })));
        assert!(png_input_command_allowed(&ControlCommand::ReleaseAllInput));
        assert!(!png_input_command_allowed(&ControlCommand::VideoNegotiation));
        assert!(!png_input_command_allowed(&ControlCommand::Rotate(RotationIntent::Left)));
        assert!(!png_input_command_allowed(&ControlCommand::VideoControlDatagram(crate::model::VideoControlDatagram { bytes: vec![] })));
    }
}
