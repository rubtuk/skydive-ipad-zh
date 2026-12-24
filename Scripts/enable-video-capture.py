# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Adapt the pinned DeviceHub HEVC control stream in the disposable build only.

The UI requires an explicit switch. Do not start system audio, and never publish
the initial (potentially clipped) CoreDevice screenshot as an HEVC frame.
"""
from pathlib import Path
p = Path('Rust/DeviceHubFFI/src/protocol.rs')
text = p.read_text()
remove = '''            require_control_services(&handshake)?;
            capture_screenshot(&readiness, &mut adapter, &mut handshake, &emitter).await?;
            run_control_stream('''
assert text.count(remove) == 1
text = text.replace(remove, '''            require_control_services(&handshake)?;
            sky_sample(17 | ((CaptureSource::Video as u64) << 53));
            run_control_stream(''')
a = text.index('async fn run_control_stream(')
b = text.index('fn input_trace_label(', a)
stream = text[a:b]
for start, end in [('    let audio_udp = stage(', '    let video_udp = stage('),
                   ('    let audio_call_id = ', '    let video_call_id = '),
                   ('    controls.enable_input();', '    emitter.phase(DhConnectionPhase::Streaming,')]:
    i = stream.index(start)
    stream = stream[:i] + stream[stream.index(end, i):]
assert 'audio_parameters' not in stream
stream = stream.replace('    let _audio_udp = audio_udp;', '''    let launches = quick_launch::serve(adapter.clone(), handshake.clone());
    tokio::pin!(launches);
    let mut previous = initial_orientation;
    let mut stable = FrameStability::default();
    let mut input_enabled = false;
    let mut orientation_timer = tokio::time::interval(Duration::from_millis(180));
    orientation_timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);''')
marker = '            datagram = video_udp.recv() => {'
assert stream.count(marker) == 1 and 'let mut input_enabled' in stream
# Even a 180 degree rotation can keep the codec's width and height unchanged.
# Hold input until the service, native frame configuration and Swift agree.
stream = stream.replace(marker, (Path(__file__).resolve().parents[1] / 'Patches/video-orientation.rs').read_text() + marker)
assert 'start_media_stream(audio' not in stream and 'audio_udp' not in stream
p.write_text(text[:a] + stream + text[b:])
