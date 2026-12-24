#!/usr/bin/env python3
# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Package a compiled .app preserving modes. This is not a signed installable IPA."""
import plistlib
import subprocess
import stat
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
app = root / ".build/DerivedData/Build/Products/Release-iphoneos/CellUseDemo.app"
if not app.is_dir() or not (app / "CellUseDemo").is_file():
    raise SystemExit("Compiled CellUseDemo.app not found; run the macOS build first.")
# Validate generated products, including the nested Live Activity.
activity = app / "PlugIns/SkydiveActivity.appex"
for bundle in (app, activity):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    expected = plistlib.loads((root / "Config/Info.plist").read_bytes())["CFBundleVersion"]
    if info.get("CFBundleVersion") != expected:
        raise SystemExit(f"Unexpected build number in {bundle.name}")
    print(f"{info['CFBundleIdentifier']} build {expected}")
    if set(info.get("UIDeviceFamily", [])) != {1, 2}:
        raise SystemExit(f"Expected Universal device family in {bundle.name}")
    subprocess.run(["xcrun", "lipo", str(bundle / info["CFBundleExecutable"]),
                    "-verify_arch", "arm64"], check=True)
    if bundle == app:
        orientations = info.get("UISupportedInterfaceOrientations~ipad", [])
        if len(set(orientations)) != 4:
            raise SystemExit("Missing iPad orientations")
webrtc = app / "Frameworks/WebRTC.framework/WebRTC"
subprocess.run(["xcrun", "lipo", str(webrtc), "-verify_arch", "arm64"], check=True)
if any(p != activity for p in app.rglob("*.appex")):
    raise SystemExit("Unexpected extension in external-VPN build")
# DeviceHub used dlopen, so checking only linked frameworks misses regressions.
# Xcode may put the app code in a debug dylib instead of the main executable.
for binary in [app / "CellUseDemo", *app.glob("*.dylib")]:
    data = binary.read_bytes()
    if b"AVConference.framework/" in data or b"DHAVConferenceReceiver" in data:
        raise SystemExit(f"Unexpected private AVConference receiver in {binary.name}")
output = root / ".build/Skydive-iPad-ZH-Unsigned.ipa"
with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    for path in sorted(app.rglob("*")):
        name = "Payload/CellUseDemo.app/" + path.relative_to(app).as_posix()
        if path.is_symlink():
            info = zipfile.ZipInfo(name)
            info.create_system = 3
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(info, str(path.readlink()))
        elif path.is_file():
            archive.write(path, name)
print(f"Unsigned archive created: {output.name}. Signing and developer-image readiness are separate steps.")
