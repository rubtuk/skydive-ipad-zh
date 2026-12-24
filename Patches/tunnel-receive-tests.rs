// In-memory receive path with the same userspace TCP adapter as the iPad.
// No device, outbound sockets, or real images.
#[cfg(test)]
mod tunnel_receive_tests {
    use super::*;
    use idevice::tcp::packets::{Ipv6Packet, ProtocolNumber, TcpFlags, TcpPacket};
    use std::net::Ipv6Addr;
    use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream};

    const APP: Ipv6Addr = Ipv6Addr::LOCALHOST;
    const PEER: Ipv6Addr = Ipv6Addr::new(0xfd00, 0, 0, 0, 0, 0, 0, 2);
    const SERVICE: u16 = 3333;

    async fn take(stream: &mut DuplexStream) -> TcpPacket {
        let mut h = [0; 40];
        stream.read_exact(&mut h).await.unwrap();
        let mut body = vec![0; u16::from_be_bytes([h[4], h[5]]) as usize];
        stream.read_exact(&mut body).await.unwrap();
        TcpPacket::parse(&body).unwrap()
    }

    struct Pair {
        peer: DuplexStream,
        data: tcp::handle::StreamHandle,
        port: u16,
        ack: u32,
        base: u32,
        _adapter: tcp::handle::AdapterHandle,
    }
    impl Pair {
        async fn open() -> Self {
            Self::open_with_buffer(false).await
        }
        async fn open_with_buffer(buffer_ack: bool) -> Self {
            let (pipe, mut peer) = tokio::io::duplex(256 * 1024);
            // A bare IPv6 ACK fits this buffer. The SYN with options does not.
            // A buffered transport can accept a final ACK before it is sent.
            let pipe = tokio::io::BufWriter::with_capacity(if buffer_ack { 61 } else { 0 }, pipe);
            let adapter = tcp::adapter::Adapter::new(Box::new(pipe), APP.into(), PEER.into())
                .to_async_handle();
            let mut clone = adapter.clone();
            let open = tokio::spawn(async move { clone.connect(SERVICE).await.unwrap() });
            let syn = take(&mut peer).await;
            assert!(syn.flags.syn);
            let port = syn.source_port;
            let ack = syn.sequence_number.wrapping_add(1);
            let base = u32::MAX - 100_000;
            let reply = TcpPacket::create(
                PEER.into(),
                APP.into(),
                SERVICE,
                port,
                base - 1,
                ack,
                TcpFlags {
                    syn: true,
                    ack: true,
                    ..Default::default()
                },
                65535,
                &[],
                &[],
            );
            peer.write_all(&Ipv6Packet::create(
                PEER,
                APP,
                ProtocolNumber::Tcp,
                64,
                &reply,
            ))
            .await
            .unwrap();
            assert_eq!(take(&mut peer).await.acknowledgment_number, base);
            Self {
                peer,
                data: open.await.unwrap(),
                port,
                ack,
                base,
                _adapter: adapter,
            }
        }
        async fn send(&mut self, offset: usize, bytes: &[u8]) {
            self.segment(offset, bytes, false).await;
        }
        async fn segment(&mut self, offset: usize, bytes: &[u8], fin: bool) {
            let seg = TcpPacket::create(
                PEER.into(),
                APP.into(),
                SERVICE,
                self.port,
                self.base.wrapping_add(offset as u32),
                self.ack,
                TcpFlags {
                    ack: true,
                    fin,
                    ..Default::default()
                },
                65535,
                &[],
                bytes,
            );
            self.peer
                .write_all(&Ipv6Packet::create(
                    PEER,
                    APP,
                    ProtocolNumber::Tcp,
                    64,
                    &seg,
                ))
                .await
                .unwrap();
        }
        async fn received(&mut self, offset: usize, bytes: &[u8]) {
            let mut out = vec![0; bytes.len()];
            tokio::time::timeout(Duration::from_millis(500), self.data.read_exact(&mut out))
                .await
                .unwrap_or_else(|_| panic!("no contiguous delivery at byte {offset}"))
                .unwrap();
            assert_eq!(out, bytes);
        }
        async fn acknowledged(&mut self, offset: usize) {
            let ack = tokio::time::timeout(Duration::from_millis(500), take(&mut self.peer))
                .await
                .unwrap_or_else(|_| panic!("no cumulative ACK at byte {offset}"));
            assert_eq!(
                ack.acknowledgment_number,
                self.base.wrapping_add(offset as u32)
            );
        }
    }
    fn run(f: impl Future<Output = ()>) {
        tokio::runtime::Builder::new_current_thread()
            .enable_time()
            .build()
            .unwrap()
            .block_on(async {
                tokio::time::timeout(Duration::from_secs(12), f)
                    .await
                    .expect("receive deadline");
            });
    }

    #[test]
    fn ordered_stream_and_partial_retransmit() {
        run(async {
            let mut p = Pair::open().await;
            p.send(0, b"abcd").await;
            p.received(0, b"abcd").await;
            p.acknowledged(4).await;
            p.send(2, b"cdef").await;
            p.received(4, b"ef").await;
            p.acknowledged(6).await;
        });
    }

    #[test]
    fn large_transfer_crosses_sequence_wrap_and_one_delayed_chunk() {
        run(async {
            const GAP: usize = 3_453_984;
            let mut p = Pair::open().await;
            let payload: Vec<u8> = (0..9_428_159).map(|i| (i % 251) as u8).collect();
            let mut pos = 0;
            while pos < payload.len() {
                if pos == GAP {
                    // Three later chunks arrive before the delayed segment.
                    for offset in [8192, 4096, 12288] {
                        p.send(pos + offset, &payload[pos + offset..pos + offset + 4096])
                            .await;
                        p.acknowledged(pos).await;
                    }
                    p.send(pos, &payload[pos..pos + 4096]).await;
                    p.received(pos, &payload[pos..pos + 16384]).await;
                    pos += 16384;
                } else {
                    let end = (pos + 12000).min(if pos < GAP { GAP } else { payload.len() });
                    p.send(pos, &payload[pos..end]).await;
                    p.received(pos, &payload[pos..end]).await;
                    pos = end;
                }
                p.acknowledged(pos).await;
            }
        });
    }

    #[test]
    fn duplicate_and_outside_window_are_not_delivered() {
        run(async {
            let mut p = Pair::open().await;
            p.send(300000, b"xyz").await;
            p.acknowledged(0).await;
            for _ in 0..2 {
                p.send(4, b"efgh").await;
                p.acknowledged(0).await;
            }
            p.send(3, b"def").await;
            p.acknowledged(0).await;
            p.send(0, b"abc").await;
            p.received(0, b"abcdefgh").await;
            p.acknowledged(8).await;
            p.send(0, b"abcdefgh").await;
            p.acknowledged(8).await;
            p.send(8, b"ij").await;
            p.received(8, b"ij").await;
            p.acknowledged(10).await;
        });
    }

    #[test]
    fn fin_waits_for_missing_prefix() {
        run(async {
            let mut p = Pair::open().await;
            p.segment(4, b"efgh", true).await;
            p.acknowledged(0).await;
            p.send(0, b"abcd").await;
            p.received(0, b"abcdefgh").await;
            p.acknowledged(9).await;
            let mut tail = [0u8; 1];
            // StreamHandle represents remote channel closure as BrokenPipe.
            assert_eq!(
                p.data.read(&mut tail).await.unwrap_err().kind(),
                std::io::ErrorKind::BrokenPipe
            );
        });
    }

    #[test]
    fn flushes_last_ack_without_needing_a_following_packet() {
        run(async {
            let mut p = tokio::time::timeout(Duration::from_secs(1), Pair::open_with_buffer(true))
                .await
                .expect("buffered ACK was never flushed");
            p.send(0, b"first").await;
            p.acknowledged(5).await;
            p.received(0, b"first").await;
        });
    }

    #[test]
    fn multipart_reply_survives_buffered_acks_and_reordered_tcp() {
        use super::skydive_multipart_tests::{fragments, frame};
        use idevice::dvt::message::SkydiveMessageReader;
        use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
        run(async {
            let mut p = Pair::open_with_buffer(true).await;
            let payload: Vec<u8> = (0..9_428_159).map(|i| (i % 251) as u8).collect();
            let message = frame(42, 1, 1, plist::Value::Data(payload.clone()));
            let body_len = message.len() as u64 - 32;
            let wire = fragments(&message, 65504).concat();
            let mut pos = 0;
            // A late segment spans a fragment boundary. Deliver the following
            // segment first and retransmit a prefix of the missing one.
            let edge = 53 * 65536 + 32;
            while pos < wire.len() {
                let end = (pos + 1220).min(wire.len());
                if pos < edge && end >= edge {
                    p.send(end, &wire[end..end + 1220]).await;
                    p.acknowledged(pos).await;
                    p.send(pos - 100, &wire[pos - 100..end]).await;
                    pos = end + 1220;
                } else {
                    p.send(pos, &wire[pos..end]).await;
                    pos = end;
                }
                p.acknowledged(pos).await;
            }
            let stats = AtomicU64::new(0);
            let mut reader = SkydiveMessageReader::default();
            let got = reader.next(&mut p.data, &stats).await.unwrap();
            assert!(got.data == Some(plist::Value::Data(payload)));
            assert_eq!(stats.load(Relaxed), (body_len << 32) | body_len);
        });
    }
}
