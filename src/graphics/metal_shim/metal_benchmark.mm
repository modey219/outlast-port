#import "graphics/metal_shim/metal_benchmark.h"

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <QuartzCore/CADisplayLink.h>
#import <mach/mach_time.h>

#include "core/logger.h"
#include "graphics/metal_shim/metal_shim.h"
#include "graphics/metal_shim/performance.h"

#include <array>
#include <cmath>
#include <cstring>
#include <vector>

namespace {

static uint64_t NowNs() {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) {
        mach_timebase_info(&tb);
    }
    return mach_absolute_time() * static_cast<uint64_t>(tb.numer) / static_cast<uint64_t>(tb.denom);
}

// Column-major 4x4 matrix helpers matching Metal's float4x4 convention.
struct Mat4 {
    float m[16] = {0};
};

static Mat4 Identity() {
    Mat4 r;
    r.m[0] = r.m[5] = r.m[10] = r.m[15] = 1.0f;
    return r;
}

static Mat4 Multiply(const Mat4& a, const Mat4& b) {
    Mat4 r;
    for (int c = 0; c < 4; ++c) {
        for (int row = 0; row < 4; ++row) {
            float sum = 0.0f;
            for (int k = 0; k < 4; ++k) {
                sum += a.m[k * 4 + row] * b.m[c * 4 + k];
            }
            r.m[c * 4 + row] = sum;
        }
    }
    return r;
}

static Mat4 Perspective(float fovYRad, float aspect, float nearZ, float farZ) {
    Mat4 r;
    float f = 1.0f / std::tan(fovYRad * 0.5f);
    r.m[0] = f / aspect;
    r.m[5] = f;
    r.m[10] = farZ / (nearZ - farZ);
    r.m[11] = -1.0f;
    r.m[14] = (nearZ * farZ) / (nearZ - farZ);
    return r;
}

static Mat4 Translate(float x, float y, float z) {
    Mat4 r = Identity();
    r.m[12] = x;
    r.m[13] = y;
    r.m[14] = z;
    return r;
}

static Mat4 RotateY(float angle) {
    Mat4 r = Identity();
    float c = std::cos(angle);
    float s = std::sin(angle);
    r.m[0] = c;
    r.m[2] = -s;
    r.m[8] = s;
    r.m[10] = c;
    return r;
}

static Mat4 RotateX(float angle) {
    Mat4 r = Identity();
    float c = std::cos(angle);
    float s = std::sin(angle);
    r.m[5] = c;
    r.m[6] = s;
    r.m[9] = -s;
    r.m[10] = c;
    return r;
}

struct Vertex {
    float px, py, pz;
    float nx, ny, nz;
};

static std::vector<Vertex> BuildMesh(size_t* cubeCountOut) {
    std::vector<Vertex> v;
    const float s = 0.62f;

    auto addTri = [&](float ax, float ay, float az,
                      float bx, float by, float bz,
                      float cx, float cy, float cz,
                      float nx, float ny, float nz) {
        v.push_back({ax, ay, az, nx, ny, nz});
        v.push_back({bx, by, bz, nx, ny, nz});
        v.push_back({cx, cy, cz, nx, ny, nz});
    };
    auto addQuad = [&](float ax, float ay, float az,
                       float bx, float by, float bz,
                       float cx, float cy, float cz,
                       float dx, float dy, float dz,
                       float nx, float ny, float nz) {
        addTri(ax, ay, az, bx, by, bz, cx, cy, cz, nx, ny, nz);
        addTri(ax, ay, az, cx, cy, cz, dx, dy, dz, nx, ny, nz);
    };

    // Cube (6 faces, 36 vertices)
    addQuad(-s,-s, s,  s,-s, s,  s, s, s, -s, s, s,  0, 0, 1);
    addQuad( s,-s,-s, -s,-s,-s, -s, s,-s,  s, s,-s,  0, 0,-1);
    addQuad( s,-s, s,  s,-s,-s,  s, s,-s,  s, s, s,  1, 0, 0);
    addQuad(-s,-s,-s, -s,-s, s, -s, s, s, -s, s,-s, -1, 0, 0);
    addQuad(-s, s, s,  s, s, s,  s, s,-s, -s, s,-s,  0, 1, 0);
    addQuad(-s,-s,-s,  s,-s,-s,  s,-s, s, -s,-s, s,  0,-1, 0);
    *cubeCountOut = v.size();

    // Large floor plane for fill-rate testing (6 vertices)
    const float f = 12.0f;
    const float y = -1.25f;
    addQuad(-f, y, -f,  f, y, -f,  f, y,  f, -f, y,  f,  0, 1, 0);
    return v;
}

struct BenchmarkUniforms {
    float mvp[16];
    float model[16];
    float lightDir[4];
    float time;
    float pad[3];
};

static const char* kShaderSource = R"METAL(
#include <metal_stdlib>
using namespace metal;

struct VIn {
    float3 pos [[attribute(0)]];
    float3 nrm [[attribute(1)]];
};

struct VOut {
    float4 pos [[position]];
    float3 nrm;
    float3 world;
};

struct Uniforms {
    float4x4 mvp;
    float4x4 model;
    float4 lightDir;
    float time;
    float3 pad;
};

vertex VOut benchVert(VIn in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    VOut out;
    float4 world = u.model * float4(in.pos, 1.0);
    out.world = world.xyz;
    out.nrm = normalize((u.model * float4(in.nrm, 0.0)).xyz);
    out.pos = u.mvp * float4(in.pos, 1.0);
    return out;
}

fragment float4 benchFrag(VOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    float3 L = normalize(u.lightDir.xyz);
    float ndl = max(dot(normalize(in.nrm), L), 0.0);
    float3 base = float3(0.11, 0.16, 0.13);
    float2 g = abs(fract(in.world.xz * 0.5) - 0.5);
    float line = 1.0 - smoothstep(0.0, 0.025, min(g.x, g.y));
    base = mix(base, float3(0.20, 0.42, 0.25), line * 0.55);
    float pulse = 0.9 + 0.1 * sin(u.time * 1.7);
    float3 col = base * pulse * (0.22 + 0.78 * ndl);
    float fog = clamp(length(in.world.xz) / 16.0, 0.0, 1.0);
    col = mix(col, float3(0.02, 0.03, 0.03), fog);
    return float4(col, 1.0);
}
)METAL";

} // namespace

@implementation MetalBenchmarkView {
    id<MTLDevice> _device;
    id<MTLCommandQueue> _queue;
    id<MTLRenderPipelineState> _pipeline;
    id<MTLDepthStencilState> _depthState;
    id<MTLBuffer> _meshBuffer;
    id<MTLBuffer> _uniformBufferA;
    id<MTLBuffer> _uniformBufferB;
    id<MTLTexture> _depthTexture;
    CADisplayLink* _link;
    outlast::graphics::FramePacer _pacer;
    size_t _cubeVertexCount;
    uint32_t _currentWidth;
    uint32_t _currentHeight;
    uint64_t _lastStatsNs;
    uint64_t _lastLogNs;
    float _angle;
    BOOL _running;
}

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor blackColor];
        _pacer = outlast::graphics::FramePacer(outlast::graphics::PerformanceTarget{});
        _currentWidth = 0;
        _currentHeight = 0;
        _lastStatsNs = 0;
        _lastLogNs = 0;
        _angle = 0.0f;
        _running = NO;

        CAMetalLayer* layer = (CAMetalLayer*)self.layer;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = YES;
        layer.contentsGravity = kCAGravityResize;

        _device = MTLCreateSystemDefaultDevice();
        if (!_device) {
            OL_LOGE("perf", "Metal device unavailable for benchmark view");
            return self;
        }
        layer.device = _device;
        _queue = [_device newCommandQueue];
        [self setupResources];
    }
    return self;
}

- (void)setupResources {
    NSError* err = nil;
    id<MTLLibrary> lib = [_device newLibraryWithSource:[NSString stringWithUTF8String:kShaderSource]
                                                options:nil
                                                  error:&err];
    if (!lib) {
        OL_LOGE("perf", "Shader compile failed: %s", err.localizedDescription.UTF8String ?: "unknown");
        return;
    }
    id<MTLFunction> vs = [lib newFunctionWithName:@"benchVert"];
    id<MTLFunction> fs = [lib newFunctionWithName:@"benchFrag"];
    if (!vs || !fs) {
        OL_LOGE("perf", "Missing shader functions");
        return;
    }

    MTLVertexDescriptor* vd = [MTLVertexDescriptor vertexDescriptor];
    vd.attributes[0].format = MTLVertexFormatFloat3;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatFloat3;
    vd.attributes[1].offset = 12;
    vd.attributes[1].bufferIndex = 0;
    vd.layouts[0].stride = sizeof(Vertex);
    vd.layouts[0].stepFunction = MTLVertexStepFunctionPerVertex;

    MTLRenderPipelineDescriptor* pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = vs;
    pd.fragmentFunction = fs;
    pd.vertexDescriptor = vd;
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    pd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    pd.sampleCount = 1;

    _pipeline = [_device newRenderPipelineStateWithDescriptor:pd error:&err];
    if (!_pipeline) {
        OL_LOGE("perf", "Pipeline creation failed: %s", err.localizedDescription.UTF8String ?: "unknown");
        return;
    }

    MTLDepthStencilDescriptor* dsd = [MTLDepthStencilDescriptor new];
    dsd.depthCompareFunction = MTLCompareFunctionLess;
    dsd.depthWriteEnabled = YES;
    _depthState = [_device newDepthStencilStateWithDescriptor:dsd];

    size_t cubeCount = 0;
    std::vector<Vertex> mesh = BuildMesh(&cubeCount);
    _cubeVertexCount = cubeCount;
    _meshBuffer = [_device newBufferWithBytes:mesh.data()
                                       length:mesh.size() * sizeof(Vertex)
                                      options:MTLResourceStorageModeShared];
    _uniformBufferA = [_device newBufferWithLength:sizeof(BenchmarkUniforms)
                                           options:MTLResourceStorageModeShared];
    _uniformBufferB = [_device newBufferWithLength:sizeof(BenchmarkUniforms)
                                           options:MTLResourceStorageModeShared];
    OL_LOGI("perf", "Benchmark resources ready: mesh=%zu bytes pipeline=ok", mesh.size() * sizeof(Vertex));
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self applyDrawableSizeIfNeeded];
}

- (void)applyDrawableSizeIfNeeded {
    if (!_device) return;
    uint32_t w = _pacer.Metrics().renderWidth;
    uint32_t h = _pacer.Metrics().renderHeight;
    if (w == _currentWidth && h == _currentHeight && _depthTexture) return;
    _currentWidth = w;
    _currentHeight = h;

    CAMetalLayer* layer = (CAMetalLayer*)self.layer;
    layer.drawableSize = CGSizeMake(static_cast<CGFloat>(w), static_cast<CGFloat>(h));

    MTLTextureDescriptor* td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                                 width:w
                                                                                height:h
                                                                             mipmapped:NO];
    td.usage = MTLTextureUsageRenderTarget;
    td.storageMode = MTLStorageModePrivate;
    _depthTexture = [_device newTextureWithDescriptor:td];
}

- (void)setHighQualityMode:(BOOL)enabled {
    outlast::graphics::PerformanceTarget t = _pacer.Target();
    t.allowHigherWhenFast = enabled ? true : false;
    _pacer.SetTarget(t);
    _currentWidth = 0;
    [self applyDrawableSizeIfNeeded];
    OL_LOGI("perf", "Quality mode: %s (base %ux%u @ %u fps)",
            enabled ? "HIGH (up to 1080p)" : "BALANCED (720p30)",
            t.width, t.height, t.fps);
}

- (void)handleMemoryWarning {
    _pacer.OnMemoryWarning();
    _currentWidth = 0;
    [self applyDrawableSizeIfNeeded];
    OL_LOGW("perf", "Memory warning: lowered render scale to %.2f", _pacer.Metrics().resolutionScale);
}

- (void)startBenchmark {
    if (_running) return;
    _running = YES;
    _pacer.Reset();
    _currentWidth = 0;
    [self applyDrawableSizeIfNeeded];
    if (!_link) {
        _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
        _link.preferredFramesPerSecond = static_cast<NSInteger>(_pacer.Target().fps);
        [_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    }
    _link.paused = NO;
    OL_LOGI("perf", "Benchmark started: target %ux%u @ %u fps",
            _pacer.Target().width, _pacer.Target().height, _pacer.Target().fps);
}

- (void)stopBenchmark {
    _running = NO;
    _link.paused = YES;
    OL_LOGI("perf", "Benchmark stopped: frames=%llu avg=%.2fms p95=%.2fms fps=%.1f",
            static_cast<unsigned long long>(_pacer.Metrics().renderedFrames),
            _pacer.Metrics().avgFrameMs, _pacer.Metrics().p95FrameMs, _pacer.Metrics().fps);
}

- (void)tick:(CADisplayLink*)link {
    (void)link;
    if (!_running || !_pipeline || !_queue || !_depthTexture) return;

    uint64_t now = NowNs();
    if (!_pacer.ShouldRender(now)) return;

    @autoreleasepool {
        [self applyDrawableSizeIfNeeded];
        CAMetalLayer* layer = (CAMetalLayer*)self.layer;
        id<CAMetalDrawable> drawable = [layer nextDrawable];
        if (!drawable) return;

        const auto& met = _pacer.Metrics();
        float aspect = static_cast<float>(met.renderWidth) / static_cast<float>(met.renderHeight);
        Mat4 proj = Perspective(1.05f, aspect, 0.1f, 100.0f);
        Mat4 view = Translate(0.0f, 0.25f, -4.2f);
        Mat4 vp = Multiply(proj, view);

        _angle += 0.018f;

        // Cube transform + uniforms
        Mat4 cubeModel = Multiply(RotateY(_angle), RotateX(_angle * 0.37f));
        cubeModel = Multiply(Translate(0.0f, 0.15f + 0.15f * std::sin(_angle * 1.3f), 0.0f), cubeModel);
        BenchmarkUniforms uA{};
        Mat4 cubeMvp = Multiply(vp, cubeModel);
        std::memcpy(uA.mvp, cubeMvp.m, sizeof(uA.mvp));
        std::memcpy(uA.model, cubeModel.m, sizeof(uA.model));
        uA.lightDir[0] = 0.4f; uA.lightDir[1] = 0.85f; uA.lightDir[2] = 0.35f; uA.lightDir[3] = 0.0f;
        uA.time = static_cast<float>(_angle);
        std::memcpy([_uniformBufferA contents], &uA, sizeof(uA));

        BenchmarkUniforms uB{};
        Mat4 floorModel = Identity();
        Mat4 floorMvp = Multiply(vp, floorModel);
        std::memcpy(uB.mvp, floorMvp.m, sizeof(uB.mvp));
        std::memcpy(uB.model, floorModel.m, sizeof(uB.model));
        uB.lightDir[0] = 0.4f; uB.lightDir[1] = 0.85f; uB.lightDir[2] = 0.35f; uB.lightDir[3] = 0.0f;
        uB.time = static_cast<float>(_angle);
        std::memcpy([_uniformBufferB contents], &uB, sizeof(uB));

        MTLRenderPassDescriptor* rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = drawable.texture;
        rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
        rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.02, 0.03, 0.03, 1.0);
        rpd.depthAttachment.texture = _depthTexture;
        rpd.depthAttachment.loadAction = MTLLoadActionClear;
        rpd.depthAttachment.storeAction = MTLStoreActionDontCare;
        rpd.depthAttachment.clearDepth = 1.0;

        id<MTLCommandBuffer> cb = [_queue commandBuffer];
        id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
        [enc setRenderPipelineState:_pipeline];
        [enc setDepthStencilState:_depthState];
        [enc setVertexBuffer:_meshBuffer offset:0 atIndex:0];
        [enc setVertexBuffer:_uniformBufferA offset:0 atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:_cubeVertexCount];
        [enc setVertexBuffer:_meshBuffer offset:_cubeVertexCount * sizeof(Vertex) atIndex:0];
        [enc setVertexBuffer:_uniformBufferB offset:0 atIndex:1];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        [enc endEncoding];
        [cb presentDrawable:drawable];
        [cb commit];
    }

    _pacer.RecordRender(now);

    if (_lastStatsNs == 0 || now - _lastStatsNs >= 500000000ULL) {
        _lastStatsNs = now;
        const auto& m = _pacer.Metrics();
        uint64_t trackedMB = outlast::graphics::MetalShim::Instance().TotalTrackedBytes() / (1024 * 1024);
        NSString* summary = [NSString stringWithFormat:
            @"%ux%u (scale %.2f) | %.1f fps | avg %.1f ms | p95 %.1f ms | skipped %u | GPU-tracked %llu MB",
            m.renderWidth, m.renderHeight, m.resolutionScale, m.fps, m.avgFrameMs, m.p95FrameMs,
            m.skippedFrames, (unsigned long long)trackedMB];
        if (self.onStats) self.onStats(summary);
        if (_lastLogNs == 0 || now - _lastLogNs >= 2000000000ULL) {
            _lastLogNs = now;
            OL_LOGI("perf", "720p30 profile: %s", summary.UTF8String ?: "");
        }
    }
}

- (void)dealloc {
    [_link invalidate];
}

@end
