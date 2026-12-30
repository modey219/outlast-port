#include "graphics/metal_shim/metal_shim.h"

#include "core/logger.h"

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif

#if defined(__APPLE__)
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#endif

#include <algorithm>

namespace outlast {
namespace graphics {

static uint64_t BytesPerPixel(TextureFormat fmt) {
    switch (fmt) {
        case TextureFormat::RGBA8: return 4;
        case TextureFormat::BGRA8: return 4;
        case TextureFormat::R8:    return 1;
        case TextureFormat::RG8:   return 2;
        case TextureFormat::BC1:   return 1; // block-compressed, handled specially
        case TextureFormat::BC3:   return 1;
        case TextureFormat::BC5:   return 1;
    }
    return 4;
}

static bool IsCompressed(TextureFormat fmt) {
    return fmt == TextureFormat::BC1 || fmt == TextureFormat::BC3 || fmt == TextureFormat::BC5;
}

static uint64_t BlockBytes(TextureFormat fmt) {
    switch (fmt) {
        case TextureFormat::BC1: return 8;
        case TextureFormat::BC3: return 16;
        case TextureFormat::BC5: return 16;
        default: return 0;
    }
}

MetalShim& MetalShim::Instance() {
    static MetalShim s;
    return s;
}

bool MetalShim::Initialize() {
    if (m_initialized) return true;

    OL_LOGI("metal", "Initializing Metal shim...");
    OL_LOGI("metal", "Memory budget: total=%lluMB textures=%lluMB meshes=%lluMB rt=%lluMB reserve=%lluMB misc=%lluMB safety=%lluMB",
            (unsigned long long)(MemoryBudget::kTotalAppBudgetBytes / (1024*1024)),
            (unsigned long long)(MemoryBudget::kTextureBudgetBytes / (1024*1024)),
            (unsigned long long)(MemoryBudget::kMeshBufferBudgetBytes / (1024*1024)),
            (unsigned long long)(MemoryBudget::kRenderTargetBudgetBytes / (1024*1024)),
            (unsigned long long)(MemoryBudget::kStreamingReserveBytes / (1024*1024)),
            (unsigned long long)(MemoryBudget::kMiscBudgetBytes / (1024*1024)),
            (unsigned long long)(MemoryBudget::kSafetyMarginBytes / (1024*1024)));

#if defined(__APPLE__)
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) {
            OL_LOGE("metal", "MTLCreateSystemDefaultDevice returned nil. Metal unavailable.");
            return false;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        if (!queue) {
            OL_LOGE("metal", "Failed to create MTLCommandQueue.");
            return false;
        }
        m_device = (__bridge_retained void*)device;
        m_commandQueue = (__bridge_retained void*)queue;

        OL_LOGI("metal", "Metal device: %s", [[device name] UTF8String]);
        OL_LOGI("metal", "maxThreadgroupMemory=%lu",
                (unsigned long)[device maxThreadgroupMemoryLength]);
#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
        // On iOS, recommendedMaxWorkingSetSize gives a hint for memory pressure.
        if (@available(iOS 16.0, *)) {
            if ([device respondsToSelector:@selector(recommendedMaxWorkingSetSize)]) {
                OL_LOGI("metal", "recommendedMaxWorkingSetSize=%lluMB",
                        (unsigned long long)device.recommendedMaxWorkingSetSize / (1024*1024));
            }
        }
#elif defined(TARGET_OS_OSX) && TARGET_OS_OSX
        if ([device respondsToSelector:@selector(isLowPower)]) {
            OL_LOGI("metal", "lowPower=%s", [device isLowPower] ? "yes" : "no");
        }
        if ([device respondsToSelector:@selector(isHeadless)]) {
            OL_LOGI("metal", "headless=%s", [device isHeadless] ? "yes" : "no");
        }
#endif
    }
    m_initialized = true;
    OL_LOGI("metal", "Metal shim initialized successfully.");
    return true;
#else
    OL_LOGW("metal", "Metal not available on this platform (non-Apple build). Shim running in stub mode.");
    m_initialized = false;
    return false;
#endif
}

void MetalShim::Shutdown() {
    if (!m_initialized) return;
    OL_LOGI("metal", "Shutting down Metal shim. peakBytesUsed=%llu allocFailures=%u",
            (unsigned long long)m_stats.peakBytesUsed, m_stats.allocationFailures);
#if defined(__APPLE__)
    @autoreleasepool {
        if (m_commandQueue) {
            CFRelease(m_commandQueue);
            m_commandQueue = nullptr;
        }
        if (m_device) {
            CFRelease(m_device);
            m_device = nullptr;
        }
    }
#endif
    m_initialized = false;
}

bool MetalShim::IsInitialized() const {
    return m_initialized;
}

size_t MetalShim::EstimateTextureBytes(const TextureDesc& desc) {
    if (desc.width == 0 || desc.height == 0 || desc.mipLevels == 0) return 0;
    uint64_t total = 0;
    uint32_t w = desc.width;
    uint32_t h = desc.height;
    for (uint32_t mip = 0; mip < desc.mipLevels; ++mip) {
        uint32_t mw = std::max(1u, w);
        uint32_t mh = std::max(1u, h);
        if (IsCompressed(desc.format)) {
            uint32_t blocksW = (mw + 3) / 4;
            uint32_t blocksH = (mh + 3) / 4;
            total += static_cast<uint64_t>(blocksW) * static_cast<uint64_t>(blocksH) * BlockBytes(desc.format);
        } else {
            total += static_cast<uint64_t>(mw) * static_cast<uint64_t>(mh) * BytesPerPixel(desc.format);
        }
        w /= 2;
        h /= 2;
    }
    // Align to 256 bytes (common Metal allocation granularity).
    const uint64_t align = 256;
    total = (total + align - 1) & ~(align - 1);
    return static_cast<size_t>(total);
}

TextureDesc MetalShim::ClampTextureToBudget(const TextureDesc& desc) const {
    TextureDesc adjusted = desc;
    if (adjusted.mipLevels == 0) adjusted.mipLevels = 1;

    // On a 1.8GB budget we cap max dimension aggressively.
    const uint32_t kMaxDim = 2048;
    while ((adjusted.width > kMaxDim || adjusted.height > kMaxDim) && (adjusted.width > 1 || adjusted.height > 1)) {
        adjusted.width = std::max(1u, adjusted.width / 2);
        adjusted.height = std::max(1u, adjusted.height / 2);
        if (adjusted.mipLevels > 1) adjusted.mipLevels -= 1;
    }

    // Drop top mips until we fit within remaining texture budget.
    while (adjusted.mipLevels > 1) {
        uint64_t bytes = EstimateTextureBytes(adjusted);
        uint64_t remaining = (MemoryBudget::kTextureBudgetBytes > m_stats.textureBytesUsed)
                                 ? (MemoryBudget::kTextureBudgetBytes - m_stats.textureBytesUsed)
                                 : 0;
        if (bytes <= remaining) break;
        // Drop the largest mip (halve dimensions).
        adjusted.width = std::max(1u, adjusted.width / 2);
        adjusted.height = std::max(1u, adjusted.height / 2);
        adjusted.mipLevels -= 1;
    }
    return adjusted;
}

bool MetalShim::CanAllocateTexture(uint64_t bytes) const {
    if (bytes > MemoryBudget::kTextureBudgetBytes) return false;
    if (m_stats.textureBytesUsed + bytes > MemoryBudget::kTextureBudgetBytes) return false;
    if (TotalTrackedBytes() + bytes + MemoryBudget::kSafetyMarginBytes > MemoryBudget::kTotalAppBudgetBytes) return false;
    return true;
}

bool MetalShim::CanAllocateBuffer(uint64_t bytes) const {
    if (bytes > MemoryBudget::kMeshBufferBudgetBytes) return false;
    if (m_stats.meshBytesUsed + bytes > MemoryBudget::kMeshBufferBudgetBytes) return false;
    if (TotalTrackedBytes() + bytes + MemoryBudget::kSafetyMarginBytes > MemoryBudget::kTotalAppBudgetBytes) return false;
    return true;
}

uint64_t MetalShim::TotalTrackedBytes() const {
    return m_stats.textureBytesUsed + m_stats.meshBytesUsed + m_stats.renderTargetBytesUsed + m_stats.miscBytesUsed;
}

void MetalShim::TrackAlloc(uint64_t bytes) {
    if (m_stats.peakBytesUsed < TotalTrackedBytes()) m_stats.peakBytesUsed = TotalTrackedBytes();
    // peak updated after category-specific add in callers; keep safe here too.
    uint64_t total = TotalTrackedBytes() + bytes;
    if (total > m_stats.peakBytesUsed) m_stats.peakBytesUsed = total;
}

void MetalShim::TrackFree(uint64_t bytes) {
    (void)bytes;
}

TextureHandle MetalShim::CreateTexture(const TextureDesc& desc) {
    TextureHandle handle{};
    TextureDesc adjusted = ClampTextureToBudget(desc);
    const uint64_t bytes = EstimateTextureBytes(adjusted);

    if (bytes == 0) {
        OL_LOGE("metal", "CreateTexture rejected: zero-sized texture (%ux%u mips=%u)", desc.width, desc.height, desc.mipLevels);
        m_stats.allocationFailures++;
        return handle;
    }

    if (!CanAllocateTexture(bytes)) {
        OL_LOGE("metal", "CreateTexture REJECTED (budget): name=%s req=%lluB usedTex=%lluB total=%lluB",
                desc.debugName ? desc.debugName : "(unnamed)",
                (unsigned long long)bytes,
                (unsigned long long)m_stats.textureBytesUsed,
                (unsigned long long)TotalTrackedBytes());
        m_stats.allocationFailures++;
        return handle;
    }

#if defined(__APPLE__)
    if (!m_initialized || !m_device) {
        OL_LOGE("metal", "CreateTexture failed: Metal not initialized");
        m_stats.allocationFailures++;
        return handle;
    }
    @autoreleasepool {
        MTLPixelFormat pf = MTLPixelFormatRGBA8Unorm;
        switch (adjusted.format) {
            case TextureFormat::RGBA8: pf = MTLPixelFormatRGBA8Unorm; break;
            case TextureFormat::BGRA8: pf = MTLPixelFormatBGRA8Unorm; break;
            case TextureFormat::R8:    pf = MTLPixelFormatR8Unorm; break;
            case TextureFormat::RG8:   pf = MTLPixelFormatRG8Unorm; break;
            case TextureFormat::BC1:
                if (@available(iOS 16.4, *)) { pf = MTLPixelFormatBC1_RGBA; }
                else { OL_LOGW("metal", "BC1 not supported on this iOS; falling back to RGBA8 for %s", adjusted.debugName ? adjusted.debugName : "(unnamed)"); pf = MTLPixelFormatRGBA8Unorm; }
                break;
            case TextureFormat::BC3:
                if (@available(iOS 16.4, *)) { pf = MTLPixelFormatBC3_RGBA; }
                else { OL_LOGW("metal", "BC3 not supported on this iOS; falling back to RGBA8 for %s", adjusted.debugName ? adjusted.debugName : "(unnamed)"); pf = MTLPixelFormatRGBA8Unorm; }
                break;
            case TextureFormat::BC5:
                if (@available(iOS 16.4, *)) { pf = MTLPixelFormatBC5_RGUnorm; }
                else { OL_LOGW("metal", "BC5 not supported on this iOS; falling back to RGBA8 for %s", adjusted.debugName ? adjusted.debugName : "(unnamed)"); pf = MTLPixelFormatRGBA8Unorm; }
                break;
        }

        MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pf
                                                                                      width:adjusted.width
                                                                                     height:adjusted.height
                                                                                  mipmapped:(adjusted.mipLevels > 1)];
        td.mipmapLevelCount = adjusted.mipLevels;
        td.storageMode = MTLStorageModePrivate;
        td.usage = MTLTextureUsageShaderRead;
        if (adjusted.renderTarget) {
            td.usage |= MTLTextureUsageRenderTarget;
        }

        id<MTLDevice> device = (__bridge id<MTLDevice>)m_device;
        id<MTLTexture> tex = [device newTextureWithDescriptor:td];
        if (!tex) {
            OL_LOGE("metal", "newTextureWithDescriptor FAILED for %s (%ux%u mips=%u bytes=%llu)",
                    adjusted.debugName ? adjusted.debugName : "(unnamed)",
                    adjusted.width, adjusted.height, adjusted.mipLevels,
                    (unsigned long long)bytes);
            m_stats.allocationFailures++;
            return handle;
        }
        if (adjusted.debugName) {
            tex.label = [NSString stringWithUTF8String:adjusted.debugName];
        }
        handle.opaque = (__bridge_retained void*)tex;
        handle.id = m_nextId++;
    }
#else
    // Stub mode: track budget only, no real GPU allocation.
    handle.opaque = reinterpret_cast<void*>(static_cast<uintptr_t>(m_nextId));
    handle.id = m_nextId++;
#endif

    m_stats.textureBytesUsed += bytes;
    if (TotalTrackedBytes() > m_stats.peakBytesUsed) m_stats.peakBytesUsed = TotalTrackedBytes();

    OL_LOGI("metal", "Texture allocated: id=%u name=%s %ux%u mips=%u bytes=%llu totalTex=%lluMB",
            handle.id,
            adjusted.debugName ? adjusted.debugName : "(unnamed)",
            adjusted.width, adjusted.height, adjusted.mipLevels,
            (unsigned long long)bytes,
            (unsigned long long)(m_stats.textureBytesUsed / (1024*1024)));
    return handle;
}

void MetalShim::DestroyTexture(TextureHandle& handle) {
    if (!handle.opaque) return;
    // We don't store the byte size per handle in this phase; budget is reclaimed by a conservative reset path.
    // Phase 2 will add a handle table. For now, log and release the object.
#if defined(__APPLE__)
    @autoreleasepool {
        CFRelease(handle.opaque);
    }
#endif
    OL_LOGI("metal", "Texture destroyed: id=%u (byte accounting will be precise in phase 2 handle table)", handle.id);
    handle.opaque = nullptr;
    handle.id = 0;
}

BufferHandle MetalShim::CreateBuffer(const BufferDesc& desc) {
    BufferHandle handle{};
    if (desc.sizeBytes == 0) {
        OL_LOGE("metal", "CreateBuffer rejected: zero size name=%s", desc.debugName ? desc.debugName : "(unnamed)");
        m_stats.allocationFailures++;
        return handle;
    }
    if (!CanAllocateBuffer(desc.sizeBytes)) {
        OL_LOGE("metal", "CreateBuffer REJECTED (budget): name=%s req=%zu usedMesh=%llu total=%llu",
                desc.debugName ? desc.debugName : "(unnamed)",
                desc.sizeBytes,
                (unsigned long long)m_stats.meshBytesUsed,
                (unsigned long long)TotalTrackedBytes());
        m_stats.allocationFailures++;
        return handle;
    }

#if defined(__APPLE__)
    if (!m_initialized || !m_device) {
        OL_LOGE("metal", "CreateBuffer failed: Metal not initialized");
        m_stats.allocationFailures++;
        return handle;
    }
    @autoreleasepool {
        id<MTLDevice> device = (__bridge id<MTLDevice>)m_device;
        id<MTLBuffer> buf = [device newBufferWithLength:desc.sizeBytes options:MTLResourceStorageModeShared];
        if (!buf) {
            OL_LOGE("metal", "newBufferWithLength FAILED for %s (%zu bytes)", desc.debugName ? desc.debugName : "(unnamed)", desc.sizeBytes);
            m_stats.allocationFailures++;
            return handle;
        }
        if (desc.debugName) buf.label = [NSString stringWithUTF8String:desc.debugName];
        handle.opaque = (__bridge_retained void*)buf;
        handle.id = m_nextId++;
    }
#else
    handle.opaque = reinterpret_cast<void*>(static_cast<uintptr_t>(m_nextId));
    handle.id = m_nextId++;
#endif

    m_stats.meshBytesUsed += desc.sizeBytes;
    if (TotalTrackedBytes() > m_stats.peakBytesUsed) m_stats.peakBytesUsed = TotalTrackedBytes();

    OL_LOGI("metal", "Buffer allocated: id=%u name=%s size=%zu totalMesh=%lluMB",
            handle.id, desc.debugName ? desc.debugName : "(unnamed)", desc.sizeBytes,
            (unsigned long long)(m_stats.meshBytesUsed / (1024*1024)));
    return handle;
}

void MetalShim::DestroyBuffer(BufferHandle& handle) {
    if (!handle.opaque) return;
#if defined(__APPLE__)
    @autoreleasepool {
        CFRelease(handle.opaque);
    }
#endif
    OL_LOGI("metal", "Buffer destroyed: id=%u (byte accounting will be precise in phase 2 handle table)", handle.id);
    handle.opaque = nullptr;
    handle.id = 0;
}

void MetalShim::BeginFrame() {
    // Phase 2: create command buffer + encoder.
}

void MetalShim::EndFrame() {
    // Phase 2: commit/present.
}

const MemoryStats& MetalShim::GetMemoryStats() const {
    return m_stats;
}

} // namespace graphics
} // namespace outlast
