# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Run the full Glide check under iPadOS when Mac Vision cannot compile its model."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def e5rt_failure(log, pid):
    return any(
        f"glide-vision-check[{pid}:" in line
        and "[com.apple.TextRecognition:" in line
        and "e5rt_e5_compiler_compile call failed (Code: 11)" in line
        for line in log.splitlines()
    )


def choose_ipad(devices):
    candidates = []
    for runtime, entries in devices.items():
        match = re.fullmatch(r"com\.apple\.CoreSimulator\.SimRuntime\.iOS-(27)-(\d+)(?:-(\d+))?", runtime)
        if not match:
            continue
        for device in entries:
            kind = device.get("deviceTypeIdentifier", "")
            if device.get("isAvailable") and kind.startswith("com.apple.CoreSimulator.SimDeviceType.iPad"):
                version = tuple(int(part or 0) for part in match.groups())
                candidates.append((version, "A16" in kind, kind, runtime))
    if not candidates:
        raise RuntimeError("No available iPadOS 27 simulator. Accurate OCR is still unverified.")
    return max(candidates)[-2:]


def output(*args):
    return subprocess.check_output(args, text=True, timeout=60).strip()


def verify(tmp):
    sim = ("xcrun", "simctl")
    kind, runtime = choose_ipad(json.loads(output(*sim, "list", "devices", "available", "-j"))["devices"])
    print(f"[glide] Mac E5RT code 11. Repeating the full suite on {kind}, {runtime}", flush=True)
    sdk = output("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    compiler = ["xcrun", "--sdk", "iphonesimulator", "swiftc", "-swift-version", "6",
                "-sdk", sdk, "-target", "arm64-apple-ios27.0-simulator"]
    # Separate module search path so the Mac dylib cannot be linked by mistake.
    build = tmp / "ipad"
    build.mkdir()
    library = build / "libCellUse.a"
    binary = build / "glide-ipad-check"
    subprocess.run([*compiler, "-emit-module", "-emit-library", "-static", "-module-name", "CellUse",
                    *sorted(Path("Sources/CellUse").glob("*.swift")), "-o", library,
                    "-emit-module-path", build / "CellUse.swiftmodule"], check=True, timeout=90)
    subprocess.run([*compiler, "-I", build, "Examples/CellUseDemo/GlideAgent.swift",
                    tmp / "main.swift", library, "-o", binary], check=True, timeout=90)
    udid = output(*sim, "create", f"GlideVision-{os.getpid()}", kind, runtime)
    if not re.fullmatch(r"[0-9A-Fa-f-]{36}", udid):
        raise RuntimeError("simctl did not return a device identifier")
    try:
        subprocess.run([*sim, "bootstatus", udid, "-b"], check=True, timeout=180)
        check = subprocess.run([*sim, "spawn", udid, binary], text=True, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, timeout=90)
        print(check.stdout, flush=True)
        check.check_returncode()
        for label in ("single", "duplicate", "missing"):
            if f"[test-glide] {label} passed" not in check.stdout.splitlines():
                raise RuntimeError(f"Missing iPad OCR result for {label}")
        if "[test-glide] all three accurate OCR checks passed" not in check.stdout.splitlines():
            raise RuntimeError("iPad did not confirm full accurate OCR coverage")
    finally:
        # Leave pre-existing simulators alone.
        subprocess.run([*sim, "shutdown", udid], check=False, timeout=30)
        subprocess.run([*sim, "delete", udid], check=True, timeout=30)


if __name__ == "__main__":
    folder = Path(sys.argv[1]).resolve()
    if not e5rt_failure((folder / "vision-system.log").read_text(), int(sys.argv[2])):
        sys.exit("No matching E5RT error for this process. Keeping Mac Vision failure.")
    verify(folder)
