// Build 84: connection-local bounded DTX fragment reassembly.
// All data stays in the existing authenticated connection, in memory only.
use std::collections::HashMap as SkyMap;
use std::sync::atomic::{AtomicU64 as SkyAtomic, Ordering as SkyOrdering};

const SKY_MAX_DTX_BYTES: usize = 32 * 1024 * 1024;
const SKY_MAX_DTX_MESSAGES: usize = 32;
const SKY_MAX_DTX_FRAGMENTS: u16 = 8192;

fn sky_bad_dtx(label: &'static str) -> IdeviceError {
    IdeviceError::Socket(std::io::Error::new(std::io::ErrorKind::InvalidData, label))
}

struct SkyPartial {
    header: MessageHeader,
    data: Vec<u8>,
    slots: Vec<(u16, usize, usize)>,
    seen: Vec<bool>,
}

#[derive(Default)]
pub struct SkydiveMessageReader {
    partial: SkyMap<(u32,u32,i32), SkyPartial>,
    reserved: usize,
}

impl SkydiveMessageReader {
    /// Completed and incomplete fragmented messages never share a buffer.
    /// Progress is packed as declared payload bytes (high) / received (low).
    /// It describes the most recently active large or multipart message, not PNG size.
    pub async fn next<R: AsyncRead + Unpin>(&mut self, reader: &mut R, progress: &SkyAtomic)
        -> Result<Message, IdeviceError> {
        loop {
            let mut raw = [0u8; 32];
            reader.read_exact(&mut raw).await?;
            let u32_at = |i| u32::from_le_bytes(raw[i..i+4].try_into().unwrap());
            let u16_at = |i| u16::from_le_bytes(raw[i..i+2].try_into().unwrap());
            let wire_channel = i32::from_le_bytes(raw[24..28].try_into().unwrap());
            let conversation_index = u32_at(20);
            let channel = if conversation_index.is_multiple_of(2) {
                wire_channel.checked_neg().ok_or_else(|| sky_bad_dtx("Invalid channel"))?
            } else { wire_channel };
            let header = MessageHeader {
                magic: u32_at(0), header_len: u32_at(4),
                fragment_id: u16_at(8), fragment_count: u16_at(10),
                length: u32_at(12), identifier: u32_at(16),
                conversation_index, channel, expects_reply: u32_at(28) & 1 != 0,
            };
            if header.magic != 0x1F3D5B79 || !(32..=4096).contains(&header.header_len) ||
               header.fragment_count == 0 || header.fragment_count > SKY_MAX_DTX_FRAGMENTS ||
               header.fragment_id >= header.fragment_count {
                return Err(sky_bad_dtx("Invalid DTX fragment header"));
            }
            if header.header_len > 32 {
                let mut extended = vec![0u8; header.header_len as usize - 32];
                reader.read_exact(&mut extended).await?;
            }
            let len = header.length as usize;
            let key = (header.identifier, header.conversation_index, header.channel);
            if len > SKY_MAX_DTX_BYTES {
                return Err(sky_bad_dtx("DTX fragment exceeds size limit"));
            }
            if header.fragment_count == 1 {
                if self.reserved + len > SKY_MAX_DTX_BYTES || self.partial.contains_key(&key) {
                    return Err(sky_bad_dtx("Invalid DTX single fragment"));
                }
                let mut body = vec![0u8; len];
                if len >= 128 * 1024 {
                    progress.store((len as u64) << 32, SkyOrdering::Relaxed);
                    let mut filled = 0;
                    while filled < len {
                        let got=reader.read(&mut body[filled..]).await?;
                        if got == 0 {
                            return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "DTX message ended").into());
                        }
                        filled += got;
                        progress.store(((len as u64) << 32) | filled as u64, SkyOrdering::Relaxed);
                    }
                } else { reader.read_exact(&mut body).await?; }
                return Self::decode(header, body);
            }
            if header.fragment_id == 0 {
                if len < 16 || self.reserved + len > SKY_MAX_DTX_BYTES ||
                   self.partial.len() >= SKY_MAX_DTX_MESSAGES || self.partial.contains_key(&key) {
                    return Err(sky_bad_dtx("Invalid DTX multipart start"));
                }
                self.reserved += len;
                self.partial.insert(key, SkyPartial {
                    header, data: Vec::with_capacity(len),
                    slots: Vec::new(), seen: vec![false; header.fragment_count as usize],
                });
                progress.store((len as u64) << 32, SkyOrdering::Relaxed);
                continue; // first multipart fragment has no body
            }
            let part = self.partial.get_mut(&key)
                .ok_or_else(|| sky_bad_dtx("DTX fragment without start"))?;
            let n = header.fragment_id as usize;
            let declared = part.header.length as usize;
            if header.fragment_count != part.header.fragment_count || part.seen[n] ||
               len == 0 || part.data.len() + len > declared {
                return Err(sky_bad_dtx("DTX multipart count or size mismatch"));
            }
            let offset = part.data.len();
            part.data.resize(offset + len, 0);
            // Retain progress even if the transport stops mid-fragment.
            let mut filled = 0;
            while filled < len {
                let got = reader.read(&mut part.data[offset + filled..offset + len]).await?;
                if got == 0 {
                    return Err(std::io::Error::new(std::io::ErrorKind::UnexpectedEof, "DTX fragment ended").into());
                }
                filled += got;
                progress.store(((declared as u64) << 32) | ((offset + filled) as u64), SkyOrdering::Relaxed);
            }
            part.seen[n] = true;
            part.slots.push((header.fragment_id, offset, len));
            if part.slots.len() != (part.header.fragment_count - 1) as usize { continue; }
            let mut part = self.partial.remove(&key).unwrap();
            self.reserved -= declared;
            if part.data.len() != declared {
                return Err(sky_bad_dtx("DTX assembled length mismatch"));
            }
            // Normal multipart frames are already in order; no second large copy.
            if !part.slots.iter().enumerate().all(|(i,slot)| slot.0 as usize == i+1) {
                part.slots.sort_unstable_by_key(|slot| slot.0);
                let mut ordered = Vec::with_capacity(declared);
                for (_,offset,len) in part.slots { ordered.extend_from_slice(&part.data[offset..offset+len]); }
                part.data = ordered;
            }
            return Self::decode(part.header, part.data);
        }
    }

    fn decode(header: MessageHeader, body: Vec<u8>) -> Result<Message, IdeviceError> {
        if body.len() < 16 { return Err(sky_bad_dtx("Missing DTX payload header")); }
        let pheader = PayloadHeader {
            msg_type: body[0], flags_a: body[1], flags_b: body[2], reserved: body[3],
            aux_length: u32::from_le_bytes(body[4..8].try_into().unwrap()),
            total_length: u32::from_le_bytes(body[8..12].try_into().unwrap()),
            flags: u32::from_le_bytes(body[12..16].try_into().unwrap()),
        };
        let total = pheader.total_length as usize;
        let aux_len = pheader.aux_length as usize;
        if aux_len > total || total > body.len() - 16 {
            return Err(sky_bad_dtx("Invalid DTX payload lengths"));
        }
        let data_start = 16 + aux_len;
        let aux = if aux_len > 0 { Some(Aux::from_bytes(body[16..data_start].to_vec())?) } else { None };
        let raw = &body[data_start..16+total];
        let data = if raw.is_empty() { None } else {
            Some(ns_keyed_archive::decode::from_bytes(raw).map_err(DvtError::from)?)
        };
        let raw_data = (!raw.is_empty()).then(|| raw.to_vec());
        Ok(Message { message_header: header, payload_header: pheader, aux, data, raw_data })
    }
}
