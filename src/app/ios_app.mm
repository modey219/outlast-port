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
#include <exception>

static std::string SafeDocumentsPath() {
    try {
        return outlast::platform::GetDocumentsPath();
    } catch (...) {
        return std::string("/var/mobile/Documents");
    }
}

static std::string SafeDocumentsFile(const char* name) {
    try {
        return outlast::platform::GetDocumentsFilePath(name);
    } catch (...) {
        std::string docs = SafeDocumentsPath();
        return docs + "/" + (name ? name : "");
    }
}

@interface OutlastViewController : UIViewController
@property (nonatomic, strong) CADisplayLink* displayLink;
@property (nonatomic, strong) UILabel* titleLabel;
@property (nonatomic, strong) UITextView* detailView;
@property (nonatomic, assign) BOOL didRunInspection;
@end

@implementation OutlastViewController

+ (Class)layerClass {
    // Use a plain CALayer by default for maximum startup compatibility.
    // Metal-backed rendering will be attached in a later phase.
    return [CALayer class];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    @try {
        self.view.backgroundColor = [UIColor blackColor];
        [self buildStatusUI];
        [self setStatus:@"Outlast Port (Phase 1)"
                 detail:@"جاهز.\n\n"
                        "هذه النسخة لا تشغّل اللعبة بعد — وظيفتها فحص ملفات Outlast (نسخة PC) "
                        "وإخراج تقرير الاستيرادات/الحزم.\n\n"
                        "ضع ملفات اللعبة هنا ثم أعد فتح التطبيق:\n"
                        "On My iPad > OutlastPort > Outlast/\n"
                        "  Binaries/Win64/OLGame.exe (+ DLLs)\n"
                        "  OLGame/CookedPCConsole/*.upk\n\n"
                        "سيتم إنشاء:\n"
                        "- outlast_port.log\n"
                        "- outlast_inspector_report.txt\n\n"
                        "Starting in a moment..."];

        OL_LOGI("app", "OutlastViewController viewDidLoad. bounds=%.0fx%.0f scale=%.2f",
                self.view.bounds.size.width, self.view.bounds.size.height,
                [UIScreen mainScreen].scale);
    } @catch (NSException* ex) {
        OL_LOGE("app", "viewDidLoad exception: %s", ex.reason.UTF8String ? ex.reason.UTF8String : "unknown");
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    @try {
        if (self.didRunInspection) return;
        self.didRunInspection = YES;

        [self setStatus:@"Outlast Port (Phase 1)"
                 detail:@"جارٍ الفحص...\nScanning Documents/Outlast for PC Outlast files.\nPlease wait."];

        // Run inspection off the main thread so UI stays responsive.
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [self runPhase1Inspection];
        });
    } @catch (NSException* ex) {
        OL_LOGE("app", "viewDidAppear exception: %s", ex.reason.UTF8String ? ex.reason.UTF8String : "unknown");
    }
}

- (void)buildStatusUI {
    UILabel* title = [[UILabel alloc] initWithFrame:CGRectZero];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = @"OUTLAST PORT";
    title.textColor = [UIColor whiteColor];
    title.font = [UIFont boldSystemFontOfSize:28];
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 1;
    self.titleLabel = title;

    UILabel* subtitle = [[UILabel alloc] initWithFrame:CGRectZero];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    subtitle.text = @"Phase 1 inspector (PC files) - no gameplay yet";
    subtitle.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    subtitle.font = [UIFont systemFontOfSize:13];
    subtitle.textAlignment = NSTextAlignmentCenter;
    subtitle.numberOfLines = 2;

    UITextView* detail = [[UITextView alloc] initWithFrame:CGRectZero];
    detail.translatesAutoresizingMaskIntoConstraints = NO;
    detail.editable = NO;
    detail.scrollEnabled = YES;
    detail.selectable = YES;
    detail.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];
    detail.textColor = [UIColor colorWithWhite:0.92 alpha:1.0];
    detail.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    detail.text = @"Starting...";
    detail.layer.cornerRadius = 8;
    detail.alwaysBounceVertical = YES;
    self.detailView = detail;

    [self.view addSubview:title];
    [self.view addSubview:subtitle];
    [self.view addSubview:detail];

    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:safe.topAnchor constant:16],
        [title.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [title.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],

        [subtitle.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:6],
        [subtitle.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [subtitle.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],

        [detail.topAnchor constraintEqualToAnchor:subtitle.bottomAnchor constant:14],
        [detail.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [detail.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [detail.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
    ]];
}

- (void)setStatus:(NSString*)title detail:(NSString*)detail {
    void (^block)(void) = ^{
        if (title) self.titleLabel.text = title;
        if (detail) self.detailView.text = detail;
    };
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

- (void)appendDetail:(NSString*)line {
    if (!line) return;
    void (^block)(void) = ^{
        NSString* current = self.detailView.text ?: @"";
        self.detailView.text = [current stringByAppendingFormat:@"\n%@", line];
        NSRange bottom = NSMakeRange(self.detailView.text.length > 0 ? self.detailView.text.length - 1 : 0, 1);
        [self.detailView scrollRangeToVisible:bottom];
    };
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

- (void)runPhase1Inspection {
    @try {
        std::string docs = SafeDocumentsPath();
        std::string logPath = SafeDocumentsFile("outlast_port.log");
        std::string reportPath = SafeDocumentsFile("outlast_inspector_report.txt");

        OL_LOGI("app", "Phase 1 inspection starting. Documents=%s", docs.c_str());
        [self appendDetail:[NSString stringWithFormat:@"Documents: %s", docs.c_str()]];
        [self appendDetail:[NSString stringWithFormat:@"Log: %s", logPath.c_str()]];
        [self appendDetail:[NSString stringWithFormat:@"Report: %s", reportPath.c_str()]];

        int rc = 1;
        try {
            rc = outlast::loader::RunInspector(docs, "Outlast");
        } catch (const std::exception& e) {
            OL_LOGE("app", "RunInspector(Outlast) exception: %s", e.what());
            [self appendDetail:[NSString stringWithFormat:@"Inspector exception: %s", e.what()]];
        } catch (...) {
            OL_LOGE("app", "RunInspector(Outlast) unknown exception");
            [self appendDetail:@"Inspector exception: unknown"];
        }

        if (rc != 0) {
            OL_LOGW("app", "Inspector returned rc=%d. Will also scan Documents root for loose binaries...", rc);
            [self appendDetail:@"لم يتم العثور على ملفات في Documents/Outlast. سيتم فحص جذر Documents..."];
            try {
                (void)outlast::loader::RunInspector(docs, "");
            } catch (const std::exception& e) {
                OL_LOGE("app", "RunInspector(root) exception: %s", e.what());
                [self appendDetail:[NSString stringWithFormat:@"Root scan exception: %s", e.what()]];
            } catch (...) {
                OL_LOGE("app", "RunInspector(root) unknown exception");
                [self appendDetail:@"Root scan exception: unknown"];
            }
        }

        // Initialize subsystems (stubs) so we validate startup on device.
        // Do this after inspection; failures must not crash the app.
        try {
            bool metalOk = outlast::graphics::MetalShim::Instance().Initialize();
            if (!metalOk) {
                OL_LOGW("app", "Metal shim unavailable (stub mode / init failed).");
                [self appendDetail:@"Metal: unavailable (stub). هذا طبيعي في بعض الحالات."];
            } else {
                [self appendDetail:@"Metal: initialized OK."];
            }
        } catch (const std::exception& e) {
            OL_LOGE("app", "Metal init exception: %s", e.what());
            [self appendDetail:[NSString stringWithFormat:@"Metal init exception: %s", e.what()]];
        } catch (...) {
            OL_LOGE("app", "Metal init unknown exception");
            [self appendDetail:@"Metal init exception: unknown"];
        }

        try {
            outlast::platform::AudioSystem::Instance().Initialize();
            [self appendDetail:@"Audio: initialized (stub)."];
        } catch (...) {
            OL_LOGE("app", "Audio init exception");
            [self appendDetail:@"Audio: init exception."];
        }

        try {
            outlast::platform::InputSystem::Instance().Initialize();
            [self appendDetail:@"Input: initialized."];
        } catch (...) {
            OL_LOGE("app", "Input init exception");
            [self appendDetail:@"Input: init exception."];
        }

        [self startInputPollingIfNeeded];

        const std::string finalMsg =
            "اكتمل الفحص.\n\n"
            "أرسل هذين الملفين للمطور:\n- outlast_port.log\n- outlast_inspector_report.txt\n\n"
            "المسار:\n" + logPath + "\n" + reportPath + "\n\n"
            "إذا كان التقرير فارغاً: انسخ ملفات نسخة الكمبيوتر إلى Documents/Outlast/ ثم أعد فتح التطبيق.\n"
            "مهم: هذا Phase 1 (فحص فقط). تشغيل اللعبة يحتاج مرحلة ترجمة/شيمات UE3+Metal.";

        [self appendDetail:[NSString stringWithUTF8String:finalMsg.c_str()]];
        [self setStatus:@"Phase 1 Complete" detail:self.detailView.text];
        OL_LOGI("app", "Phase 1 inspection complete. See outlast_port.log and outlast_inspector_report.txt in Documents.");
    } @catch (NSException* ex) {
        const char* reason = ex.reason.UTF8String ? ex.reason.UTF8String : "unknown";
        OL_LOGE("app", "runPhase1Inspection NSException: %s", reason);
        [self appendDetail:[NSString stringWithFormat:@"Fatal NSException: %@", ex.reason ?: @"unknown"]];
    } @catch (const std::exception& e) {
        OL_LOGE("app", "runPhase1Inspection std::exception: %s", e.what());
        [self appendDetail:[NSString stringWithFormat:@"Fatal exception: %s", e.what()]];
    } @catch (...) {
        OL_LOGE("app", "runPhase1Inspection unknown fatal error");
        [self appendDetail:@"Fatal unknown error."];
    }
}

- (void)startInputPollingIfNeeded {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            if (self.displayLink) return;
            self.displayLink = [CADisplayLink displayLinkWithTarget:self selector:@selector(tick:)];
            if (@available(iOS 15.0, *)) {
                self.displayLink.preferredFrameRateRange = CAFrameRateRangeMake(15.0, 30.0, 30.0);
            } else {
                self.displayLink.preferredFramesPerSecond = 30;
            }
            [self.displayLink addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
            OL_LOGI("app", "DisplayLink started for input polling.");
        } @catch (NSException* ex) {
            OL_LOGW("app", "DisplayLink setup failed: %s", ex.reason.UTF8String ? ex.reason.UTF8String : "unknown");
        }
    });
}

- (void)tick:(CADisplayLink*)link {
    (void)link;
    @try {
        outlast::platform::InputSystem::Instance().Poll();
    } @catch (...) {
        // Never let polling crash the run loop.
    }
}

- (void)dealloc {
    if (self.displayLink) {
        [self.displayLink invalidate];
        self.displayLink = nil;
    }
    try { outlast::platform::InputSystem::Instance().Shutdown(); } catch (...) {}
    try { outlast::platform::AudioSystem::Instance().Shutdown(); } catch (...) {}
    try { outlast::graphics::MetalShim::Instance().Shutdown(); } catch (...) {}
}

@end

@interface OutlastAppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation OutlastAppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;

    @try {
        std::string docs = SafeDocumentsPath();
        try {
            outlast::platform::EnsureDirectory(docs);
        } catch (...) {
            // Best effort.
        }

        std::string logPath = SafeDocumentsFile("outlast_port.log");
        try {
            outlast::Logger::Init(logPath.c_str());
        } catch (...) {
            // Logging unavailable; continue.
        }

        OL_LOGI("app", "Outlast iOS wrapper (Phase 1) launching.");
        OL_LOGI("app", "Documents: %s", docs.c_str());
        OL_LOGI("app", "Log: %s", logPath.c_str());

        self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
        OutlastViewController* vc = [[OutlastViewController alloc] init];
        self.window.rootViewController = vc;
        self.window.backgroundColor = [UIColor blackColor];
        [self.window makeKeyAndVisible];

        OL_LOGI("app", "UI presented.");
        return YES;
    } @catch (NSException* ex) {
        // Last-resort fallback UI.
        NSLog(@"OutlastPort launch NSException: %@", ex);
        self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
        UIViewController* vc = [[UIViewController alloc] init];
        vc.view.backgroundColor = [UIColor blackColor];
        UILabel* label = [[UILabel alloc] initWithFrame:CGRectInset(vc.view.bounds, 20, 80)];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.numberOfLines = 0;
        label.textColor = [UIColor whiteColor];
        label.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
        label.text = [NSString stringWithFormat:@"OutlastPort launch error:\n%@\n\nDocuments:\n%s",
                      ex.reason ?: @"unknown", SafeDocumentsPath().c_str()];
        [vc.view addSubview:label];
        self.window.rootViewController = vc;
        [self.window makeKeyAndVisible];
        return YES;
    } @catch (const std::exception& e) {
        NSLog(@"OutlastPort launch std::exception: %s", e.what());
        return YES;
    } @catch (...) {
        NSLog(@"OutlastPort launch unknown error");
        return YES;
    }
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    @try {
        OL_LOGI("app", "Application will terminate.");
        outlast::Logger::Shutdown();
    } @catch (...) {
    }
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    @try {
        const auto& stats = outlast::graphics::MetalShim::Instance().GetMemoryStats();
        OL_LOGE("app", "MEMORY WARNING. tracked peak=%llu texture=%llu mesh=%llu rt=%llu misc=%llu failures=%u",
                (unsigned long long)stats.peakBytesUsed,
                (unsigned long long)stats.textureBytesUsed,
                (unsigned long long)stats.meshBytesUsed,
                (unsigned long long)stats.renderTargetBytesUsed,
                (unsigned long long)stats.miscBytesUsed,
                stats.allocationFailures);
    } @catch (...) {
    }
}

@end

int main(int argc, char * argv[]) {
    @autoreleasepool {
        @try {
            return UIApplicationMain(argc, argv, nil, NSStringFromClass([OutlastAppDelegate class]));
        } @catch (NSException* ex) {
            NSLog(@"OutlastPort fatal NSException: %@", ex);
            return 1;
        } @catch (const std::exception& e) {
            NSLog(@"OutlastPort fatal std::exception: %s", e.what());
            return 1;
        } @catch (...) {
            NSLog(@"OutlastPort fatal unknown exception");
            return 1;
        }
    }
}
