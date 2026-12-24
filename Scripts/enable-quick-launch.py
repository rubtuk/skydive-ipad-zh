# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Patch only the disposable glide-pairing build tree."""
from pathlib import Path

src = Path('Rust/DeviceHubFFI/src')
protocol = src / 'protocol.rs'
text = protocol.read_text()
anchor = """    let mut next_capture = tokio::time::Instant::now();
    let result = 'probe: loop {"""
insert = """    let mut next_capture = tokio::time::Instant::now();
    // An adapter clone shares the authenticated tunnel. Keep the launch future
    // pinned across screenshots and drop it with the input loop on disconnect.
    let launches = quick_launch::serve(adapter.clone(), handshake.clone());
    tokio::pin!(launches);
    let result = 'probe: loop {"""
select = "                _ = cancellation.changed() => break 'probe Ok(()),"
if text.count(anchor) != 1 or text.count(select) != 1:
    raise SystemExit('Unexpected screenshot loop')
text = text.replace(anchor, insert).replace(select, select + """
                _ = &mut launches => unreachable!("launch worker never completes"),""")
(src / 'quick_launch.rs').write_bytes((Path(__file__).resolve().parents[1] / 'Patches/quick-launch.rs').read_bytes())
protocol.write_text(text + '\ninclude!("quick_launch.rs");\n')

# Record service initialization and *rejected* PNGs before the normal input gate.
sample = Path(__file__).resolve().parents[1] / 'Patches/orientation-sample.rs'
text = protocol.read_text()
start = text.index('async fn run_png_input_probe(')
end = text.index('fn publish_probe_screenshot(', start)
loop = text[start:end]
for number, marker in enumerate([
    'for name in [UNIVERSAL_HID_SERVICE', 'let mut universal_hid = stage(',
    'let mut indigo_hid = stage(', 'let mut orientation = stage(',
    'let mut keyboard = PngKeyboard::new()', 'let mut screen = open_screenshot_service('
], 1):
    if loop.count(marker) != 1:
        raise SystemExit('Unexpected input service stage: ' + marker)
    loop = loop.replace(marker, f'sky_sample({number});\n    ' + marker)
recovery = 'dvt_retries += 1;'
if loop.count(recovery) != 1:
    raise SystemExit('Missing capture recovery')
loop = loop.replace(recovery, recovery + """
                        sky_sample(18 | ((dvt_retries as u64) << 8) | ((received as u64) << 53));""")
marker = 'if ready {\n                        dvt_retries = 0;'
if loop.count(marker) != 1:
    raise SystemExit('Missing orientation gate')
loop = loop.replace(marker, 'sky_frame(dimensions, &previous_orientation, &after, ready, source);\n                    if late { sky_sample((skydive_frame_sample() & !255) | 21); }\n                    ' + marker)
protocol.write_text(text[:start] + loop + text[end:] + '\n' + sample.read_text())
