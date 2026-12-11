// Objective-C face of the C++ Interstellar kernel, imported into Swift via the bridging header.
// Everything real-time lives in C++; Swift never runs on the audio thread.
#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

#define IS_MAX_PARTICLES 36

/// Plain snapshot of the engine for the visuals and readouts (copied on the main thread, ~60 times a second).
typedef struct {
    float inLevel, outLevel, wetLevel;
    float chroma[12];
    int   hasKey, root, minor, segIndex, segments, activeParticles;
    float phase, bpm;
    float pPhase[IS_MAX_PARTICLES], pGain[IS_MAX_PARTICLES], pSemis[IS_MAX_PARTICLES], pPan[IS_MAX_PARTICLES];
    int   pBand[IS_MAX_PARTICLES], pAlive[IS_MAX_PARTICLES];
    float lfoPhase[12], lfoValue[12];   // the 12 LFOs (screen order, two each)
    float effective[64];                 // modulated value of each main parameter (address < 50)
    unsigned int counter;
} ISVisualSnapshot;

@interface ISDSPBridge : NSObject

- (void)setParameter:(AUParameterAddress)address value:(AUValue)value;
- (AUValue)valueForParameter:(AUParameterAddress)address;

- (void)allocateWithSampleRate:(double)sampleRate
                 inputChannels:(AVAudioChannelCount)inputChannels
                outputChannels:(AVAudioChannelCount)outputChannels
                     maxFrames:(AUAudioFrameCount)maxFrames;
- (void)releaseResources;

@property (nonatomic) BOOL bypass;
/// Host tempo source. Pass the AU's musicalContextBlock (may be nil - 120 BPM is then assumed).
- (void)setMusicalContextBlock:(nullable AUHostMusicalContextBlock)block;
/// Host transport state (may be nil). Synced LFOs lock to the host's bars only while the transport is moving.
- (void)setTransportStateBlock:(nullable AUHostTransportStateBlock)block;

/// The block the AU returns from internalRenderBlock. Real-time safe: no Objective-C or Swift is called inside it.
- (AUInternalRenderBlock)makeRenderBlock;

- (ISVisualSnapshot)visualSnapshot;

@end

NS_ASSUME_NONNULL_END
