// Modified for the rubtuk iPadOS adaptation (2026); see MODIFICATIONS.md.
#import <WebRTC/RTCAudioDevice.h>

// The session owner explicitly starts and stops the physical microphone.
// WebRTC negotiation alone must never turn it on.
@interface SkydiveAudio : NSObject <RTCAudioDevice>
- (BOOL)startCapture;
- (void)stopCapture;
- (void)enableCaptionSamples:(BOOL)enabled;
- (NSUInteger)readCaptionSamples:(int16_t * _Nonnull)out capacity:(NSUInteger)capacity;
@property(nonatomic,readonly) uint64_t waveformSnapshot;
@property(nonatomic,readonly) NSUInteger inputFrames;
@property(nonatomic,readonly) NSUInteger deliveredFrames;
@property(nonatomic,readonly) BOOL hasSignal;
@property(nonatomic,readonly) int32_t lastStatus;
@end
