#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

namespace outlast {
namespace graphics {

// Strict memory budget for iPad 9 (3GB total, ~1.81GB practical for the app).
// We reserve headroom for OS + UE3 runtime overhead.
struct MemoryBudget {
    static constexpr uint64_t kTotalAppBudgetBytes      = 1810ULL * 1024ULL * 1024ULL; // ~1.81 GB hard ceiling
    static constexpr uint64_t kTextureBudgetBytes        = 768ULL  * 1024ULL * 1024ULL; // textures / mipmaps
    static constexpr uint64_t kMeshBufferBudgetBytes     = 256ULL  * 1024ULL * 1024ULL; // vertex/index buffers
    static constexpr uint64_t kRenderTargetBudgetBytes   = 256ULL  * 1024ULL * 1024ULL; // RTs / depth / post
    static constexpr uint64_t kStreamingReserveBytes     = 256ULL  * 1024ULL * 1024ULL; // IO/streaming scratch
    static constexpr uint64_t kMiscBudgetBytes           = 128ULL  * 1024ULL * 1024ULL; // uniforms, small allocs
    static constexpr uint64_t kSafetyMarginBytes         = 146ULL  * 1024ULL * 1024ULL; // headroom to avoid jetsam
};

struct MemoryStats {
    uint64_t textureBytesUsed = 0;
    uint64_t meshBytesUsed = 0;
    uint64_t renderTargetBytesUsed = 0;
    uint64_t miscBytesUsed = 0;
    uint64_t peakBytesUsed = 0;
    uint32_t allocationFailures = 0;
};

enum class TextureFormat {
    RGBA8,
    BGRA8,
    BC1,
    BC3,
    BC5,
    R8,
    RG8,
};

struct TextureDesc {
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t mipLevels = 1;
    TextureFormat format = TextureFormat::RGBA8;
    bool renderTarget = false;
    const char* debugName = nullptr;
};

struct BufferDesc {
    size_t sizeBytes = 0;
    bool vertex = false;
    bool index = false;
    bool uniform = false;
    const char* debugName = nullptr;
};

// Opaque handles (backed by ObjC++ Metal objects on iOS).
struct TextureHandle { void* opaque = nullptr; uint32_t id = 0; };
struct BufferHandle  { void* opaque = nullptr; uint32_t id = 0; };

class MetalShim {
public:
    static MetalShim& Instance();

    // Initializes Metal device/command queue. Safe to call on non-Apple (returns false).
    bool Initialize();
    void Shutdown();
    bool IsInitialized() const;

    // Budgeted allocations. These enforce caps and return empty handles on failure.
    TextureHandle CreateTexture(const TextureDesc& desc);
    void DestroyTexture(TextureHandle& handle);

    BufferHandle CreateBuffer(const BufferDesc& desc);
    void DestroyBuffer(BufferHandle& handle);

    // Frame boundary hooks (for future command buffer submission).
    void BeginFrame();
    void EndFrame();

    const MemoryStats& GetMemoryStats() const;
    uint64_t TotalTrackedBytes() const;
    static size_t EstimateTextureBytes(const TextureDesc& desc);

    // Applies mip cap based on remaining texture budget. Returns adjusted desc.
    TextureDesc ClampTextureToBudget(const TextureDesc& desc) const;

private:
    MetalShim() = default;

    bool CanAllocateTexture(uint64_t bytes) const;
    bool CanAllocateBuffer(uint64_t bytes) const;
    void TrackAlloc(uint64_t bytes);
    void TrackFree(uint64_t bytes);

    bool m_initialized = false;
    void* m_device = nullptr;       // id<MTLDevice>
    void* m_commandQueue = nullptr;  // id<MTLCommandQueue>
    MemoryStats m_stats{};
    uint32_t m_nextId = 1;
};

} // namespace graphics
} // namespace outlast
