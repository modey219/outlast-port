#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <dispatch/dispatch.h>

#include "core/logger.h"
#include "loader/binary_inspector.h"
#include "platform/ios_paths.h"
#include "platform/audio.h"
#include "platform/input.h"
#include "graphics/metal_shim/metal_shim.h"

#include <string>

@interface OutlastViewController : UIViewController
@property (nonatomic, strong) CADisplayLink* displayLink;
@end

@implementation OutlastViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];

    // Ensure we have a CAMetalLayer-backed view for future rendering.
    CAMetalLayer* metalLayer = (CAMetalLayer*)self.view.layer;
    metalLayer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    metalLayer.framebufferOnly = YES;

    OL_LOGI("app", "OutlastViewController viewDidLoad. bounds=%.0fx%.0f scale=%.2f",
            self.view.bounds.size.width, self.view.bounds.size.height,
            [UIScreen mainScreen].scale);

    // Kick off a background inspection so UI stays responsive.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self runPhase1Inspection];
    });

    self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
    [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSDefaultRunLoopMode];
}

+ (Class)layerClass {
    return [CAMetalLayer class];
}

- (void)runPhase1Inspection {
    std::string docs = outlast::platform::GetDocumentsPath();
    OL_LOGI("app", "Phase 1 inspection starting. Documents=%s", docs.c_str());

    // Default scan location: Documents/Outlast (PC build layout copied by user).
    // We also scan Documents root for loose files to be forgiving.
    int rc = outlast::loader::RunInspector(docs, "Outlast");
    if (rc != 0) {
        OL_LOGW("app", "Inspector returned rc=%d. Will also scan Documents root for loose binaries...", rc);
        outlast::loader::RunInspector(docs, "");
    }

    // Initialize subsystems (stubs) so we validate startup on device.
    if (!outlast::graphics::MetalShim::Instance().Initialize()) {
        OL_LOGE("app", "Metal shim failed to initialize.");
    }
    outlast::platform::AudioSystem::Instance().Initialize();
    outlast::platform::InputSystem::Instance().Initialize();

    OL_LOGI("app", "Phase 1 inspection complete. See outlast_port.log and outlast_inspector_report.txt in Documents.");
}

- (void)tick:(CADisplayLink*)link {
    (void)link;
    // Phase 1: just poll input to validate controller plumbing; no rendering yet.
    outlast::platform::InputSystem::Instance().Poll();
}

- (void)dealloc {
    [self.displayLink invalidate];
    outlast::platform::InputSystem::Instance().Shutdown();
    outlast::platform::AudioSystem::Instance().Shutdown();
    outlast::graphics::MetalShim::Instance().Shutdown();
}

@end

@interface OutlastAppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation OutlastAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application; (void)launchOptions;

    std::string docs = outlast::platform::GetDocumentsPath();
    outlast::platform::EnsureDirectory(docs);
    std::string logPath = outlast::platform::GetDocumentsFilePath("outlast_port.log");
    outlast::Logger::Init(logPath.c_str());

    OL_LOGI("app", "Outlast iOS wrapper (Phase 1) launching.");
    OL_LOGI("app", "Documents: %s", docs.c_str());
    OL_LOGI("app", "Log: %s", logPath.c_str());

    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    self.window.rootViewController = [[OutlastViewController alloc] init];
    [self.window makeKeyAndVisible];
    return YES;
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    OL_LOGI("app", "Application will terminate.");
    outlast::Logger::Shutdown();
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    OL_LOGE("app", "MEMORY WARNING received. Current tracked GPU bytes=%llu",
            (unsigned long long)outlast::graphics::MetalShim::Instance().GetMemoryStats().peakBytesUsed);
}

@end

int main(int argc, char * argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([OutlastAppDelegate class]));
    }
}
