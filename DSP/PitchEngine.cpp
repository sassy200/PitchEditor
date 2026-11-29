#include "PitchEngine.hpp"
#include <Accelerate/Accelerate.h>
#include <cmath>
#include <algorithm>
#include <cstring>

static inline float hzToMidi(float hz) {
    if (hz <= 1.0f) return 0.0f;
    return 69.0f + 12.0f * std::log2(hz / 440.0f);
}

static inline float midiToHz(float midi) {
    return 440.0f * std::pow(2.0f, (midi - 69.0f) / 12.0f);
}

static inline float dbToLinear(float db) {
    return std::pow(10.0f, db / 20.0f);
}

PitchEngine::PitchEngine() {
    activeSnapshot_ = std::make_shared<BlobSnapshot>();
}

PitchEngine::~PitchEngine() {
    deallocate();
}

void PitchEngine::allocate(double sampleRate, double maxSeconds, int maxFrames) {
    isRenderAllocated_.store(false, std::memory_order_release);
    sampleRate_ = sampleRate > 8000.0 ? sampleRate : 48000.0;
    maxFrames_ = std::max(maxFrames, 4096);
    maxSamples_ = static_cast<int64_t>(sampleRate_ * maxSeconds);

    pcmBuffer_.assign(maxSamples_, 0);
    scratchMonoIn_.assign(maxFrames_, 0.0f);
    scratchMixOut_.assign(maxFrames_, 0.0f);
    scratchGrain_.assign(4096, 0.0f);
    scratchResampledGrain_.assign(8192, 0.0f);

    isRenderAllocated_.store(true, std::memory_order_release);
}

void PitchEngine::deallocate() {
    isRenderAllocated_.store(false, std::memory_order_release);
}

void PitchEngine::setCapturing(bool capturing, int64_t originHostSample) {
    if (capturing) {
        capturedCount_.store(0, std::memory_order_release);
        captureOriginHostSample_.store(originHostSample, std::memory_order_release);
        auditionBlobId_.store(-1, std::memory_order_release);
    }
    capturing_.store(capturing, std::memory_order_release);
}

void PitchEngine::setCycleLoop(bool enabled, int64_t startSample, int64_t endSample) {
    loopStart_.store(startSample, std::memory_order_release);
    loopEnd_.store(endSample, std::memory_order_release);
    loopEnabled_.store(enabled, std::memory_order_release);
}

void PitchEngine::clearAll() {
    capturing_.store(false, std::memory_order_release);
    capturedCount_.store(0, std::memory_order_release);
    auditionBlobId_.store(-1, std::memory_order_release);
    editableBlobs_.clear();
    undoStack_.clear();
    redoStack_.clear();
    publishEditableBlobs();
}

void PitchEngine::pushUndoSnapshot() {
    if (undoStack_.size() >= 20) {
        undoStack_.erase(undoStack_.begin());
    }
    undoStack_.push_back(editableBlobs_);
    redoStack_.clear();
}

void PitchEngine::undo() {
    if (undoStack_.empty()) return;
    redoStack_.push_back(editableBlobs_);
    editableBlobs_ = undoStack_.back();
    undoStack_.pop_back();
    publishEditableBlobs();
}

void PitchEngine::redo() {
    if (redoStack_.empty()) return;
    undoStack_.push_back(editableBlobs_);
    editableBlobs_ = redoStack_.back();
    redoStack_.pop_back();
    publishEditableBlobs();
}

void PitchEngine::publishEditableBlobs() {
    auto snap = std::make_shared<BlobSnapshot>();
    snap->blobs = editableBlobs_;
    std::atomic_store_explicit(&activeSnapshot_, snap, std::memory_order_release);
}

std::vector<NoteBlob> PitchEngine::getBlobsCopy() const {
    return editableBlobs_;
}

float PitchEngine::evaluateSculptedMidi(const NoteBlob& blob, int64_t origSample) const {
    if (blob.f0MidiCurve.empty()) return blob.detectedMeanMidi + blob.pitchOffsetSemitones;

    int64_t rel = std::max<int64_t>(0, origSample - blob.originalStartSample);
    size_t idx = std::min<size_t>(blob.f0MidiCurve.size() - 1, static_cast<size_t>(rel / blob.hopSize));
    float rawMidi = blob.f0MidiCurve[idx];
    if (rawMidi <= 1.0f) rawMidi = blob.detectedMeanMidi;

    float progress = static_cast<float>(idx) / std::max<size_t>(1, blob.f0MidiCurve.size() - 1);
    float startMidi = blob.f0MidiCurve.front() > 1.0f ? blob.f0MidiCurve.front() : blob.detectedMeanMidi;
    float endMidi = blob.f0MidiCurve.back() > 1.0f ? blob.f0MidiCurve.back() : blob.detectedMeanMidi;
    float driftLine = startMidi + (endMidi - startMidi) * progress;

    float driftDeviation = driftLine - blob.detectedMeanMidi;
    float driftCorrected = rawMidi - driftDeviation * (blob.pitchDriftPercent / 100.0f);

    float vibratoDelta = driftCorrected - blob.detectedMeanMidi;
    float vibratoScaled = blob.detectedMeanMidi + vibratoDelta * (blob.vibratoDepthPercent / 100.0f);

    float nearestSemi = std::round(blob.detectedMeanMidi);
    float centerShift = (nearestSemi - blob.detectedMeanMidi) * (blob.pitchCenterPercent / 100.0f);

    return vibratoScaled + centerShift + blob.pitchOffsetSemitones;
}

void PitchEngine::renderBlobChunk(const NoteBlob& blob, int64_t rangeStart, int frameCount, float* accumOut, int activeVoicesAtFrame) {
    if (blob.isMuted) return;
    int64_t editedLen = blob.editedEndSample - blob.editedStartSample;
    int64_t origLen = blob.originalEndSample - blob.originalStartSample;
    if (editedLen <= 16 || origLen <= 16) return;

    int64_t rangeEnd = rangeStart + frameCount;
    if (rangeEnd <= blob.editedStartSample || rangeStart >= blob.editedEndSample) return;

    float timeStretchRatio = static_cast<float>(origLen) / static_cast<float>(editedLen);
    float voiceNorm = activeVoicesAtFrame > 1 ? (1.0f / std::sqrt(static_cast<float>(activeVoicesAtFrame))) : 1.0f;
    float linearGain = dbToLinear(blob.gainDb) * voiceNorm;
    float sibGain = dbToLinear(blob.sibilanceGainDb) * voiceNorm;

    int64_t fadeInSamples = static_cast<int64_t>((blob.fadeInMs / 1000.0f) * sampleRate_);
    int64_t fadeOutSamples = static_cast<int64_t>((blob.fadeOutMs / 1000.0f) * sampleRate_);

    int64_t localStart = std::max<int64_t>(0, rangeStart - blob.editedStartSample);
    int64_t localEnd = std::min<int64_t>(editedLen, rangeEnd - blob.editedStartSample);

    for (int64_t pos = localStart; pos < localEnd; ) {
        int64_t origPos = blob.originalStartSample + static_cast<int64_t>(pos * timeStretchRatio);
        origPos = std::clamp<int64_t>(origPos, 0, capturedCount_.load(std::memory_order_acquire) - 1);

        size_t frameIdx = std::min<size_t>(blob.voicedMask.size() - 1,
                                            static_cast<size_t>(std::max<int64_t>(0, origPos - blob.originalStartSample) / blob.hopSize));
        bool isVoiced = !blob.voicedMask.empty() && blob.voicedMask[frameIdx] > 0;

        if (!isVoiced) {
            int outIdx = static_cast<int>((blob.editedStartSample + pos) - rangeStart);
            if (outIdx >= 0 && outIdx < frameCount) {
                float s = static_cast<float>(pcmBuffer_[origPos]) / 32768.0f;
                float edgeEnv = 1.0f;
                if (pos < fadeInSamples && fadeInSamples > 0) edgeEnv *= static_cast<float>(pos) / fadeInSamples;
                if (editedLen - pos < fadeOutSamples && fadeOutSamples > 0) edgeEnv *= static_cast<float>(editedLen - pos) / fadeOutSamples;
                accumOut[outIdx] += s * sibGain * edgeEnv;
            }
            pos += 1;
            continue;
        }

        float targetMidi = evaluateSculptedMidi(blob, origPos);
        float targetHz = std::clamp(midiToHz(targetMidi), 45.0f, 1400.0f);
        float origHz = std::clamp(midiToHz(blob.detectedMeanMidi), 45.0f, 1400.0f);

        int synthPeriod = std::max(16, static_cast<int>(sampleRate_ / targetHz));
        int analysisPeriod = std::max(16, static_cast<int>(sampleRate_ / origHz));
        int halfWin = std::min(analysisPeriod, 1024);
        int winLen = halfWin * 2;

        int64_t epochCenter = origPos;
        if (!blob.glottalEpochs.empty()) {
            auto it = std::lower_bound(blob.glottalEpochs.begin(), blob.glottalEpochs.end(), origPos);
            if (it != blob.glottalEpochs.end()) epochCenter = *it;
            else epochCenter = blob.glottalEpochs.back();
        }

        int64_t readStart = std::clamp<int64_t>(epochCenter - halfWin, 0, std::max<int64_t>(0, capturedCount_.load() - winLen));
        vDSP_vflt16(pcmBuffer_.data() + readStart, 1, scratchGrain_.data(), 1, winLen);
        float scale = 1.0f / 32768.0f;
        vDSP_vsmul(scratchGrain_.data(), 1, &scale, scratchGrain_.data(), 1, winLen);

        for (int i = 0; i < winLen; ++i) {
            float w = 0.5f * (1.0f - std::cos(2.0f * static_cast<float>(M_PI) * i / (winLen - 1)));
            scratchGrain_[i] *= w;
        }

        float formantFactor = std::pow(2.0f, blob.formantShiftSemitones / 12.0f);
        int resampledLen = std::clamp(static_cast<int>(winLen / formantFactor), 16, 4096);
        float step = static_cast<float>(winLen - 1) / static_cast<float>(resampledLen - 1);
        for (int i = 0; i < resampledLen; ++i) {
            scratchResampledGrain_[i] = i * step;
        }
        vDSP_vlint(scratchGrain_.data(), scratchResampledGrain_.data(), 1, scratchResampledGrain_.data(), 1, resampledLen, winLen);

        int resampledHalf = resampledLen / 2;
        for (int i = 0; i < resampledLen; ++i) {
            int64_t targetLocal = pos + (i - resampledHalf);
            if (targetLocal < 0 || targetLocal >= editedLen) continue;
            int outIdx = static_cast<int>((blob.editedStartSample + targetLocal) - rangeStart);
            if (outIdx >= 0 && outIdx < frameCount) {
                float edgeEnv = 1.0f;
                if (targetLocal < fadeInSamples && fadeInSamples > 0) edgeEnv *= static_cast<float>(targetLocal) / fadeInSamples;
                if (editedLen - targetLocal < fadeOutSamples && fadeOutSamples > 0) edgeEnv *= static_cast<float>(editedLen - targetLocal) / fadeOutSamples;
                accumOut[outIdx] += scratchResampledGrain_[i] * linearGain * edgeEnv;
            }
        }

        pos += std::max(8, synthPeriod / 2);
    }
}

void PitchEngine::process(const float* const* inBuffers, int inChannels,
                          float* const* outBuffers, int outChannels,
                          int frameCount, int64_t hostSamplePos, bool isPlaying) {
    if (!isRenderAllocated_.load(std::memory_order_acquire) || frameCount <= 0 || outChannels <= 0)     int safeFrames = std::min(frameCount, maxFrames_);

    std::memset(scratchMonoIn_.data(), 0, safeFrames * sizeof(float));
    if (inBuffers != nullptr && inChannels > 0) {
        for (int ch = 0; ch < inChannels; ++ch) {
            if (inBuffers[ch] != nullptr) {
                vDSP_vadd(scratchMonoIn_.data(), 1, inBuffers[ch], 1, scratchMonoIn_.data(), 1, safeFrames);
            }
        }
        if (inChannels > 1) {
            float inv = 1.0f / static_cast<float>(inChannels);
            vDSP_vsmul(scratchMonoIn_.data(), 1, &inv, scratchMonoIn_.data(), 1, safeFrames);
        }
    }

    auto writeAllOutputs = [&](const float* monoSrc) {
        for (int ch = 0; ch < outChannels; ++ch) {
            if (outBuffers[ch] != nullptr) {
                std::memcpy(outBuffers[ch], monoSrc, safeFrames * sizeof(float));
            }
        }
    };

    if (bypassed_.load(std::memory_order_acquire)) {
        writeAllOutputs(scratchMonoIn_.data());
        return;
    }

    if (capturing_.load(std::memory_order_acquire)) {
        int64_t currentCount = capturedCount_.load(std::memory_order_acquire);
        int64_t spaceLeft = maxSamples_ - currentCount;
        int64_t toWrite = std::min<int64_t>(safeFrames, spaceLeft);
        if (toWrite > 0) {
            for (int64_t i = 0; i < toWrite; ++i) {
                float clamped = std::clamp(scratchMonoIn_[i], -1.0f, 1.0f);
                pcmBuffer_[currentCount + i] = static_cast<int16_t>(clamped * 32767.0f);
            }
            capturedCount_.store(currentCount + toWrite, std::memory_order_release);
        }
        writeAllOutputs(scratchMonoIn_.data());
        return;
    }

    auto snap = std::atomic_load_explicit(&activeSnapshot_, std::memory_order_acquire);

    int audId = auditionBlobId_.load(std::memory_order_acquire);
    if (audId >= 0 && snap) {
        for (const auto& b : snap->blobs) {
            if (b.id == audId) {
                int64_t cursor = auditionCursor_.load(std::memory_order_acquire);
                int64_t absPos = b.editedStartSample + cursor;
                std::memset(scratchMixOut_.data(), 0, safeFrames * sizeof(float));
                renderBlobChunk(b, absPos, safeFrames, scratchMixOut_.data(), 1);
                cursor += safeFrames;
                if (b.editedStartSample + cursor >= b.editedEndSample) {
                    auditionBlobId_.store(-1, std::memory_order_release);
                } else {
                    auditionCursor_.store(cursor, std::memory_order_release);
                }
                writeAllOutputs(scratchMixOut_.data());
                return;
            }
        }
        auditionBlobId_.store(-1, std::memory_order_release);
    }
