#[cfg(test)]
mod skydive_multipart_tests {
    use super::*;
    use idevice::dvt::message::{Message, MessageHeader, PayloadHeader, SkydiveMessageReader};
    use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

    pub(super) fn frame(id:u32, channel:i32, conversation:u32, data:plist::Value) -> Vec<u8> {
        Message::new(MessageHeader::new(0,1,id,conversation,channel,false),
                     PayloadHeader::default(),None,Some(data)).serialize()
    }

    pub(super) fn fragments(frame:&[u8], piece:usize) -> Vec<Vec<u8>> {
        let body = &frame[32..];
        let parts = body.len().div_ceil(piece) + 1;
        let header = |index:usize, len:usize| {
            let mut h = frame[..32].to_vec();
            h[8..10].copy_from_slice(&(index as u16).to_le_bytes());
            h[10..12].copy_from_slice(&(parts as u16).to_le_bytes());
            h[12..16].copy_from_slice(&(len as u32).to_le_bytes());
            h
        };
        let mut result = vec![header(0,body.len())];
        for (i,chunk) in body.chunks(piece).enumerate() {
            let mut part = header(i+1,chunk.len());
            part.extend_from_slice(chunk);
            result.push(part);
        }
        result
    }

    #[test]
    fn large_reply_interleaved_with_control_notification_and_multipart_reply() {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap();
        runtime.block_on(async {
            // A large archived NSData, like a busy iPad Home screenshot.
            let pixels: Vec<u8> = (0..3_600_000).map(|i| (i%251) as u8).collect();
            let screen = frame(41,1,1,plist::Value::Data(pixels.clone()));
            let screen_parts = fragments(&screen,128*1024);
            let other = frame(92,3,1,plist::Value::Data(vec![42;190_000]));
            let other_parts = fragments(&other,64*1024);
            let notify = frame(93,0,0,plist::Value::String("_unrelatedNotification".into()));
            let mut wire = vec![];
            wire.extend_from_slice(&screen_parts[0]);
            wire.extend_from_slice(&screen_parts[1]);
            wire.extend_from_slice(&notify);
            wire.extend_from_slice(&other_parts[0]);
            wire.extend_from_slice(&other_parts[2]); // out-of-order body fragment
            wire.extend_from_slice(&screen_parts[3]);
            wire.extend_from_slice(&other_parts[1]);
            for part in &other_parts[3..] { wire.extend_from_slice(part); }
            wire.extend_from_slice(&screen_parts[2]);
            for part in &screen_parts[4..] { wire.extend_from_slice(part); }
            // Demonstrate the pinned old parser will not deliver the notification.
            let bad_wire = wire.clone();
            let old = tokio::spawn(async move { Message::from_reader(&mut bad_wire.as_slice()).await }).await;
            assert!(!matches!(old, Ok(Ok(ref m)) if m.data == Some(plist::Value::String("_unrelatedNotification".into()))));
            let progress=AtomicU64::new(0);
            let mut reader = SkydiveMessageReader::default();
            let mut bytes = wire.as_slice();
            assert_eq!(reader.next(&mut bytes,&progress).await.unwrap().data,Some(plist::Value::String("_unrelatedNotification".into())));
            assert_eq!(reader.next(&mut bytes,&progress).await.unwrap().data,Some(plist::Value::Data(vec![42;190_000])));
            assert_eq!(reader.next(&mut bytes,&progress).await.unwrap().data,Some(plist::Value::Data(pixels)));
            assert!(bytes.is_empty());
            let stats=progress.load(Relaxed);
            assert_eq!((stats >> 32,stats as u32 as u64),(screen.len() as u64-32,screen.len() as u64-32));
        });
    }

    #[test]
    fn production_camera_receives_fragmented_large_reply_across_control_message() {
        use idevice::dvt::{remote_server::RemoteServerClient,screenshot::ScreenshotClient};
        use tokio::io::{AsyncReadExt,AsyncWriteExt};
        async fn read_request(peer: &mut tokio::io::DuplexStream) -> u32 {
            let mut h=[0u8;32]; peer.read_exact(&mut h).await.unwrap();
            let len=u32::from_le_bytes(h[12..16].try_into().unwrap()) as usize;
            let mut body=vec![0u8;len]; peer.read_exact(&mut body).await.unwrap();
            u32::from_le_bytes(h[16..20].try_into().unwrap())
        }
        let runtime=tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap();
        runtime.block_on(async {
            let payload: Vec<u8> = (0..9_200_000).map(|i| (i%251) as u8).collect();
            let output=payload.clone();
            let (client,mut peer)=tokio::io::duplex(16*1024);
            let sender=tokio::spawn(async move {
                let channel_id=read_request(&mut peer).await;
                let ack=Message::new(MessageHeader::new(0,1,channel_id,1,0,false),
                    PayloadHeader::default(),None,None).serialize();
                peer.write_all(&ack).await.unwrap();
                let capture_id=read_request(&mut peer).await;
                let screen=frame(capture_id,1,1,plist::Value::Data(payload));
                let parts=fragments(&screen,128*1024);
                for (i,part) in parts.iter().enumerate() {
                    if i==8 {
                        let notice=frame(1000,0,0,plist::Value::String("_unrelatedNotification".into()));
                        peer.write_all(&notice).await.unwrap();
                    }
                    peer.write_all(part).await.unwrap();
                }
            });
            let mut dvt=RemoteServerClient::new(client);
            let mut camera=tokio::time::timeout(Duration::from_secs(5),ScreenshotClient::new(&mut dvt)).await.unwrap().unwrap();
            let received=tokio::time::timeout(Duration::from_secs(5),camera.take_screenshot()).await.unwrap().unwrap();
            assert_eq!(received,output);
            sender.await.unwrap();
        });
    }

    #[test]
    fn malformed_dtx_lengths_and_fragments_fail_without_panics_or_huge_allocation() {
        let runtime = tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap();
        runtime.block_on(async {
            let sample=frame(5,1,1,plist::Value::Data(vec![42;300_000]));
            let mut over=sample.clone();
            over[12..16].copy_from_slice(&u32::MAX.to_le_bytes());
            let mut malformed=sample.clone();
            malformed[36..40].copy_from_slice(&u32::MAX.to_le_bytes());
            let mut count=sample.clone();
            count[10..12].copy_from_slice(&0u16.to_le_bytes());
            let parts=fragments(&sample,128*1024);
            let mut duplicate=parts[0].clone(); duplicate.extend_from_slice(&parts[1]); duplicate.extend_from_slice(&parts[1]);
            let mut missing=parts[1].clone();
            let progress=AtomicU64::new(0);
            for bytes in [&mut over,&mut malformed,&mut count,&mut duplicate,&mut missing] {
                assert!(SkydiveMessageReader::default().next(&mut bytes.as_slice(),&progress).await.is_err());
            }
            // Truncated fragment exposes only sanitized payload progress;
            // it can never be considered a complete message.
            let mut truncated=parts[0].clone();
            truncated.extend_from_slice(&parts[1][..32+4096]);
            assert!(SkydiveMessageReader::default().next(&mut truncated.as_slice(),&progress).await.is_err());
            assert_eq!(progress.load(Relaxed) as u32,4096);
            assert_eq!(progress.load(Relaxed)>>32,sample.len() as u64-32);
        });
    }
}
