#import "PitchEngineBridge.h"
#include "PitchEngine.hpp"
#include <memory>

@implementation NoteBlobModel
@end

@implementation PitchEngineBridge {
    std::unique_ptr<PitchEngine> _engine;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _engine = std::make_unique<PitchEngine>();
    }
    return self;
}

- (void)allocateWithSampleRate:(double)sampleRate maxSeconds:(double)maxSeconds maxFrames:(int)maxFrames {
    _engine->allocate(sampleRate, maxSeconds, maxFrames);
}

- (void)deallocateResources {
    _engine->deallocate();
}

- (void)setCapturing:(BOOL)capturing originHostSample:(int64_t)originSample {
    _engine->setCapturing(capturing, originSample);
}

- (BOOL)isCapturing { return _engine->isCapturing(); }
- (BOOL)hasCapturedAudio { return _engine->hasCapturedAudio(); }
- (int64_t)captureOriginHostSample { return _engine->captureOriginHostSample(); }
- (int64_t)capturedSampleCount { return _engine->capturedSampleCount(); }
- (double)currentSampleRate { return _engine->sampleRate(); }

- (void)setBypassed:(BOOL)bypassed { _engine->setBypassed(bypassed); }
- (BOOL)isBypassed { return _engine->isBypassed(); }
- (void)setAlgorithm:(DetectionAlgorithm)algorithm { _engine->setAlgorithm(static_cast<AlgorithmMode>(algorithm)); }
- (void)setCycleLoopEnabled:(BOOL)enabled startSample:(int64_t)start endSample:(int64_t)end {
    _engine->setCycleLoop(enabled, startSample, endSample);
}

- (void)processStereoOrMonoInput:(const float * _Nullable * _Nullable)inBuffers
                      inChannels:(int)inChannels
                         outputs:(float * _Nonnull * _Nonnull)outBuffers
                     outChannels:(int)outChannels
                      frameCount:(int)frameCount
               hostSamplePos:(int64_t)hostSamplePos
                       isPlaying:(BOOL)isPlaying {
    _engine->process(inBuffers, inChannels, outBuffers, outChannels, frameCount, hostSamplePos, isPlaying);
}

- (void)analyzeCapturedAudio { _engine->analyzeCapturedAudio(); }
- (void)loadMonoFloatSamples:(const float *)samples count:(int64_t)count sampleRate:(double)sampleRate {
    _engine->loadMonoFloatSamples(samples, count, sampleRate);
}
- (void)clearAll { _engine->clearAll(); }

- (NSArray<NoteBlobModel *> *)getAllBlobs {
    auto cppBlobs = _engine->getBlobsCopy();
    NSMutableArray<NoteBlobModel *> *result = [NSMutableArray arrayWithCapacity:cppBlobs.size()];
    for (const auto& b : cppBlobs) {
        NoteBlobModel *m = [[NoteBlobModel alloc] init];
        m.blobId = b.id;
        m.originalStartSample = b.originalStartSample;
        m.originalEndSample = b.originalEndSample;
        m.editedStartSample = b.editedStartSample;
        m.editedEndSample = b.editedEndSample;
        m.detectedMeanMidi = b.detectedMeanMidi;
        m.pitchOffsetSemitones = b.pitchOffsetSemitones;
        m.pitchCenterPercent = b.pitchCenterPercent;
        m.pitchDriftPercent = b.pitchDriftPercent;
        m.vibratoDepthPercent = b.vibratoDepthPercent;
        m.formantShiftSemitones = b.formantShiftSemitones;
        m.gainDb = b.gainDb;
        m.sibilanceGainDb = b.sibilanceGainDb;
        m.fadeInMs = b.fadeInMs;
        m.fadeOutMs = b.fadeOutMs;
        m.transitionTimeMs = b.transitionTimeMs;
        m.isMuted = b.isMuted;

        NSMutableArray<NSNumber *> *f0Arr = [NSMutableArray arrayWithCapacity:b.f0MidiCurve.size()];
        for (float v : b.f0MidiCurve) [f0Arr addObject:@(v)];
        m.f0Points = f0Arr;

        NSMutableArray<NSNumber *> *peakArr = [NSMutableArray arrayWithCapacity:b.waveformPeaks.size()];
        for (float p : b.waveformPeaks) [peakArr addObject:@(p)];
        m.waveformPeaks = peakArr;

        [result addObject:m];
    }
    return result;
}

- (void)updateBlob:(NoteBlobModel *)model recordUndo:(BOOL)recordUndo {
    NoteBlob b;
    b.id = static_cast<int>(model.blobId);
    b.editedStartSample = model.editedStartSample;
    b.editedEndSample = model.editedEndSample;
    b.pitchOffsetSemitones = model.pitchOffsetSemitones;
    b.pitchCenterPercent = model.pitchCenterPercent;
    b.pitchDriftPercent = model.pitchDriftPercent;
    b.vibratoDepthPercent = model.vibratoDepthPercent;
    b.formantShiftSemitones = model.formantShiftSemitones;
    b.gainDb = model.gainDb;
    b.sibilanceGainDb = model.sibilanceGainDb;
    b.fadeInMs = model.fadeInMs;
    b.fadeOutMs = model.fadeOutMs;
    b.transitionTimeMs = model.transitionTimeMs;
    b.isMuted = model.isMuted;
    _engine->updateBlob(b, recordUndo);
}

- (void)splitBlob:(NSInteger)blobId atSample:(int64_t)sample { _engine->splitBlob(static_cast<int>(blobId), sample); }
- (void)glueBlob:(NSInteger)blobIdA withBlob:(NSInteger)blobIdB { _engine->glueBlobs(static_cast<int>(blobIdA), static_cast<int>(blobIdB)); }
- (void)duplicateBlobAsHarmony:(NSInteger)blobId semitoneShift:(float)semitones { _engine->duplicateBlobAsHarmony(static_cast<int>(blobId), semitones); }
- (void)resetBlob:(NSInteger)blobId { _engine->resetBlob(static_cast<int>(blobId)); }
- (void)auditionBlob:(NSInteger)blobId { _engine->triggerAudition(static_cast<int>(blobId)); }

- (void)applyCorrectPitchMacroToIds:(NSArray<NSNumber *> *)blobIds centerPercent:(float)centerPercent driftPercent:(float)driftPercent scaleRoot:(int)scaleRoot scaleMask:(int)scaleMask {
    std::vector<int> ids;
    for (NSNumber *n in blobIds) ids.push_back(n.intValue);
    _engine->applyCorrectPitchMacro(ids, centerPercent, driftPercent, scaleRoot, scaleMask);
}

- (void)applyQuantizeTimeMacroToIds:(NSArray<NSNumber *> *)blobIds quantizePercent:(float)quantizePercent gridDivision:(float)gridDivision hostBpm:(double)hostBpm {
    std::vector<int> ids;
    for (NSNumber *n in blobIds) ids.push_back(n.intValue);
    _engine->applyQuantizeTimeMacro(ids, quantizePercent, gridDivision, hostBpm);
}

- (int)detectKeyRoot { return _engine->detectKeyRoot(); }
- (int)detectKeyScaleMask { return _engine->detectKeyScaleMask(); }

- (void)setGhostTrackContour:(NSArray<NSNumber *> *)midiPoints hopSamples:(int)hopSamples {
    std::vector<float> pts;
    for (NSNumber *n in midiPoints) pts.push_back(n.floatValue);
    _engine->setGhostTrack(pts, hopSamples);
}

- (NSArray<NSNumber *> *)getGhostTrackContour {
    auto pts = _engine->getGhostTrack();
    NSMutableArray<NSNumber *> *arr = [NSMutableArray arrayWithCapacity:pts.size()];
    for (float v : pts) [arr addObject:@(v)];
    return arr;
}

- (int)getGhostTrackHopSamples { return _engine->getGhostHopSamples(); }
- (BOOL)canUndo { return _engine->canUndo(); }
- (BOOL)canRedo { return _engine->canRedo(); }
- (void)undo { _engine->undo(); }
- (void)redo { _engine->redo(); }

- (NSData *)serializeStateData {
    auto pcm = _engine->getRawPcmCopy();
    auto meta = _engine->serializeBlobsAndState();
    NSData *pcmData = [NSData dataWithBytes:pcm.data() length:pcm.size() * sizeof(int16_t)];
    NSError *err = nil;
    NSData *compressedPcm = [pcmData compressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZFSE error:&err];
    if (!compressedPcm) compressedPcm = pcmData;

    NSMutableData *packet = [NSMutableData data];
    uint32_t pcmLen = static_cast<uint32_t>(compressedPcm.length);
    uint32_t metaLen = static_cast<uint32_t>(meta.size());
    [packet appendBytes:&pcmLen length:sizeof(pcmLen)];
    [packet appendBytes:&metaLen length:sizeof(metaLen)];
    [packet appendData:compressedPcm];
    [packet appendBytes:meta.data() length:meta.size()];
    return packet;
}

- (void)restoreStateData:(NSData *)data {
    if (data.length < 8) return;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    uint32_t pcmLen = 0, metaLen = 0;
    memcpy(&pcmLen, bytes, 4);
    memcpy(&metaLen, bytes + 4, 4);
    if (8 + pcmLen + metaLen > data.length) return;

    NSData *compressedPcm = [NSData dataWithBytes:bytes + 8 length:pcmLen];
    NSError *err = nil;
    NSData *rawPcm = [compressedPcm decompressedDataUsingAlgorithm:NSDataCompressionAlgorithmLZFSE error:&err];
    if (!rawPcm) rawPcm = compressedPcm;

    size_t sampleCount = rawPcm.length / sizeof(int16_t);
    std::vector<int16_t> pcmVec(sampleCount);
    memcpy(pcmVec.data(), rawPcm.bytes, sampleCount * sizeof(int16_t));

    std::vector<uint8_t> metaVec(metaLen);
    memcpy(metaVec.data(), bytes + 8 + pcmLen, metaLen);

    _engine->restoreFromState(pcmVec, metaVec);
}

- (NSData *)exportProcessedWavData {
    auto mono = _engine->renderFullProcessedMono();
    uint32_t sampleRate = static_cast<uint32_t>(_engine->sampleRate());
    uint32_t numSamples = static_cast<uint32_t>(mono.size());
    uint32_t dataBytes = numSamples * 2;
    uint32_t fileSize = 36 + dataBytes;

    NSMutableData *wav = [NSMutableData dataWithCapacity:44 + dataBytes];
    [wav appendBytes:"RIFF" length:4];
    [wav appendBytes:&fileSize length:4];
    [wav appendBytes:"WAVEfmt " length:8];
    uint32_t fmtSize = 16; uint16_t audioFmt = 1, channels = 1, blockAlign = 2, bits = 16;
    uint32_t byteRate = sampleRate * 2;
    [wav appendBytes:&fmtSize length:4];
    [wav appendBytes:&audioFmt length:2];
    [wav appendBytes:&channels length:2];
    [wav appendBytes:&sampleRate length:4];
    [wav appendBytes:&byteRate length:4];
    [wav appendBytes:&blockAlign length:2];
    [wav appendBytes:&bits length:2];
    [wav appendBytes:"data" length:4];
    [wav appendBytes:&dataBytes length:4];

    std::vector<int16_t> pcm16(numSamples);
    for (uint32_t i = 0; i < numSamples; ++i) {
        float c = std::clamp(mono[i], -1.0f, 1.0f);
        pcm16[i] = static_cast<int16_t>(c * 32767.0f);
    }
    [wav appendBytes:pcm16.data() length:dataBytes];
    return wav;
}

@end
