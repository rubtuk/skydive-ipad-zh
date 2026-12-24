#!/usr/bin/env bash
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Use the app entry points and replace only Apple frameworks and the RTC host.
{
    cat <<'SWIFT'
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
SWIFT
    sed -n '/^@MainActor final class CallOverlay:/,/^}/p' Examples/CellUseDemo/CallOverlay.swift
    sed -n '/^struct OverlayAnchor: UIViewRepresentable/,/^}/p' Examples/CellUseDemo/CallOverlay.swift
    cat <<'SWIFT'
@MainActor final class Session {
    let overlay = CallOverlay()
    var connected = true, streaming = true, leftApp = false, paused = false
    var quietInput = false, audioReady = true
    var issue: ControlIssue?, note: SessionNote?
    var conversation = CallConversation()
    struct Feedback { var pending: Date? }
    var feedback = Feedback()
SWIFT
    sed -n '/^    private var caption: CallCaption {/,/^    }/p; /^    func toggleOverlay()/,/^    }/p; /^    func refreshOverlay(/,/^    }/p' Examples/CellUseDemo/GlideLive.swift
    echo '}'
    # Exercise the real frame cache, force redraw and flush with a fake renderer.
    echo '@MainActor final class CaptionSurface: UIView {'
    echo '    let display = TestDisplay()'
    echo '    private func enqueue(_ caption: CallCaption) -> Bool { display.enqueue(caption) }'
    sed -n '/^    private(set) var last: CallCaption?/,/^    private func enqueue(/p' Examples/CellUseDemo/CallOverlay.swift | sed '$d'
    echo '}'
} > "$tmp/Overlay.swift"
# Report both independent suites even if one fails to compile or run.
failed=0
if swiftc -swift-version 6 Examples/SharedBrand/SessionNote.swift Examples/CellUseDemo/CallConversation.swift \
    "$tmp/Overlay.swift" Tests/iPad/OverlayTests.swift -o "$tmp/overlay"; then
    "$tmp/overlay" || failed=1
else
    failed=1
fi

{
    echo 'import Foundation'
    sed -n '/^@MainActor final class LocalCaptions/,/^}/p; /^enum CaptionAuthorization/,/^}/p' Examples/CellUseDemo/LocalCaptions.swift
    cat <<'SWIFT'
@MainActor final class Preference {
    var enabled = false, requesting = false
    var message: String?
SWIFT
    sed -n '/^    private func setEnabled(/,/^    }/p' Examples/CellUseDemo/LocalCaptions.swift | sed 's/private func setEnabled/func setEnabled/'
    echo '}'
} > "$tmp/Speech.swift"
if swiftc -swift-version 6 -enable-actor-data-race-checks "$tmp/Speech.swift" Tests/iPad/SpeechTests.swift -o "$tmp/speech"; then
    "$tmp/speech" || failed=1
else
    failed=1
fi
exit "$failed"
