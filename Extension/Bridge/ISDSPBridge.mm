// Objective-C++ bridge: owns the C++ kernel and builds the real-time render block.
#import "ISDSPBridge.h"
#include "InterstellarKernel.hpp"
#include <atomic>
#include <memory>
#include <vector>
#include <cstdlib>
#include <cmath>

namespace {
struct ISRenderState {
    vi::InterstellarKernel kernel;
    AudioBufferList* inABL = nullptr;          // two mono buffers, deinterleaved
    std::vector<float> inMem[2], outMem[2];
    AUAudioFrameCount maxFrames = 0;
    double sampleRate = 48000;
    UInt32 inCh = 2, outCh = 2;
    AUHostMusicalContextBlock musicalContext = nil;   // set only while the render block is not running
    AUHostTransportStateBlock transportState = nil;   // ditto
    std::atomic<bool> ready{false};

    ISRenderState() {
        inABL = (AudioBufferList*)calloc(1, sizeof(AudioBufferList) + sizeof(AudioBuffer));
        inABL->mNumberBuffers = 2;
    }
    ~ISRenderState() { free(inABL); }
};

inline void applyEvent(ISRenderState* st, const AURenderEvent* ev) {
    switch (ev->head.eventType) {
        case AURenderEventParameter:
        case AURenderEventParameterRamp:
            st->kernel.setParameter((uint32_t)ev->parameter.parameterAddress, ev->parameter.value);
            break;
        default: break;   // MIDI etc. not used by this effect
    }
}
} // namespace

@implementation ISDSPBridge {
    std::unique_ptr<ISRenderState> _state;
}

- (instancetype)init {
    if ((self = [super init])) { _state = std::make_unique<ISRenderState>(); }
    return self;
}

- (void)setParameter:(AUParameterAddress)address value:(AUValue)value {
    _state->kernel.setParameter((uint32_t)address, value);
}

- (AUValue)valueForParameter:(AUParameterAddress)address {
    return _state->kernel.getParameter((uint32_t)address);
}

- (void)allocateWithSampleRate:(double)sampleRate
                 inputChannels:(AVAudioChannelCount)inputChannels
                outputChannels:(AVAudioChannelCount)outputChannels
                     maxFrames:(AUAudioFrameCount)maxFrames {
    ISRenderState* st = _state.get();
    st->ready.store(false, std::memory_order_release);
    st->maxFrames = maxFrames;
    st->sampleRate = sampleRate;
    st->inCh = inputChannels >= 2 ? 2 : 1;
    st->outCh = outputChannels >= 2 ? 2 : 1;
    for (int i = 0; i < 2; i++) { st->inMem[i].assign(maxFrames, 0.f); st->outMem[i].assign(maxFrames, 0.f); }
    st->kernel.prepare(sampleRate, (int)maxFrames);
    st->ready.store(true, std::memory_order_release);
}

- (void)releaseResources {
    _state->ready.store(false, std::memory_order_release);
    _state->musicalContext = nil;
    _state->transportState = nil;
}

- (void)setBypass:(BOOL)bypass { _bypass = bypass; _state->kernel.setBypass(bypass); }

- (void)setMusicalContextBlock:(AUHostMusicalContextBlock)block { _state->musicalContext = block; }

- (void)setTransportStateBlock:(AUHostTransportStateBlock)block { _state->transportState = block; }

- (AUInternalRenderBlock)makeRenderBlock {
    ISRenderState* st = _state.get();   // raw pointer: the block must not retain or message self
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags* actionFlags,
                              const AudioTimeStamp* timestamp,
                              AUAudioFrameCount frameCount,
                              NSInteger outputBusNumber,
                              AudioBufferList* outputData,
                              const AURenderEvent* realtimeEventListHead,
                              AURenderPullInputBlock __unsafe_unretained pullInputBlock) {
        if (!st->ready.load(std::memory_order_acquire)) return kAudioUnitErr_Uninitialized;
        if (frameCount > st->maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
        if (pullInputBlock == nil) return kAudioUnitErr_NoConnection;

        // 1. Pull the input into our own deinterleaved buffers.
        AudioBufferList* in = st->inABL;
        in->mNumberBuffers = st->inCh;
        for (UInt32 i = 0; i < st->inCh; ++i) {
            in->mBuffers[i].mNumberChannels = 1;
            in->mBuffers[i].mDataByteSize = frameCount * (UInt32)sizeof(float);
            in->mBuffers[i].mData = st->inMem[i].data();
        }
        AudioUnitRenderActionFlags pullFlags = 0;
        const AUAudioUnitStatus err = pullInputBlock(&pullFlags, timestamp, frameCount, 0, in);
        if (err != noErr) return err;

        // 2. Output buffers (host may pass nil to ask for our own memory).
        const UInt32 outN = outputData->mNumberBuffers;
        for (UInt32 i = 0; i < outN; ++i) {
            if (outputData->mBuffers[i].mData == nullptr) outputData->mBuffers[i].mData = st->outMem[i < 2 ? i : 1].data();
            outputData->mBuffers[i].mDataByteSize = frameCount * (UInt32)sizeof(float);
        }
        const float* inL = (const float*)in->mBuffers[0].mData;
        const float* inR = st->inCh > 1 ? (const float*)in->mBuffers[1].mData : nullptr;
        float* outL = (float*)outputData->mBuffers[0].mData;
        float* outR = outN > 1 ? (float*)outputData->mBuffers[1].mData : nullptr;

        // 3. Host tempo for tempo-synced segments, and the beat position so synced LFOs follow the host's bars.
        //    While the host transport is stopped its beat position stands still, so the beat is only used while the
        //    transport is moving; otherwise synced LFOs keep running at the host tempo.
        double tempo = 0, beat = NAN;
        if (st->musicalContext) {
            double t = 0, b = 0;
            if (st->musicalContext(&t, nullptr, nullptr, &b, nullptr, nullptr)) {
                if (t > 0) tempo = t;
                bool moving = true;                       // hosts without transport information: assume playing
                if (st->transportState) {
                    AUHostTransportStateFlags flags = 0;
                    if (st->transportState(&flags, nullptr, nullptr, nullptr)) moving = (flags & AUHostTransportStateMoving) != 0;
                }
                if (moving) beat = b;
            }
        }

        // 4. Render, splitting the buffer at each parameter event for sample-accurate automation.
        const AUEventSampleTime now = (AUEventSampleTime)timestamp->mSampleTime;
        const AURenderEvent* ev = realtimeEventListHead;
        AUAudioFrameCount done = 0;
        while (done < frameCount) {
            while (ev && (ev->head.eventSampleTime - now) <= (AUEventSampleTime)done) { applyEvent(st, ev); ev = ev->head.next; }
            AUAudioFrameCount end = frameCount;
            if (ev) {
                const AUEventSampleTime t = ev->head.eventSampleTime - now;
                if (t > (AUEventSampleTime)done && t < (AUEventSampleTime)frameCount) end = (AUAudioFrameCount)t;
            }
            const double sliceBeat = std::isfinite(beat) ? beat + done * (tempo > 0 ? tempo : 120.0) / 60.0 / st->sampleRate : NAN;
            st->kernel.process(inL + done, inR ? inR + done : nullptr, outL + done, outR ? outR + done : nullptr,
                               (int)(end - done), tempo, sliceBeat);
            done = end;
        }
        while (ev) { applyEvent(st, ev); ev = ev->head.next; }
        return noErr;
    };
}

- (ISVisualSnapshot)visualSnapshot {
    ISVisualSnapshot s = {};
    vi::Telemetry& t = _state->kernel.telemetry();
    const auto r = std::memory_order_relaxed;
    s.inLevel = t.inLevel.load(r); s.outLevel = t.outLevel.load(r); s.wetLevel = t.wetLevel.load(r);
    for (int i = 0; i < 12; i++) s.chroma[i] = t.chroma[i].load(r);
    s.hasKey = t.hasKey.load(r); s.root = t.root.load(r); s.minor = t.minor.load(r);
    s.segIndex = t.segIndex.load(r); s.segments = t.segments.load(r); s.activeParticles = t.active.load(r);
    s.phase = t.phase.load(r); s.bpm = t.bpm.load(r);
    for (int i = 0; i < IS_MAX_PARTICLES; i++) {
        s.pPhase[i] = t.pPhase[i].load(r); s.pGain[i] = t.pGain[i].load(r); s.pSemis[i] = t.pSemis[i].load(r);
        s.pPan[i] = t.pPan[i].load(r); s.pBand[i] = t.pBand[i].load(r); s.pAlive[i] = t.pAlive[i].load(r);
    }
    for (int i = 0; i < 12; i++) { s.lfoPhase[i] = t.lfoPhase[i].load(r); s.lfoValue[i] = t.lfoValue[i].load(r); }
    for (int i = 0; i < 64; i++) s.effective[i] = t.effective[i].load(r);
    s.counter = t.counter.load(r);
    return s;
}

@end
