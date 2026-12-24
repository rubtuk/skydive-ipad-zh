// Diagnostics for the single owned local session. Never used to authorize input.
// A single atomic snapshot prevents torn width/height/rotation pairs.
static SKY_FRAME: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

// First valid DVT image size and total valid replies, even after fallback.
// Never retain the image itself or mix this evidence into the input gate.
static SKY_DVT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

#[unsafe(no_mangle)]
pub extern "C" fn skydive_dvt_evidence() -> u64 {
    SKY_DVT.load(std::sync::atomic::Ordering::Relaxed)
}

fn sky_sample(value:u64) {
    SKY_FRAME.store(value,std::sync::atomic::Ordering::Relaxed);
}

#[unsafe(no_mangle)]
pub extern "C" fn skydive_frame_sample() -> u64 {
    SKY_FRAME.load(std::sync::atomic::Ordering::Relaxed)
}

fn sky_frame(d:crate::png::PngDimensions, before:&OrientationState, after:&OrientationState, ready:bool, source:CaptureSource) {
    if source == CaptureSource::Instruments {
        let previous = skydive_dvt_evidence();
        let size = if previous == 0 { (d.width as u64) | ((d.height as u64) << 16) }
                   else { previous & 0xffff_ffff };
        let count = ((previous >> 32) + 1).min(u32::MAX as u64);
        SKY_DVT.store(size | (count << 32), std::sync::atomic::Ordering::Relaxed);
    }
    let effective = |s:&OrientationState| effective_orientation(&s.orientation,&s.non_flat_orientation)
        .unwrap_or(DhOrientation::Unknown) as u64;
    let stage:u64 = if ready { 8 } else if axes_conflict(d, after) { 19 } else { 7 };
    sky_sample(stage | ((d.width as u64) << 8) | ((d.height as u64) << 24)
        | (effective(before) << 40) | (effective(after) << 44)
        | ((orientation_value(&after.orientation) as u64) << 48)
        | ((after.locked as u64) << 52) | ((source as u64) << 53));
}

#[cfg(test)]
#[test]
fn skydive_orientation_snapshot() {
    let state = |o:Orientation| OrientationState { orientation:o.clone(), non_flat_orientation:o, locked:false };
    let d = crate::png::PngDimensions { width:1668,height:2420 };
    let p = state(Orientation::Portrait);
    let l = state(Orientation::LandscapeLeft);
    sky_frame(d,&l,&p,false,CaptureSource::Switching);
    assert_eq!(skydive_frame_sample() & 255,7);
    sky_frame(d,&p,&p,true,CaptureSource::Instruments);
    let sample = skydive_frame_sample();
    assert_eq!(sample & 255,8);
    assert_eq!(sample >> 53,2);
    assert_eq!((sample >> 8) & 65535,1668);
    assert_eq!((sample >> 24) & 65535,2420);
    assert_eq!((sample >> 44) & 15,1);
    assert_eq!(skydive_dvt_evidence() >> 32, 1);
    let rotated = crate::png::PngDimensions { width:2420,height:1668 };
    sky_frame(rotated,&l,&l,false,CaptureSource::Instruments);
    sky_frame(rotated,&l,&l,false,CaptureSource::NextImageTimeout);
    assert_eq!(skydive_dvt_evidence(), (2u64 << 32) | (2420u64 << 16) | 1668);
    skydive_reset_sample();
    assert_eq!(skydive_dvt_evidence(), 0);
}

// Clear the previous local session's evidence before a new connection attempt.
#[unsafe(no_mangle)]
pub extern "C" fn skydive_reset_sample() {
    SKY_DVT.store(0, std::sync::atomic::Ordering::Relaxed);
    sky_sample(0);
}
