#pragma once

#include <array>
#include <cstddef>
#include <cstdint>

namespace outlast {
namespace graphics {

// Target profile for iPad 9 (A13) and similar devices:
// 1280x720 @ 30 fps stable, with an optional higher-resolution mode when headroom exists.
struct PerformanceTarget {
    uint32_t width = 1280;
    uint32_t height = 720;
    uint32_t fps = 30;
    bool allowHigherWhenFast = false;
};

struct FrameMetrics {
    double avgFrameMs = 0.0;
    double p95FrameMs = 0.0;
    double fps = 0.0;
    uint64_t renderedFrames = 0;
    uint32_t skippedFrames = 0;
    float resolutionScale = 1.0f;
    uint32_t renderWidth = 1280;
    uint32_t renderHeight = 720;
};

// Frame pacing + dynamic resolution controller.
// Keeps frame time under the 30 fps budget (33.33 ms) by scaling internal
// render resolution down when p95 frame time exceeds budget, and recovering
// when the GPU has consistent headroom.
class FramePacer {
public:
    explicit FramePacer(const PerformanceTarget& target = PerformanceTarget{});

    void SetTarget(const PerformanceTarget& target);
    const PerformanceTarget& Target() const { return m_target; }
    const FrameMetrics& Metrics() const { return m_metrics; }

    // Returns true when a new frame should be rendered at 'nowNs'.
    bool ShouldRender(uint64_t nowNs);
    // Call after submitting a frame; 'nowNs' is used to derive frame duration.
    void RecordRender(uint64_t nowNs);
    // Called on UIApplication memory warning: immediately reduce resolution scale.
    void OnMemoryWarning();
    void Reset();

private:
    void RecomputeStats();
    void AdaptResolution();
    uint64_t MinFrameIntervalNs() const;

    PerformanceTarget m_target{};
    FrameMetrics m_metrics{};
    uint64_t m_lastRenderNs = 0;
    std::array<float, 120> m_samples{};
    size_t m_sampleCount = 0;
    size_t m_sampleIndex = 0;
    uint32_t m_fastStreak = 0;
    uint32_t m_slowStreak = 0;
    uint32_t m_framesSinceAdapt = 0;
};

} // namespace graphics
} // namespace outlast
