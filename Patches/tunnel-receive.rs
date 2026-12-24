// The inner TCP stream is carried by a local paired-device tunnel. Keep only
// data inside one advertised receive window. Sequence offsets wrap at 2^32.
const SKY_WINDOW: usize = ((u16::MAX - 1) as usize) << OUR_WSCALE;
const SKY_MAX_PENDING: usize = 512;
static SKY_RX: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
pub fn sky_rx_stats() -> u64 {
    SKY_RX.load(std::sync::atomic::Ordering::Relaxed)
}
pub fn sky_reset_rx() {
    SKY_RX.store(0, std::sync::atomic::Ordering::Relaxed);
}
// Device-wide counters for this process, not per-image provenance.
// 16-bit saturating fields: ahead, overlapping new tail, drained, refused.
fn sky_count(shift: u32) {
    use std::sync::atomic::Ordering::Relaxed;
    let _ = SKY_RX.fetch_update(Relaxed, Relaxed, |v| {
        ((v >> shift) & 0xffff != 0xffff).then(|| v + (1u64 << shift))
    });
}

#[derive(Clone, Debug, Default)]
struct ReceiveQueue {
    ranges: Vec<(u32, Vec<u8>)>,
    bytes: usize,
    fin: Option<u32>,
}
impl ConnectionState {
    fn accept_segment(&mut self, seq: u32, data: &[u8], fin: bool) {
        let offset = seq.wrapping_sub(self.ack) as i32;
        let end = offset as i64 + data.len() as i64;
        if end > SKY_WINDOW as i64
            || self
                .incoming
                .fin
                .is_some_and(|at| end > at.wrapping_sub(self.ack) as i64)
        {
            sky_count(48);
            return;
        }
        if fin && end >= 0 {
            self.incoming
                .fin
                .get_or_insert(seq.wrapping_add(data.len() as u32));
        }
        if offset > 0 && !data.is_empty() {
            sky_count(0);
            let q = &mut self.incoming;
            if q.ranges
                .iter()
                .any(|(s, b)| *s == seq && b.len() >= data.len())
            {
                return;
            }
            if q.bytes + data.len() > SKY_WINDOW || q.ranges.len() >= SKY_MAX_PENDING {
                sky_count(48);
                return;
            }
            q.ranges.push((seq, data.to_vec()));
            q.bytes += data.len();
            return;
        }
        if offset <= 0 && end > 0 {
            let skip = offset.unsigned_abs() as usize;
            if seq_lt(seq, self.ack) {
                sky_count(16);
            }
            self.read_buffer.extend_from_slice(&data[skip..]);
            self.ack = self.ack.wrapping_add(end as u32);
            // Only now expose ranges that have become contiguous, trimming
            // retransmitted prefixes. Never deliver the same byte twice.
            while let Some(index) = self
                .incoming
                .ranges
                .iter()
                .position(|(s, _)| seq_lte(*s, self.ack))
            {
                let (s, bytes) = self.incoming.ranges.swap_remove(index);
                self.incoming.bytes -= bytes.len();
                let skip = self.ack.wrapping_sub(s) as usize;
                if skip >= bytes.len() {
                    continue;
                }
                if self
                    .incoming
                    .fin
                    .is_some_and(|at| bytes.len() - skip > at.wrapping_sub(self.ack) as usize)
                {
                    sky_count(48);
                    continue;
                }
                self.read_buffer.extend_from_slice(&bytes[skip..]);
                self.ack = s.wrapping_add(bytes.len() as u32);
                sky_count(32);
            }
        }
        if self.incoming.fin == Some(self.ack) {
            self.ack = self.ack.wrapping_add(1);
            self.status = ConnectionStatus::Error(ErrorKind::UnexpectedEof);
        }
    }
}
