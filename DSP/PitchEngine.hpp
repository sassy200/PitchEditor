#pragma once

#include <vector>
#include <atomic>
#include <cstdint>
#include <memory>

enum class AlgorithmMode : int {
    Melodic = 0,
    Bass = 1,
    Percussive = 2
};

struct NoteBlob {
    int id = 0;
    int64_t originalStartSample = 0;
    int64_t originalEndSample = 0;
    int64_t editedStartSample = 0;
    int64_t editedEndSample = 0;
    float detectedMeanMidi = 60.0f;

    // Sculpting Parameters (Initialized untouched)
    float pitchOffsetSemitones = 0.0f;
    float pitchCenterPercent = 0.0f;
    float pitchDriftPercent = 0.0f;
    float vibratoDepthPercent = 100.0f;
    float formantShiftSemitones = 0.0f;
    float gainDb = 0.0f;
    float sibilanceGainDb = 0.0f;
    float fadeInMs = 5.0f;
    float fadeOutMs = 5.0f;
    float transitionTimeMs = 25.0f;
    bool isMuted = false;

    // Analysis data (256-sample hop)
    int hopSize = 256;
    std::vector<float> f0MidiCurve;
    std::vector<float> amplitudeEnv;
    std::vector<uint8_t> voicedMask;
    std::vector<int64_t> glottalEpochs;
    std::vector<float> waveformPeaks; // ~100 peaks/sec for 60fps UI
};

struct BlobSnapshot {
    std::vector<NoteBlob> blobs;
};

class PitchEngine {
public:
    PitchEngine();
    ~PitchEngine();

    void allocate(double sampleRate, double maxSeconds, int maxFrames);
    void deallocate();

    void setCapturing(bool capturing, int64_t originHostSample);
    bool isCapturing() const { return capturing_.load(std::memory_order_acquire); }
    bool hasCapturedAudio() const { return capturedCount_.load(std::memory_order_acquire) > 0; }
    int64_t captureOriginHostSample() const { return captureOriginHostSample_.load(std::memory_order_acquire); }
    int64_t capturedSampleCount() const { return capturedCount_.load(std::memory_order_acquire); }
    double sampleRate() const { return sampleRate_; }

    void setBypassed(bool bypassed) { bypassed_.store(bypassed, std::memory_order_release); }
    bool isBypassed() const { return bypassed_.load(std::memory_order_acquire); }
    void setAlgorithm(AlgorithmMode mode) { algorithm_.store(mode, std::memory_order_release); }
    void setCycleLoop(bool enabled, int64_t startSample, int64_t endSample);

    // Lock-free Real-Time Audio Callback
    void process(const float* const* inBuffers, int inChannels,
                 float* const* outBuffers, int outChannels,
                 int frameCount, int64_t hostSamplePos, bool isPlaying);

    // Offline Analysis & Editing
    void analyzeCapturedAudio();
    void loadMonoFloatSamples(const float* samples, int64_t count, double sr);
    void clearAll();

    std::vector<NoteBlob> getBlobsCopy() const;
    void updateBlob(const NoteBlob& updated, bool recordUndo);
    void splitBlob(int blobId, int64_t splitSample);
    void glueBlobs(int idA, int idB);
    void duplicateBlobAsHarmony(int blobId, float semitoneShift);
    void resetBlob(int blobId);
    void triggerAudition(int blobId);

    void applyCorrectPitchMacro(const std::vector<int>& targetIds, float centerPct, float driftPct, int scaleRoot, int scaleMask);
    void applyQuantizeTimeMacro(const std::vector<int>& targetIds, float quantizePct, float gridDivision, double bpm);

    int detectKeyRoot() const;
    int detectKeyScaleMask() const;

    void setGhostTrack(const std::vector<float>& midiPoints, int hopSamples);
    std::vector<float> getGhostTrack() const { return ghostMidiCurve_; }
    int getGhostHopSamples() const { return ghostHopSamples_; }

    bool canUndo() const { return !undoStack_.empty(); }
    bool canRedo() const { return !redoStack_.empty(); }
    void undo();
    void redo();

    // Serialization
    std::vector<uint8_t> serializeBlobsAndState() const;
    std::vector<int16_t> getRawPcmCopy() const;
    void restoreFromState(const std::vector<int16_t>& pcm, const std::vector<uint8_t>& metaBytes);
    std::vector<float> renderFullProcessedMono() const;

private:
    double sampleRate_ = 48000.0;
    int64_t maxSamples_ = 0;
    int maxFrames_ = 4096;

    std::atomic<bool> isRenderAllocated_{false};
    std::atomic<bool> capturing_{false};
    std::atomic<bool> bypassed_{false};
    std::atomic<AlgorithmMode> algorithm_{AlgorithmMode::Melodic};

    std::atomic<int64_t> captureOriginHostSample_{0};
    std::atomic<int64_t> capturedCount_{0};

    std::atomic<bool> loopEnabled_{false};
    std::atomic<int64_t> loopStart_{0};
    std::atomic<int64_t> loopEnd_{0};

    // Audition playback state (lock-free)
    std::atomic<int> auditionBlobId_{-1};
    std::atomic<int64_t> auditionCursor_{0};

    // iPad 9 Optimized Storage: 30s mono Int16 (~2.88 MB)
    std::vector<int16_t> pcmBuffer_;

    // Pre-allocated RT scratch buffers
    std::vector<float> scratchMonoIn_;
    std::vector<float> scratchMixOut_;
    std::vector<float> scratchGrain_;
    std::vector<float> scratchResampledGrain_;

    // Atomic double-buffered snapshot for lock-free RT reads
    std::shared_ptr<BlobSnapshot> activeSnapshot_;
    std::vector<NoteBlob> editableBlobs_;
    std::vector<std::vector<NoteBlob>> undoStack_;
    std::vector<std::vector<NoteBlob>> redoStack_;
    int nextBlobId_ = 1;

    // Ghost track (~40 KB)
    std::vector<float> ghostMidiCurve_;
    int ghostHopSamples_ = 256;

    void pushUndoSnapshot();
    void publishEditableBlobs();
    void rebuildBlobPeaks(NoteBlob& blob);
    float evaluateSculptedMidi(const NoteBlob& blob, int64_t origSample) const;
    void renderBlobChunk(const NoteBlob& blob, int64_t rangeStart, int frameCount, float* accumOut, int activeVoicesAtFrame);
};
