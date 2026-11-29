#include "glasses_renderer.h"

#include "render/screen_geometry.h"
#include "view_math.h"

#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <string>

namespace mac {
namespace {

// Same shading as the Windows pixel shader: texel times the per-screen colour
// (brightness). Vertices are the 6-vertex quads of make_screen_quad.
const char* kShaderSource = R"METAL(
#include <metal_stdlib>
using namespace metal;

struct Vertex { float3 pos; float2 uv; };
struct Uniforms { float4x4 view_proj; float4 color; float4 placeholder; };
struct VOut { float4 pos [[position]]; float2 uv; };

vertex VOut vs_main(uint vid [[vertex_id]],
                    const device float* verts [[buffer(0)]],
                    constant Uniforms& u [[buffer(1)]]) {
    const device float* v = verts + vid * 5;
    VOut o;
    o.pos = u.view_proj * float4(v[0], v[1], v[2], 1.0);
    o.uv = float2(v[3], v[4]);
    return o;
}

fragment float4 fs_textured(VOut in [[stage_in]],
                            texture2d<float> tex [[texture(0)]],
                            sampler s [[sampler(0)]],
                            constant Uniforms& u [[buffer(1)]]) {
    float4 texel = tex.sample(s, in.uv);
    return float4(texel.rgb * u.color.rgb, 1.0);
}

fragment float4 fs_placeholder(VOut in [[stage_in]], constant Uniforms& u [[buffer(1)]]) {
    // Labelled test screen: the layout colour with a thin frame and grid.
    float2 g = abs(fract(in.uv * float2(16.0, 9.0)) - 0.5);
    float grid = step(0.47, max(g.x, g.y));
    float frame = step(0.49, max(abs(in.uv.x - 0.5), abs(in.uv.y - 0.5)));
    float3 base = u.placeholder.rgb * 0.55;
    float3 c = mix(base, float3(1.0), max(frame, grid * 0.25));
    return float4(c * u.color.rgb, 1.0);
}
)METAL";

struct Uniforms {
    std::array<float, 16> view_proj;
    std::array<float, 4> color;
    std::array<float, 4> placeholder;
};

}  // namespace

struct GlassesRenderer::Impl {
    NSWindow* window = nil;
    CAMetalLayer* layer = nil;
    id<MTLDevice> device = nil;
    id<MTLCommandQueue> queue = nil;
    id<MTLRenderPipelineState> textured = nil;
    id<MTLRenderPipelineState> placeholder = nil;
    id<MTLDepthStencilState> depth_state = nil;
    id<MTLSamplerState> sampler = nil;
    id<MTLTexture> depth = nil;
    CVMetalTextureCacheRef cache = nullptr;
    NSScreen* screen = nil;
    CGDirectDisplayID display = kCGNullDirectDisplay;

    void place(NSScreen* target) {
        screen = target;
        const NSRect frame = target.frame;
        [window setFrame:frame display:YES];
        layer.contentsScale = target.backingScaleFactor;
        layer.drawableSize = CGSizeMake(frame.size.width * target.backingScaleFactor,
                                        frame.size.height * target.backingScaleFactor);
        [window orderFrontRegardless];
    }
};

GlassesRenderer::GlassesRenderer() : impl_(std::make_unique<Impl>()) {}

GlassesRenderer::~GlassesRenderer() {
    close();
}

bool GlassesRenderer::init(NSScreen* glasses, std::string& error) {
    close();
    Impl& r = *impl_;
    r.screen = glasses;
    r.display = display_id_of(glasses);
    r.device = MTLCreateSystemDefaultDevice();
    if (r.device == nil) {
        error = "no Metal device";
        return false;
    }
    r.queue = [r.device newCommandQueue];

    NSError* ns_error = nil;
    id<MTLLibrary> library = [r.device newLibraryWithSource:[NSString stringWithUTF8String:kShaderSource]
                                                    options:nil
                                                      error:&ns_error];
    if (library == nil) {
        error = std::string("shader compile failed: ") + ns_error.localizedDescription.UTF8String;
        return false;
    }
    MTLRenderPipelineDescriptor* pipeline = [[MTLRenderPipelineDescriptor alloc] init];
    pipeline.vertexFunction = [library newFunctionWithName:@"vs_main"];
    pipeline.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    pipeline.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
    pipeline.fragmentFunction = [library newFunctionWithName:@"fs_textured"];
    r.textured = [r.device newRenderPipelineStateWithDescriptor:pipeline error:&ns_error];
    pipeline.fragmentFunction = [library newFunctionWithName:@"fs_placeholder"];
    r.placeholder = [r.device newRenderPipelineStateWithDescriptor:pipeline error:&ns_error];
    if (r.textured == nil || r.placeholder == nil) {
        error = std::string("pipeline creation failed: ") +
                (ns_error != nil ? ns_error.localizedDescription.UTF8String : "unknown");
        return false;
    }
    MTLDepthStencilDescriptor* depth = [[MTLDepthStencilDescriptor alloc] init];
    depth.depthCompareFunction = MTLCompareFunctionLess;
    depth.depthWriteEnabled = YES;
    r.depth_state = [r.device newDepthStencilStateWithDescriptor:depth];

    MTLSamplerDescriptor* sampler = [[MTLSamplerDescriptor alloc] init];
    sampler.minFilter = MTLSamplerMinMagFilterLinear;
    sampler.magFilter = MTLSamplerMinMagFilterLinear;
    sampler.mipFilter = MTLSamplerMipFilterNotMipmapped;
    sampler.maxAnisotropy = 8;
    sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
    sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
    r.sampler = [r.device newSamplerStateWithDescriptor:sampler];

    if (CVMetalTextureCacheCreate(kCFAllocatorDefault, nullptr, r.device, nullptr, &r.cache) != kCVReturnSuccess) {
        error = "could not create the capture texture cache";
        return false;
    }

    const NSRect frame = glasses.frame;
    r.window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, frame.size.width, frame.size.height)
                                           styleMask:NSWindowStyleMaskBorderless
                                             backing:NSBackingStoreBuffered
                                               defer:NO
                                              screen:glasses];
    r.window.releasedWhenClosed = NO;
    r.window.level = NSScreenSaverWindowLevel;
    r.window.backgroundColor = NSColor.blackColor;
    r.window.opaque = YES;
    r.window.hasShadow = NO;
    r.window.ignoresMouseEvents = YES;
    r.window.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                  NSWindowCollectionBehaviorStationary |
                                  NSWindowCollectionBehaviorFullScreenAuxiliary;
    // Keep the workspace out of its own capture (and out of screenshots).
    r.window.sharingType = NSWindowSharingNone;

    NSView* view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    view.wantsLayer = YES;
    r.layer = [CAMetalLayer layer];
    r.layer.device = r.device;
    r.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    r.layer.framebufferOnly = YES;
    r.layer.displaySyncEnabled = YES;
    r.layer.maximumDrawableCount = 3;  // smooth pacing; the pose is sampled after nextDrawable
    r.layer.contentsScale = glasses.backingScaleFactor;
    r.layer.drawableSize = CGSizeMake(frame.size.width * glasses.backingScaleFactor,
                                      frame.size.height * glasses.backingScaleFactor);
    r.layer.opaque = YES;
    view.layer = r.layer;
    r.window.contentView = view;
    r.place(glasses);
    return true;
}

void GlassesRenderer::close() {
    Impl& r = *impl_;
    if (r.window != nil) {
        [r.window orderOut:nil];
        [r.window close];
        r.window = nil;
    }
    r.layer = nil;
    r.depth = nil;
    if (r.cache != nullptr) {
        CFRelease(r.cache);
        r.cache = nullptr;
    }
}

id<MTLDevice> GlassesRenderer::device() const {
    return impl_->device;
}

CGDirectDisplayID GlassesRenderer::display() const {
    return impl_->display;
}

bool GlassesRenderer::follow_display() {
    Impl& r = *impl_;
    if (r.window == nil || r.display == kCGNullDirectDisplay) {
        return false;
    }
    for (NSScreen* candidate in NSScreen.screens) {
        if (display_id_of(candidate) != r.display) {
            continue;
        }
        const bool moved = !NSEqualRects(r.window.frame, candidate.frame) || candidate != r.screen;
        if (moved) {
            r.place(candidate);
        }
        return moved;
    }
    return false;  // glasses unplugged: leave the window where it is
}

CVMetalTextureCacheRef GlassesRenderer::texture_cache() const {
    return impl_->cache;
}

NSScreen* GlassesRenderer::screen() const {
    return impl_->screen;
}

void GlassesRenderer::render(
    const std::function<void(gt::Quat& head, float& fov_deg, std::vector<RenderScreen>& screens)>& prepare) {
    Impl& r = *impl_;
    if (r.layer == nil) {
        return;
    }
    @autoreleasepool {
        id<CAMetalDrawable> drawable = [r.layer nextDrawable];
        if (drawable == nil) {
            return;
        }
        gt::Quat head;
        float fov_horizontal_deg = 46.0f;
        std::vector<RenderScreen> screens;
        prepare(head, fov_horizontal_deg, screens);
        const NSUInteger width = drawable.texture.width;
        const NSUInteger height = drawable.texture.height;
        if (r.depth == nil || r.depth.width != width || r.depth.height != height) {
            MTLTextureDescriptor* d =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float
                                                                   width:width
                                                                  height:height
                                                               mipmapped:NO];
            d.usage = MTLTextureUsageRenderTarget;
            d.storageMode = MTLStorageModePrivate;
            r.depth = [r.device newTextureWithDescriptor:d];
        }
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = drawable.texture;
        pass.colorAttachments[0].loadAction = MTLLoadActionClear;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        // Black is transparent on the birdbath optics.
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
        pass.depthAttachment.texture = r.depth;
        pass.depthAttachment.loadAction = MTLLoadActionClear;
        pass.depthAttachment.storeAction = MTLStoreActionDontCare;
        pass.depthAttachment.clearDepth = 1.0;

        id<MTLCommandBuffer> commands = [r.queue commandBuffer];
        id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
        [encoder setDepthStencilState:r.depth_state];
        [encoder setCullMode:MTLCullModeNone];

        const float aspect = static_cast<float>(width) / static_cast<float>(std::max<NSUInteger>(height, 1));
        const gt::Mat4 view_proj = gt::view_projection(head, fov_horizontal_deg, aspect);
        for (const RenderScreen& screen : screens) {
            const auto quad = gt::make_screen_quad(screen.layout);
            Uniforms uniforms{};
            uniforms.view_proj = view_proj.m;
            uniforms.color = {screen.brightness, screen.brightness, screen.brightness, 1.0f};
            uniforms.placeholder = {screen.layout.color[0], screen.layout.color[1], screen.layout.color[2], 1.0f};
            [encoder setRenderPipelineState:screen.texture != nil ? r.textured : r.placeholder];
            [encoder setVertexBytes:quad.data() length:sizeof(quad) atIndex:0];
            [encoder setVertexBytes:&uniforms length:sizeof(uniforms) atIndex:1];
            [encoder setFragmentBytes:&uniforms length:sizeof(uniforms) atIndex:1];
            if (screen.texture != nil) {
                [encoder setFragmentTexture:screen.texture atIndex:0];
                [encoder setFragmentSamplerState:r.sampler atIndex:0];
            }
            [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
        }
        [encoder endEncoding];
        [commands presentDrawable:drawable];
        [commands commit];
        CVMetalTextureCacheFlush(r.cache, 0);
    }
}

CGDirectDisplayID display_id_of(NSScreen* screen) {
    NSNumber* number = screen.deviceDescription[@"NSScreenNumber"];
    return number != nil ? static_cast<CGDirectDisplayID>(number.unsignedIntValue) : kCGNullDirectDisplay;
}

NSScreen* find_glasses_screen(const std::vector<CGDirectDisplayID>& exclude) {
    NSScreen* fallback = nil;
    for (NSScreen* screen in NSScreen.screens) {
        const CGDirectDisplayID display = display_id_of(screen);
        if (display == kCGNullDirectDisplay || CGDisplayIsBuiltin(display) ||
            std::find(exclude.begin(), exclude.end(), display) != exclude.end()) {
            continue;
        }
        NSString* name = screen.localizedName.lowercaseString;
        if ([name containsString:@"rayneo"] || [name containsString:@"gt max"] ||
            CGDisplayVendorNumber(display) == 0x3941 || [name containsString:@"ffalcon"]) {
            return screen;
        }
        if (fallback == nil) {
            fallback = screen;
        }
    }
    return fallback;
}

}  // namespace mac
