#include "graphics/metal_shim/performance.h"

#include <algorithm>
#include <cmath>

namespace outlast {
namespace graphics {

namespace {
constexpr uint64_t kNsPerSecond = 1000000000ULL;
constexpr float kMinScale = 0.65f;
constexpr float kMaxScaleDefault = 1.0f;
constexpr float kMaxScaleHigh = 1.5f; // 1920x1080 when explicitly allowed
} // namespace

FramePacer::FramePacer(const PerformanceTarget& target) {
    SetTarget(target);
}

void FramePacer::SetTarget(const PerformanceTarget& target) {
    m_target = target;
    if (m_target.fps < 15) m_target.fps = 15;
    if (m_target.fps > 120) m_target.fps = 120;
    if (m_target.width == 0 || m_target.height == 0) {
        m_target.width = 1280;
        m_target.height = 720;
    }
    Reset();
}

void FramePacer::Reset() {
    m_metrics = FrameMetrics{};
    m_metrics.resolutionScale = 1.0f;
    m_metrics.renderWidth = m_target.width;
    m_metrics.renderHeight = m_target.height;
    m_lastRenderNs = 0;
    m_samples.fill(0.0f);
    m_sampleCount = 0;
    m_sampleIndex = 0;
    m_fastStreak = 0;
    m_slowStreak = 0;
    m_framesSinceAdapt = 0;
}

uint64_t FramePacer::MinFrameIntervalNs() const {
    // Allow ~4% scheduling jitter so CADisplayLink at 30 Hz never drops frames
    // due to sub-millisecond timer rounding.
    return (kNsPerSecond / m_target.fps) * 96ULL / 100ULL;
}

bool FramePacer::ShouldRender(uint64_t nowNs) {
    if (m_lastRenderNs == 0) return true;
    if (nowNs < m_lastRenderNs) {
        m_lastRenderNs = nowNs;
        return true;
    }
    if (nowNs - m_lastRenderNs < MinFrameIntervalNs()) {
        m_metrics.skippedFrames++;
        return false;
    }
    return true;
}

void FramePacer::RecordRender(uint64_t nowNs) {
    float frameMs = 1000.0f / static_cast<float>(m_target.fps);
    if (m_lastRenderNs != 0 && nowNs > m_lastRenderNs) {
        frameMs = static_cast<float>(static_cast<double>(nowNs - m_lastRenderNs) / 1e6);
    }
    m_lastRenderNs = nowNs;

    m_samples[m_sampleIndex] = frameMs;
    m_sampleIndex = (m_sampleIndex + 1) % m_samples.size();
    if (m_sampleCount < m_samples.size()) m_sampleCount++;
    m_metrics.renderedFrames++;
    m_framesSinceAdapt++;

    RecomputeStats();
    if (m_framesSinceAdapt >= 30) {
        AdaptResolution();
        m_framesSinceAdapt = 0;
    }
}

void FramePacer::RecomputeStats() {
    if (m_sampleCount == 0) return;

    double sum = 0.0;
    for (size_t i = 0; i < m_sampleCount; ++i) sum += m_samples[i];
    m_metrics.avgFrameMs = sum / static_cast<double>(m_sampleCount);
    m_metrics.fps = m_metrics.avgFrameMs > 0.01 ? (1000.0 / m_metrics.avgFrameMs) : 0.0;

    // p95 via partial copy + nth_element (small fixed array).
    std::array<float, 120> tmp{};
    for (size_t i = 0; i < m_sampleCount; ++i) tmp[i] = m_samples[i];
    size_t idx = std::min(m_sampleCount - 1, static_cast<size_t>(m_sampleCount * 95 / 100));
    std::nth_element(tmp.begin(), tmp.begin() + static_cast<std::ptrdiff_t>(idx), tmp.begin() + static_cast<std::ptrdiff_t>(m_sampleCount));
    m_metrics.p95FrameMs = static_cast<double>(tmp[idx]);
}

void FramePacer::AdaptResolution() {
    const double budgetMs = 1000.0 / static_cast<double>(m_target.fps);
    const float maxScale = m_target.allowHigherWhenFast ? kMaxScaleHigh : kMaxScaleDefault;

    if (m_metrics.p95FrameMs > budgetMs * 1.05) {
        m_slowStreak++;
        m_fastStreak = 0;
        if (m_slowStreak >= 1 && m_metrics.resolutionScale > kMinScale) {
            m_metrics.resolutionScale = std::max(kMinScale, m_metrics.resolutionScale - 0.08f);
            m_slowStreak = 0;
        }
    } else if (m_metrics.p95FrameMs < budgetMs * 0.72 && m_metrics.resolutionScale < maxScale) {
        m_fastStreak++;
        m_slowStreak = 0;
        if (m_fastStreak >= 3) {
            m_metrics.resolutionScale = std::min(maxScale, m_metrics.resolutionScale + 0.05f);
            m_fastStreak = 0;
        }
    } else {
        m_slowStreak = 0;
        m_fastStreak = 0;
    }

    // Snap to even dimensions (Metal / video-friendly).
    uint32_t w = static_cast<uint32_t>(std::lround(static_cast<double>(m_target.width) * m_metrics.resolutionScale));
    uint32_t h = static_cast<uint32_t>(std::lround(static_cast<double>(m_target.height) * m_metrics.resolutionScale));
    m_metrics.renderWidth = std::max(2u, w & ~1u);
    m_metrics.renderHeight = std::max(2u, h & ~1u);
}

void FramePacer::OnMemoryWarning() {
    m_metrics.resolutionScale = std::max(kMinScale, m_metrics.resolutionScale - 0.15f);
    uint32_t w = static_cast<uint32_t>(std::lround(static_cast<double>(m_target.width) * m_metrics.resolutionScale));
    uint32_t h = static_cast<uint32_t>(std::lround(static_cast<double>(m_target.height) * m_metrics.resolutionScale));
    m_metrics.renderWidth = std::max(2u, w & ~1u);
    m_metrics.renderHeight = std::max(2u, h & ~1u);
    m_samples.fill(0.0f);
    m_sampleCount = 0;
    m_sampleIndex = 0;
    m_framesSinceAdapt = 0;
}

} // namespace graphics
} // namespace outlast
