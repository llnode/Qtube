#pragma once

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>

namespace qmediakit {

struct HwAudioTimestamp {
    bool valid = false;
    int64_t framePosition = 0;
    int64_t timestampNs = 0;
};

/**
 * Presentation-accurate, real-time-safe A/V Master Clock for custom HarmonyOS OHAudio engines.
 *
 * Uses a lock-free C++17 data-race-free seqlock (atomic sequence counter + relaxed atomic fields)
 * so OHAudio real-time callbacks (`OnCallbackWritten`), video render threads (`ComputeMasterClockUs`),
 * and UI/control threads (`Reset`, `SetSpeed`, `SetAudioDelayUs`) synchronize with zero UB and zero locks.
 */
class AudioPresentationClock {
public:
    void Reset(int64_t startPtsUs = 0, int64_t nowNs = 0) {
        const uint64_t seq = BeginWrite();
        clockValid_.store(false, std::memory_order_relaxed);
        clockPtsUs_.store(startPtsUs, std::memory_order_relaxed);
        clockUpdatedAtNs_.store(nowNs, std::memory_order_relaxed);
        callbackFramesWritten_.store(0, std::memory_order_relaxed);
        anchorValid_.store(false, std::memory_order_relaxed);
        anchorFrame_.store(0, std::memory_order_relaxed);
        anchorPtsUs_.store(startPtsUs, std::memory_order_relaxed);
        EndWrite(seq);
    }

    void SetLatencyProfileUs(int64_t hwExtraLatencyUs, int64_t fallbackTotalLatencyUs) {
        hwExtraLatencyUs_.store(std::max<int64_t>(0, hwExtraLatencyUs), std::memory_order_relaxed);
        fallbackTotalLatencyUs_.store(std::max<int64_t>(0, fallbackTotalLatencyUs), std::memory_order_relaxed);
    }

    void SetSpeed(float speed) {
        if (!std::isfinite(speed)) {
            speed = 1.0f;
        }
        const float clamped = std::max(0.25f, std::min(4.0f, speed));
        speed_.store(clamped, std::memory_order_relaxed);
    }

    float GetSpeed() const {
        return speed_.load(std::memory_order_relaxed);
    }

    void SetAudioDelayUs(int64_t delayUs) {
        audioDelayUs_.store(delayUs, std::memory_order_relaxed);
    }

    /**
     * Records a PCM write callback slice submitted to OH_AudioRenderer.
     * Call inside the renderer write callback after copying `writtenFrames` starting at `startPtsUs`.
     */
    void OnCallbackWritten(int64_t startPtsUs,
                           int64_t writtenFrames,
                           int64_t totalCallbackFrames,
                           int sampleRate,
                           int64_t nowNs) {
        if (sampleRate <= 0 || totalCallbackFrames <= 0) return;
        const uint64_t seq = BeginWrite();
        const int64_t prevFrames = callbackFramesWritten_.load(std::memory_order_relaxed);
        if (writtenFrames > 0) {
            clockPtsUs_.store(startPtsUs, std::memory_order_relaxed);
            clockUpdatedAtNs_.store(nowNs, std::memory_order_relaxed);
            clockValid_.store(true, std::memory_order_relaxed);

            const int64_t writtenUs = (writtenFrames * 1000000LL) / sampleRate;
            anchorFrame_.store(prevFrames + writtenFrames, std::memory_order_relaxed);
            anchorPtsUs_.store(startPtsUs + writtenUs, std::memory_order_relaxed);
            anchorValid_.store(true, std::memory_order_relaxed);
        }
        callbackFramesWritten_.store(prevFrames + totalCallbackFrames, std::memory_order_relaxed);
        EndWrite(seq);
    }

    bool ComputeMasterClockUs(const HwAudioTimestamp& hw,
                              int sampleRate,
                              int64_t nowNs,
                              bool isPlaying,
                              int64_t& outUs) const {
        const ClockSnapshot snap = ReadSnapshot();
        if (!snap.clockValid) return false;

        const double speed = static_cast<double>(speed_.load(std::memory_order_relaxed));
        const int64_t hwExtraLatencyUs = hwExtraLatencyUs_.load(std::memory_order_relaxed);
        const int64_t fallbackTotalLatencyUs = fallbackTotalLatencyUs_.load(std::memory_order_relaxed);
        const int64_t audioDelayUs = audioDelayUs_.load(std::memory_order_relaxed);

        if (isPlaying && hw.valid && snap.anchorValid && sampleRate > 0 && hw.framePosition > 0 && hw.timestampNs > 0) {
            const int64_t framesBehind = snap.anchorFrame - hw.framePosition;
            // Guard against transient negative/huge deltas during Bluetooth/speaker route switches.
            if (framesBehind >= -(sampleRate / 4) && framesBehind <= sampleRate * 2) {
                int64_t elapsedUs = (nowNs - hw.timestampNs) / 1000LL;
                elapsedUs = std::max<int64_t>(-50000, std::min<int64_t>(150000, elapsedUs));
                const int64_t osBufferedUs = (framesBehind * 1000000LL) / sampleRate;
                const int64_t scaledHwExtraUs = static_cast<int64_t>(hwExtraLatencyUs * speed);
                const int64_t pts = snap.anchorPtsUs - osBufferedUs +
                                    static_cast<int64_t>(elapsedUs * speed) - scaledHwExtraUs;
                outUs = pts - audioDelayUs;
                return true;
            }
        }

        int64_t pts = snap.clockPtsUs;
        if (isPlaying) {
            int64_t elapsedUs = (nowNs - snap.clockUpdatedAtNs) / 1000LL;
            elapsedUs = std::max<int64_t>(0, std::min<int64_t>(120000, elapsedUs));
            const int64_t scaledFallbackLatencyUs = static_cast<int64_t>(fallbackTotalLatencyUs * speed);
            pts += static_cast<int64_t>(elapsedUs * speed);
            pts -= scaledFallbackLatencyUs;
        }
        outUs = pts - audioDelayUs;
        return true;
    }

    int64_t CallbackFramesWritten() const {
        return ReadSnapshot().callbackFramesWritten;
    }

    bool IsClockValid() const {
        return ReadSnapshot().clockValid;
    }

private:
    struct ClockSnapshot {
        bool clockValid = false;
        int64_t clockPtsUs = 0;
        int64_t clockUpdatedAtNs = 0;
        int64_t callbackFramesWritten = 0;
        bool anchorValid = false;
        int64_t anchorFrame = 0;
        int64_t anchorPtsUs = 0;
    };

    uint64_t BeginWrite() {
        uint64_t s = seq_.load(std::memory_order_relaxed);
        while (true) {
            if ((s & 1ULL) != 0ULL) {
                s = seq_.load(std::memory_order_relaxed);
                continue;
            }
            if (seq_.compare_exchange_weak(
                    s, s + 1ULL, std::memory_order_acquire, std::memory_order_relaxed)) {
                std::atomic_thread_fence(std::memory_order_release);
                return s;
            }
        }
    }

    void EndWrite(uint64_t baseEvenSeq) {
        seq_.store(baseEvenSeq + 2ULL, std::memory_order_release);
    }

    ClockSnapshot ReadSnapshot() const {
        ClockSnapshot snap;
        while (true) {
            const uint64_t s1 = seq_.load(std::memory_order_acquire);
            if ((s1 & 1ULL) != 0ULL) {
                continue;
            }
            snap.clockValid = clockValid_.load(std::memory_order_relaxed);
            snap.clockPtsUs = clockPtsUs_.load(std::memory_order_relaxed);
            snap.clockUpdatedAtNs = clockUpdatedAtNs_.load(std::memory_order_relaxed);
            snap.callbackFramesWritten = callbackFramesWritten_.load(std::memory_order_relaxed);
            snap.anchorValid = anchorValid_.load(std::memory_order_relaxed);
            snap.anchorFrame = anchorFrame_.load(std::memory_order_relaxed);
            snap.anchorPtsUs = anchorPtsUs_.load(std::memory_order_relaxed);
            std::atomic_thread_fence(std::memory_order_acquire);
            const uint64_t s2 = seq_.load(std::memory_order_relaxed);
            if (s1 == s2) {
                return snap;
            }
        }
    }

    std::atomic<uint64_t> seq_{0};

    std::atomic<int64_t> hwExtraLatencyUs_{25000};
    std::atomic<int64_t> fallbackTotalLatencyUs_{120000};
    std::atomic<float> speed_{1.0f};
    std::atomic<int64_t> audioDelayUs_{0};

    std::atomic<bool> clockValid_{false};
    std::atomic<int64_t> clockPtsUs_{0};
    std::atomic<int64_t> clockUpdatedAtNs_{0};

    std::atomic<int64_t> callbackFramesWritten_{0};
    std::atomic<bool> anchorValid_{false};
    std::atomic<int64_t> anchorFrame_{0};
    std::atomic<int64_t> anchorPtsUs_{0};
};

}  // namespace qmediakit
