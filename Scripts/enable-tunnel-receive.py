# Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
"""Apply the local paired-tunnel receive fix only to the disposable build."""
from pathlib import Path
import hashlib
import io
import os
import tarfile
import subprocess

root = Path(__file__).resolve().parents[1]
assert Path.cwd().resolve() == (root / ".build/glide-pairing").resolve()
version = '0.1.6'
digest = '54408d8a86952b9f1cc009782ad7bbb4007a7caaba0599db441e0eae8785288c'
name = f'jktcp-{version}'
lock = Path('Rust/Cargo.lock')
entry = f'name = "jktcp"\nversion = "{version}"\n'
registry = f'source = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "{digest}"\n'
if lock.read_text().count(entry+registry) != 1:
    raise SystemExit("Unrecognized jktcp dependency in pinned Cargo.lock")
cache = Path(os.environ.get("CARGO_HOME", Path.home()/".cargo")) / "registry/cache"
cached = next(cache.glob(f'*/{name}.crate'), None)
if cached:
    package = cached.read_bytes()
elif os.environ.get("CARGO_NET_OFFLINE") == 'true':
    raise SystemExit("Pinned jktcp package unavailable offline")
else:
    package = subprocess.check_output([
        'curl', '--proto', '=https', '--fail', '--silent', '--show-error',
        '--max-time', '60', '--retry', '2', '--max-filesize', '1048576',
        f'https://static.crates.io/crates/jktcp/{name}.crate',
    ])
if hashlib.sha256(package).hexdigest() != digest:
    raise SystemExit("jktcp archive checksum mismatch")
vendor = Path("Vendor/jktcp")
with tarfile.open(fileobj=io.BytesIO(package), mode='r:gz') as archive:
    for info in archive:
        relative = Path(info.name).relative_to(name)
        if not info.isfile() or '..' in relative.parts: continue
        if relative.parts[0] != 'src' and relative.name not in ('Cargo.toml','README.md'): continue
        dst = vendor / relative
        dst.parent.mkdir(exist_ok=True,parents=True)
        dst.write_bytes(archive.extractfile(info).read())

def once(text, old, new):
    if text.count(old) != 1:
        raise SystemExit("Unexpected receive patch anchor: " + old)
    return text.replace(old,new)

adapter = vendor / 'src/adapter.rs'
s = adapter.read_text()
# Keep the peer from bursting a multi-MB screenshot into a 16 MiB window.
s = once(s, 'const OUR_WSCALE: u8 = 8;', 'const OUR_WSCALE: u8 = 2;')
s = once(s, '    peer_wscale: Option<u8>,', '    peer_wscale: Option<u8>,\n    incoming: ReceiveQueue,')
s = once(s, '            peer_wscale: None,','            peer_wscale: None,\n            incoming: ReceiveQueue::default(),')
# A buffered transport can accept the final ACK without sending it yet.
# Drain the underlying writer at the end of the existing flush path, which
# runs before blocking for more data, after packets, and on the adapter tick.
anchor = "        Ok(())\n    }\n\n    /// Check every connection for timed-out unacked segments."
s = once(s, anchor, anchor.replace("Ok(())", "self.peer.flush().await"))
start = s.index('                    } else if !res.payload.is_empty() {', s.index('if is_keepalive {'))
end = s.index('\n                }\n\n                ConnectionStatus::Error',start)
s = s[:start] + '''                    } else if !res.payload.is_empty() || res.flags.fin {
                        state.accept_segment(res.sequence_number, &res.payload, res.flags.fin);
                        // ACK the contiguous prefix even if this segment exposed a gap.
                        ack_me = Some(res.destination_port);
                    }''' + s[end:]
adapter.write_text(s + '\n' + (root/'Patches/tunnel-receive.rs').read_text())
manifest = Path('Rust/Cargo.toml')
manifest.write_text(manifest.read_text() + '\n[patch.crates-io]\njktcp = { path = "../Vendor/jktcp" }\n')
lock.write_text(once(lock.read_text(),entry+registry,entry))
protocol = Path('Rust/DeviceHubFFI/src/protocol.rs')
s = once(protocol.read_text(), 'pub extern "C" fn skydive_reset_sample() {',
         'pub extern "C" fn skydive_reset_sample() {\n    tcp::adapter::sky_reset_rx();')
s += '''
#[unsafe(no_mangle)]
pub extern "C" fn skydive_tunnel_receive_stats() -> u64 {
    tcp::adapter::sky_rx_stats()
}
'''
protocol.write_text(s + '\n' + (root/'Patches/tunnel-receive-tests.rs').read_text())
