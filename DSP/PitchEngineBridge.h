#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DetectionAlgorithm) {
    DetectionAlgorithmMelodic = 0,
    DetectionAlgorithmBass = 1,
    DetectionAlgorithmPercussive = 2
};

@interface NoteBlobModel : NSObject
@property (nonatomic, assign) NSInteger blobId;
@property (nonatomic, assign) int64_t originalStartSample;
@property (nonatomic, assign) int64_t originalEndSample;
@property (nonatomic, assign) int64_t editedStartSample;
@property (nonatomic, assign) int64_t editedEndSample;
@property (nonatomic, assign) float detectedMeanMidi;

@property (nonatomic, assign) float pitchOffsetSemitones;
@property (nonatomic, assign) float pitchCenterPercent;
@property (nonatomic, assign) float pitchDriftPercent;
@property (nonatomic, assign) float vibratoDepthPercent;
@property (nonatomic, assign) float formantShiftSemitones;
@property (nonatomic, assign) float gainDb;
@property (nonatomic, assign) float sibilanceGainDb;
@property (nonatomic, assign) float fadeInMs;
@property (nonatomic, assign) float fadeOutMs;
@property (nonatomic, assign) float transitionTimeMs;
@property (nonatomic, assign) BOOL isMuted;

@property (nonatomic, strong) NSArray<NSNumber *> *f0Points;
@property (nonatomic, strong) NSArray<NSNumber *> *waveformPeaks;
@end

@interface PitchEngineBridge : NSObject

- (instancetype)init;
- (void)allocateWithSampleRate:(double)sampleRate maxSeconds:(double)maxSeconds maxFrames:(int)maxFrames;
- (void)deallocateResources;

- (void)setCapturing:(BOOL)capturing originHostSample:(int64_t)originSample;
- (BOOL)isCapturing;
- (BOOL)hasCapturedAudio;
- (int64_t)captureOriginHostSample;
- (int64_t)capturedSampleCount;
- (double)currentSampleRate;

- (void)setBypassed:(BOOL)bypassed;
- (BOOL)isBypassed;
- (void)setAlgorithm:(DetectionAlgorithm)algorithm;
- (void)setCycleLoopEnabled:(BOOL)enabled startSample:(int64_t)start endSample:(int64_t)end;

- (void)processStereoOrMonoInput:(const float * _Nullable * _Nullable)inBuffers
                      inChannels:(int)inChannels
                         outputs:(float * _Nonnull * _Nonnull)outBuffers
                     outChannels:(int)outChannels
                      frameCount:(int)frameCount
               hostSamplePos:(int64_t)hostSamplePos
                       isPlaying:(BOOL)isPlaying;

- (void)analyzeCapturedAudio;
- (void)loadMonoFloatSamples:(const float *)samples count:(int64_t)count sampleRate:(double)sampleRate;
- (void)clearAll;

- (NSArray<NoteBlobModel *> *)getAllBlobs;
- (void)updateBlob:(NoteBlobModel *)model recordUndo:(BOOL)recordUndo;
- (void)splitBlob:(NSInteger)blobId atSample:(int64_t)sample;
- (void)glueBlob:(NSInteger)blobIdA withBlob:(NSInteger)blobIdB;
- (void)duplicateBlobAsHarmony:(NSInteger)blobId semitoneShift:(float)semitones;
- (void)resetBlob:(NSInteger)blobId;
- (void)auditionBlob:(NSInteger)blobId;

- (void)applyCorrectPitchMacroToIds:(NSArray<NSNumber *> *)blobIds
                      centerPercent:(float)centerPercent
                       driftPercent:(float)driftPercent
                          scaleRoot:(int)scaleRoot
                          scaleMask:(int)scaleMask;

- (void)applyQuantizeTimeMacroToIds:(NSArray<NSNumber *> *)blobIds
                    quantizePercent:(float)quantizePercent
                       gridDivision:(float)gridDivision
                            hostBpm:(double)hostBpm;

- (int)detectKeyRoot;
- (int)detectKeyScaleMask;

- (void)setGhostTrackContour:(NSArray<NSNumber *> *)midiPoints hopSamples:(int)hopSamples;
- (NSArray<NSNumber *> *)getGhostTrackContour;
- (int)getGhostTrackHopSamples;

- (BOOL)canUndo;
- (BOOL)canRedo;
- (void)undo;
- (void)redo;

- (NSData *)serializeStateData;
- (void)restoreStateData:(NSData *)data;
- (NSData *)exportProcessedWavData;

@end

NS_ASSUME_NONNULL_END
