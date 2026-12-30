#include "graphics/metal_shim/metal_shim.h"
#include "core/logger.h"

#include <algorithm>

namespace outlast {
namespace graphics {

MetalShim& MetalShim::Instance() { static MetalShim s; return s; }

bool MetalShim::Initialize() {
    OL_LOGW("metal", "Desktop stub Metal shim initialized (budget tracking only).");
    m_initialized = true;
    return true;
}
void MetalShim::Shutdown() { m_initialized = false; }
bool MetalShim::IsInitialized() const { return m_initialized; }

size_t MetalShim::EstimateTextureBytes(const TextureDesc& desc) {
    if (desc.width == 0 || desc.height == 0 || desc.mipLevels == 0) return 0;
    uint64_t total = 0;
    uint32_t w = desc.width, h = desc.height;
    for (uint32_t i = 0; i < desc.mipLevels; ++i) {
        uint32_t mw = std::max(1u, w), mh = std::max(1u, h);
        total += static_cast<uint64_t>(mw) * mh * 4;
        w /= 2; h /= 2;
    }
    return static_cast<size_t>(total);
}

TextureDesc MetalShim::ClampTextureToBudget(const TextureDesc& desc) const {
    return desc;
}

bool MetalShim::CanAllocateTexture(uint64_t bytes) const {
    return bytes <= MemoryBudget::kTextureBudgetBytes &&
           (m_stats.textureBytesUsed + bytes <= MemoryBudget::kTextureBudgetBytes) &&
           (TotalTrackedBytes() + bytes + MemoryBudget::kSafetyMarginBytes <= MemoryBudget::kTotalAppBudgetBytes);
}
bool MetalShim::CanAllocateBuffer(uint64_t bytes) const {
    return bytes <= MemoryBudget::kMeshBufferBudgetBytes &&
           (m_stats.meshBytesUsed + bytes <= MemoryBudget::kMeshBufferBudgetBytes);
}
uint64_t MetalShim::TotalTrackedBytes() const {
    return m_stats.textureBytesUsed + m_stats.meshBytesUsed + m_stats.renderTargetBytesUsed + m_stats.miscBytesUsed;
}
void MetalShim::TrackAlloc(uint64_t) {}
void MetalShim::TrackFree(uint64_t) {}

TextureHandle MetalShim::CreateTexture(const TextureDesc& desc) {
    TextureHandle h{};
    uint64_t bytes = EstimateTextureBytes(desc);
    if (!CanAllocateTexture(bytes)) {
        OL_LOGE("metal", "Texture budget exceeded (req=%llu used=%llu)", (unsigned long long)bytes,
                (unsigned long long)m_stats.textureBytesUsed);
        m_stats.allocationFailures++;
        return h;
    }
    h.id = m_nextId++;
    h.opaque = reinterpret_cast<void*>(static_cast<uintptr_t>(h.id));
    m_stats.textureBytesUsed += bytes;
    m_stats.peakBytesUsed = std::max(m_stats.peakBytesUsed, TotalTrackedBytes());
    return h;
}
void MetalShim::DestroyTexture(TextureHandle& h) {
    OL_LOGI("metal", "DestroyTexture id=%u (stub)", h.id);
    h = TextureHandle{};
}
BufferHandle MetalShim::CreateBuffer(const BufferDesc& desc) {
    BufferHandle h{};
    if (!CanAllocateBuffer(desc.sizeBytes)) {
        OL_LOGE("metal", "Buffer budget exceeded (req=%zu used=%llu)", desc.sizeBytes,
                (unsigned long long)m_stats.meshBytesUsed);
        m_stats.allocationFailures++;
        return h;
    }
    h.id = m_nextId++;
    h.opaque = reinterpret_cast<void*>(static_cast<uintptr_t>(h.id));
    m_stats.meshBytesUsed += desc.sizeBytes;
    m_stats.peakBytesUsed = std::max(m_stats.peakBytesUsed, TotalTrackedBytes());
    return h;
}
void MetalShim::DestroyBuffer(BufferHandle& h) {
    OL_LOGI("metal", "DestroyBuffer id=%u (stub)", h.id);
    h = BufferHandle{};
}
void MetalShim::BeginFrame() {}
void MetalShim::EndFrame() {}
const MemoryStats& MetalShim::GetMemoryStats() const { return m_stats; }

} // namespace graphics
} // namespace outlast
