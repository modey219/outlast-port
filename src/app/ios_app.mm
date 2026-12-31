#import <UIKit/UIKit.h>
#import <QuartzCore/CALayer.h>
#import <dispatch/dispatch.h>

#include "core/logger.h"
#include "loader/binary_inspector.h"
#include "platform/ios_paths.h"
#include "platform/audio.h"
#include "platform/input.h"
#include "graphics/metal_shim/metal_shim.h"
#include "graphics/metal_shim/metal_benchmark.h"

#include <string>
#include <exception>
#include <sstream>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <signal.h>
#include <fcntl.h>
#include <unistd.h>
#include <execinfo.h>

static std::string SafeDocumentsPath();
static std::string SafeDocumentsFile(const char* name);

static char g_crashLogPath[1024] = {0};
static char g_bootLogPath[1024] = {0};

static void WriteFileAsyncSafe(const char* path, const char* data, size_t len) {
    if (!path || !path[0] || !data || len == 0) return;
    int fd = ::open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        ssize_t ignored = ::write(fd, data, len);
        (void)ignored;
        ::close(fd);
    }
}

static void CrashAppendAsyncSafe(const char* data, size_t len) {
    WriteFileAsyncSafe(g_crashLogPath, data, len);
}

// Synchronous breadcrumbs so we can see exactly how far launch gets before a kill.
static void BootTrace(const char* stage) {
    if (!g_bootLogPath[0] || !stage) return;
    char line[256];
    int n = std::snprintf(line, sizeof(line), "%s\n", stage);
    if (n > 0) WriteFileAsyncSafe(g_bootLogPath, line, static_cast<size_t>(n));
}

static void CrashExceptionHandler(NSException* ex) {
    @autoreleasepool {
        NSString* line = [NSString stringWithFormat:@"NSException: %@ | %@\n%@\n",
                          ex.name ?: @"unknown", ex.reason ?: @"unknown",
                          [ex.callStackSymbols componentsJoinedByString:@"\n"] ?: @""];
        CrashAppendAsyncSafe(line.UTF8String, strlen(line.UTF8String));
        BootTrace("CRASH: NSException");
    }
}

static void CrashSignalHandler(int sig) {
    // Avoid non-async-signal-safe calls (strsignal / NSString) inside a signal handler.
    const char* prefix = "\nCRASH SIGNAL: ";
    CrashAppendAsyncSafe(prefix, std::strlen(prefix));
    char num[16];
    int n = 0;
    unsigned int v = static_cast<unsigned int>(sig);
    if (v == 0) {
        num[n++] = '0';
    } else {
        char tmp[16];
        int t = 0;
        while (v > 0) { tmp[t++] = static_cast<char>('0' + (v % 10)); v /= 10; }
        while (t > 0) num[n++] = tmp[--t];
    }
    num[n++] = '\n';
    CrashAppendAsyncSafe(num, static_cast<size_t>(n));
    BootTrace("CRASH: signal");
    void* frames[64];
    int count = ::backtrace(frames, 64);
    int fd = ::open(g_crashLogPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        ::backtrace_symbols_fd(frames, count, fd);
        ::close(fd);
    }
    _exit(1);
}

static void InstallCrashHandlers() {
    std::string p = SafeDocumentsFile("outlast_crash.log");
    std::snprintf(g_crashLogPath, sizeof(g_crashLogPath), "%s", p.c_str());
    std::string b = SafeDocumentsFile("outlast_boot.log");
    std::snprintf(g_bootLogPath, sizeof(g_bootLogPath), "%s", b.c_str());
    const char* hdr = "\n==== OutlastPort crash report ====\n";
    CrashAppendAsyncSafe(hdr, std::strlen(hdr));
    BootTrace("main: handlers installed");
    NSSetUncaughtExceptionHandler(&CrashExceptionHandler);
    signal(SIGABRT, &CrashSignalHandler);
    signal(SIGSEGV, &CrashSignalHandler);
    signal(SIGBUS, &CrashSignalHandler);
    signal(SIGFPE, &CrashSignalHandler);
}

static std::string SafeDocumentsPath() {
    try { return outlast::platform::GetDocumentsPath(); } catch (...) { return std::string("/var/mobile/Documents"); }
}
static std::string SafeDocumentsFile(const char* name) {
    try { return outlast::platform::GetDocumentsFilePath(name); }
    catch (...) { std::string d = SafeDocumentsPath(); return d + "/" + (name ? name : ""); }
}

static NSString* S(const std::string& s) { return [NSString stringWithUTF8String:s.c_str()]; }

@interface OutlastSettings : NSObject
@property (nonatomic, strong) NSString* gameFolder;
@property (nonatomic, assign) NSInteger maxDepth;
@property (nonatomic, assign) BOOL scanRootFallback;
@property (nonatomic, assign) BOOL autoScanOnLaunch;
@property (nonatomic, assign) BOOL verboseLogging;
+ (instancetype)load;
- (void)save;
@end

@implementation OutlastSettings
+ (instancetype)load {
    OutlastSettings* s = [OutlastSettings new];
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSString* folder = [d stringForKey:@"gameFolder"];
    s.gameFolder = folder.length ? folder : @"Outlast";
    NSInteger depth = [d objectForKey:@"maxDepth"] ? [d integerForKey:@"maxDepth"] : 5;
    if (depth < 1) depth = 1;
    if (depth > 12) depth = 12;
    s.maxDepth = depth;
    s.scanRootFallback = [d objectForKey:@"scanRootFallback"] ? [d boolForKey:@"scanRootFallback"] : YES;
    s.autoScanOnLaunch = [d objectForKey:@"autoScanOnLaunch"] ? [d boolForKey:@"autoScanOnLaunch"] : NO;
    s.verboseLogging = [d objectForKey:@"verboseLogging"] ? [d boolForKey:@"verboseLogging"] : YES;
    return s;
}
- (void)save {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    [d setObject:self.gameFolder ?: @"Outlast" forKey:@"gameFolder"];
    [d setInteger:self.maxDepth forKey:@"maxDepth"];
    [d setBool:self.scanRootFallback forKey:@"scanRootFallback"];
    [d setBool:self.autoScanOnLaunch forKey:@"autoScanOnLaunch"];
    [d setBool:self.verboseLogging forKey:@"verboseLogging"];
    [d synchronize];
}
@end

@interface OutlastViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, strong) OutlastSettings* settings;
@property (nonatomic, strong) UISegmentedControl* tabs;
@property (nonatomic, strong) UIView* scanView;
@property (nonatomic, strong) UIView* settingsView;
@property (nonatomic, strong) UIView* aboutView;
@property (nonatomic, strong) UIView* perfView;
@property (nonatomic, strong) MetalBenchmarkView* benchmarkView;
@property (nonatomic, strong) UILabel* perfStatsLabel;
@property (nonatomic, strong) UIButton* perfStartButton;
@property (nonatomic, strong) UISwitch* perfHighSwitch;
@property (nonatomic, assign) BOOL benchmarkRunning;
@property (nonatomic, strong) UITextView* logView;
@property (nonatomic, strong) UILabel* statusBadge;
@property (nonatomic, strong) UIButton* scanButton;
@property (nonatomic, strong) UITextField* folderField;
@property (nonatomic, strong) UISlider* depthSlider;
@property (nonatomic, strong) UILabel* depthLabel;
@property (nonatomic, strong) UISwitch* fallbackSwitch;
@property (nonatomic, strong) UISwitch* autoScanSwitch;
@property (nonatomic, strong) UISwitch* verboseSwitch;
@property (nonatomic, strong) UILabel* pathsLabel;
@property (nonatomic, assign) BOOL isScanning;
@property (nonatomic, assign) BOOL didAutoScan;
@end

@implementation OutlastViewController

+ (Class)layerClass { return [CALayer class]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    BootTrace("viewDidLoad: enter");
    @try {
        self.settings = [OutlastSettings load];
        BootTrace("viewDidLoad: settings loaded");
        self.view.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.05 alpha:1.0];
        [self buildUI];
        BootTrace("viewDidLoad: buildUI done");
        [self applySettingsToUI];
        [self showTab:0];
        [self appendLog:@"Outlast Port inspector (Phase 1). Scans PC Outlast files; does not run the game yet."];
        [self appendLog:[NSString stringWithFormat:@"Documents: %s", SafeDocumentsPath().c_str()]];
        [self updatePathsLabel];
        OL_LOGI("app", "UI loaded. docs=%s", SafeDocumentsPath().c_str());
        BootTrace("viewDidLoad: done");
    } @catch (NSException* ex) {
        OL_LOGE("app", "viewDidLoad exception: %s", ex.reason.UTF8String ? ex.reason.UTF8String : "unknown");
        BootTrace("viewDidLoad: NSException");
    } @catch (...) {
        BootTrace("viewDidLoad: C++ exception");
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    BootTrace("viewDidAppear: enter");
    if (self.didAutoScan) return;
    self.didAutoScan = YES;
    if (self.settings.autoScanOnLaunch) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self runScanTapped];
        });
    } else {
        [self appendLog:@"Ready. Place PC Outlast files in Documents/Outlast, then tap Run Scan."];
    }
}

- (void)buildUI {
    UILabel* title = [UILabel new];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.text = @"OUTLAST PORT";
    title.textColor = [UIColor colorWithRed:0.75 green:1.0 blue:0.78 alpha:1.0];
    title.font = [UIFont monospacedSystemFontOfSize:30 weight:UIFontWeightBold];
    title.textAlignment = NSTextAlignmentCenter;

    UILabel* subtitle = [UILabel new];
    subtitle.translatesAutoresizingMaskIntoConstraints = NO;
    subtitle.text = @"PC Inspector | iPadOS ARM64 | Metal shim";
    subtitle.textColor = [UIColor colorWithWhite:0.72 alpha:1.0];
    subtitle.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    subtitle.textAlignment = NSTextAlignmentCenter;

    self.statusBadge = [UILabel new];
    self.statusBadge.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusBadge.text = @"  IDLE  ";
    self.statusBadge.textColor = [UIColor blackColor];
    self.statusBadge.backgroundColor = [UIColor colorWithRed:0.7 green:0.9 blue:0.7 alpha:1.0];
    self.statusBadge.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightBold];
    self.statusBadge.layer.cornerRadius = 6;
    self.statusBadge.clipsToBounds = YES;
    self.statusBadge.textAlignment = NSTextAlignmentCenter;

    self.tabs = [[UISegmentedControl alloc] initWithItems:@[@"Scan", @"Settings", @"Perf", @"About"]];
    self.tabs.translatesAutoresizingMaskIntoConstraints = NO;
    self.tabs.selectedSegmentIndex = 0;
    [self.tabs addTarget:self action:@selector(tabChanged:) forControlEvents:UIControlEventValueChanged];

    self.scanView = [self buildScanView];
    self.settingsView = [self buildSettingsView];
    self.perfView = [self buildPerfView];
    self.aboutView = [self buildAboutView];

    [self.view addSubview:title];
    [self.view addSubview:subtitle];
    [self.view addSubview:self.statusBadge];
    [self.view addSubview:self.tabs];
    [self.view addSubview:self.scanView];
    [self.view addSubview:self.settingsView];
    [self.view addSubview:self.perfView];
    [self.view addSubview:self.aboutView];

    UILayoutGuide* safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:safe.topAnchor constant:10],
        [title.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [title.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],

        [subtitle.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
        [subtitle.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [subtitle.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],

        [self.statusBadge.topAnchor constraintEqualToAnchor:subtitle.bottomAnchor constant:8],
        [self.statusBadge.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.statusBadge.heightAnchor constraintEqualToConstant:24],
        [self.statusBadge.widthAnchor constraintGreaterThanOrEqualToConstant:90],

        [self.tabs.topAnchor constraintEqualToAnchor:self.statusBadge.bottomAnchor constant:10],
        [self.tabs.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [self.tabs.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],

        [self.scanView.topAnchor constraintEqualToAnchor:self.tabs.bottomAnchor constant:10],
        [self.scanView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:12],
        [self.scanView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-12],
        [self.scanView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-10],

        [self.settingsView.topAnchor constraintEqualToAnchor:self.scanView.topAnchor],
        [self.settingsView.leadingAnchor constraintEqualToAnchor:self.scanView.leadingAnchor],
        [self.settingsView.trailingAnchor constraintEqualToAnchor:self.scanView.trailingAnchor],
        [self.settingsView.bottomAnchor constraintEqualToAnchor:self.scanView.bottomAnchor],

        [self.perfView.topAnchor constraintEqualToAnchor:self.scanView.topAnchor],
        [self.perfView.leadingAnchor constraintEqualToAnchor:self.scanView.leadingAnchor],
        [self.perfView.trailingAnchor constraintEqualToAnchor:self.scanView.trailingAnchor],
        [self.perfView.bottomAnchor constraintEqualToAnchor:self.scanView.bottomAnchor],

        [self.aboutView.topAnchor constraintEqualToAnchor:self.scanView.topAnchor],
        [self.aboutView.leadingAnchor constraintEqualToAnchor:self.scanView.leadingAnchor],
        [self.aboutView.trailingAnchor constraintEqualToAnchor:self.scanView.trailingAnchor],
        [self.aboutView.bottomAnchor constraintEqualToAnchor:self.scanView.bottomAnchor],
    ]];
}

- (UIView*)buildScanView {
    UIView* v = [UIView new];
    v.translatesAutoresizingMaskIntoConstraints = NO;

    self.scanButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.scanButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.scanButton setTitle:@"Run Scan" forState:UIControlStateNormal];
    self.scanButton.titleLabel.font = [UIFont boldSystemFontOfSize:17];
    [self.scanButton setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    self.scanButton.backgroundColor = [UIColor colorWithRed:0.62 green:0.95 blue:0.66 alpha:1.0];
    self.scanButton.layer.cornerRadius = 10;
    [self.scanButton addTarget:self action:@selector(runScanTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton* clearBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    clearBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [clearBtn setTitle:@"Clear Log" forState:UIControlStateNormal];
    clearBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [clearBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    clearBtn.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
    clearBtn.layer.cornerRadius = 10;
    [clearBtn addTarget:self action:@selector(clearLogTapped) forControlEvents:UIControlEventTouchUpInside];

    UIButton* copyBtn = [UIButton buttonWithType:UIButtonTypeSystem];
    copyBtn.translatesAutoresizingMaskIntoConstraints = NO;
    [copyBtn setTitle:@"Copy Paths" forState:UIControlStateNormal];
    copyBtn.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [copyBtn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    copyBtn.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
    copyBtn.layer.cornerRadius = 10;
    [copyBtn addTarget:self action:@selector(copyPathsTapped) forControlEvents:UIControlEventTouchUpInside];

    self.pathsLabel = [UILabel new];
    self.pathsLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.pathsLabel.textColor = [UIColor colorWithWhite:0.8 alpha:1.0];
    self.pathsLabel.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.pathsLabel.numberOfLines = 0;

    self.logView = [UITextView new];
    self.logView.translatesAutoresizingMaskIntoConstraints = NO;
    self.logView.editable = NO;
    self.logView.selectable = YES;
    self.logView.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];
    self.logView.textColor = [UIColor colorWithRed:0.80 green:0.95 blue:0.82 alpha:1.0];
    self.logView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    self.logView.layer.cornerRadius = 10;
    self.logView.text = @"";

    [v addSubview:self.scanButton];
    [v addSubview:copyBtn];
    [v addSubview:clearBtn];
    [v addSubview:self.pathsLabel];
    [v addSubview:self.logView];

    [NSLayoutConstraint activateConstraints:@[
        [self.scanButton.topAnchor constraintEqualToAnchor:v.topAnchor],
        [self.scanButton.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [self.scanButton.heightAnchor constraintEqualToConstant:44],
        [self.scanButton.widthAnchor constraintEqualToAnchor:v.widthAnchor multiplier:0.38],

        [copyBtn.topAnchor constraintEqualToAnchor:v.topAnchor],
        [copyBtn.leadingAnchor constraintEqualToAnchor:self.scanButton.trailingAnchor constant:8],
        [copyBtn.heightAnchor constraintEqualToConstant:44],
        [copyBtn.widthAnchor constraintEqualToAnchor:v.widthAnchor multiplier:0.28],

        [clearBtn.topAnchor constraintEqualToAnchor:v.topAnchor],
        [clearBtn.leadingAnchor constraintEqualToAnchor:copyBtn.trailingAnchor constant:8],
        [clearBtn.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [clearBtn.heightAnchor constraintEqualToConstant:44],

        [self.pathsLabel.topAnchor constraintEqualToAnchor:self.scanButton.bottomAnchor constant:8],
        [self.pathsLabel.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:2],
        [self.pathsLabel.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-2],

        [self.logView.topAnchor constraintEqualToAnchor:self.pathsLabel.bottomAnchor constant:8],
        [self.logView.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [self.logView.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [self.logView.bottomAnchor constraintEqualToAnchor:v.bottomAnchor],
    ]];
    return v;
}

- (UIView*)buildSettingsView {
    UIView* v = [UIView new];
    v.translatesAutoresizingMaskIntoConstraints = NO;

    UIScrollView* scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [v addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:v.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:v.bottomAnchor],
    ]];

    UIStackView* stack = [UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:8],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:4],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-4],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-20],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-8],
    ]];

    UILabel* hint = [self label:@"Place PC Outlast files in Documents/Outlast (or Documents root). Inspector reads PE imports and UE3 asset sizes." size:13 color:[UIColor colorWithWhite:0.82 alpha:1.0]];
    hint.numberOfLines = 0;
    [stack addArrangedSubview:hint];

    // Game folder card
    UIView* folderBox = [UIView new];
    self.folderField = [UITextField new];
    self.folderField.translatesAutoresizingMaskIntoConstraints = NO;
    self.folderField.placeholder = @"Outlast";
    self.folderField.textColor = [UIColor whiteColor];
    self.folderField.backgroundColor = [UIColor colorWithWhite:0.16 alpha:1.0];
    self.folderField.layer.cornerRadius = 8;
    self.folderField.leftView = [[UIView alloc] initWithFrame:CGRectMake(0,0,10,10)];
    self.folderField.leftViewMode = UITextFieldViewModeAlways;
    self.folderField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.folderField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.folderField.delegate = self;
    self.folderField.returnKeyType = UIReturnKeyDone;
    UILabel* folderSub = [self label:@"Default: Outlast (Documents/Outlast). Leave empty to scan Documents root." size:12 color:[UIColor colorWithWhite:0.68 alpha:1.0]];
    folderSub.numberOfLines = 0;
    UIStackView* folderStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.folderField, folderSub]];
    folderStack.axis = UILayoutConstraintAxisVertical; folderStack.spacing = 8;
    folderStack.translatesAutoresizingMaskIntoConstraints = NO;
    [folderBox addSubview:folderStack];
    [NSLayoutConstraint activateConstraints:@[
        [self.folderField.heightAnchor constraintEqualToConstant:42],
        [folderStack.topAnchor constraintEqualToAnchor:folderBox.topAnchor],
        [folderStack.leadingAnchor constraintEqualToAnchor:folderBox.leadingAnchor],
        [folderStack.trailingAnchor constraintEqualToAnchor:folderBox.trailingAnchor],
        [folderStack.bottomAnchor constraintEqualToAnchor:folderBox.bottomAnchor],
    ]];
    [stack addArrangedSubview:[self cardWithTitle:@"Game Folder (inside Documents)" body:folderBox]];

    // Depth card
    UIView* depthBox = [UIView new];
    self.depthLabel = [self label:@"Depth: 5" size:13 color:[UIColor whiteColor]];
    self.depthSlider = [UISlider new];
    self.depthSlider.minimumValue = 1;
    self.depthSlider.maximumValue = 12;
    self.depthSlider.continuous = YES;
    [self.depthSlider addTarget:self action:@selector(depthChanged:) forControlEvents:UIControlEventValueChanged];
    UILabel* depthSub = [self label:@"How deep to walk folders (higher = slower). 5 is enough for Outlast." size:12 color:[UIColor colorWithWhite:0.68 alpha:1.0]];
    depthSub.numberOfLines = 0;
    UIStackView* depthStack = [[UIStackView alloc] initWithArrangedSubviews:@[self.depthLabel, self.depthSlider, depthSub]];
    depthStack.axis = UILayoutConstraintAxisVertical; depthStack.spacing = 8; depthStack.translatesAutoresizingMaskIntoConstraints = NO;
    [depthBox addSubview:depthStack];
    [NSLayoutConstraint activateConstraints:@[
        [depthStack.topAnchor constraintEqualToAnchor:depthBox.topAnchor],[depthStack.leadingAnchor constraintEqualToAnchor:depthBox.leadingAnchor],
        [depthStack.trailingAnchor constraintEqualToAnchor:depthBox.trailingAnchor],[depthStack.bottomAnchor constraintEqualToAnchor:depthBox.bottomAnchor],
    ]];
    [stack addArrangedSubview:[self cardWithTitle:@"Scan Depth" body:depthBox]];

    // Behavior card
    UIView* behaviorBox = [UIView new];
    self.fallbackSwitch = [UISwitch new];
    self.autoScanSwitch = [UISwitch new];
    self.verboseSwitch = [UISwitch new];
    UIStackView* r1 = [self switchRow:@"Scan Documents root if folder empty" sw:self.fallbackSwitch];
    UIStackView* r2 = [self switchRow:@"Auto-scan on launch" sw:self.autoScanSwitch];
    UIStackView* r3 = [self switchRow:@"Verbose logging" sw:self.verboseSwitch];
    UIStackView* behaviorStack = [[UIStackView alloc] initWithArrangedSubviews:@[r1,r2,r3]];
    behaviorStack.axis = UILayoutConstraintAxisVertical; behaviorStack.spacing = 10; behaviorStack.translatesAutoresizingMaskIntoConstraints = NO;
    [behaviorBox addSubview:behaviorStack];
    [NSLayoutConstraint activateConstraints:@[
        [behaviorStack.topAnchor constraintEqualToAnchor:behaviorBox.topAnchor],[behaviorStack.leadingAnchor constraintEqualToAnchor:behaviorBox.leadingAnchor],
        [behaviorStack.trailingAnchor constraintEqualToAnchor:behaviorBox.trailingAnchor],[behaviorStack.bottomAnchor constraintEqualToAnchor:behaviorBox.bottomAnchor],
    ]];
    [stack addArrangedSubview:[self cardWithTitle:@"Behavior" body:behaviorBox]];

    UIButton* save = [UIButton buttonWithType:UIButtonTypeSystem];
    [save setTitle:@"Save Settings" forState:UIControlStateNormal];
    save.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [save setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    save.backgroundColor = [UIColor colorWithRed:0.62 green:0.95 blue:0.66 alpha:1.0];
    save.layer.cornerRadius = 10;
    save.translatesAutoresizingMaskIntoConstraints = NO;
    [save.heightAnchor constraintEqualToConstant:44].active = YES;
    [save addTarget:self action:@selector(saveSettingsTapped) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:save];

    UIButton* reset = [UIButton buttonWithType:UIButtonTypeSystem];
    [reset setTitle:@"Reset Defaults" forState:UIControlStateNormal];
    reset.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    [reset setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    reset.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1.0];
    reset.layer.cornerRadius = 10;
    reset.translatesAutoresizingMaskIntoConstraints = NO;
    [reset.heightAnchor constraintEqualToConstant:42].active = YES;
    [reset addTarget:self action:@selector(resetSettingsTapped) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:reset];

    return v;
}

- (UIView*)buildPerfView {
    UIView* v = [UIView new];
    v.translatesAutoresizingMaskIntoConstraints = NO;

    self.perfStartButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.perfStartButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.perfStartButton setTitle:@"Start 720p30 Test" forState:UIControlStateNormal];
    [self.perfStartButton setTitleColor:[UIColor blackColor] forState:UIControlStateNormal];
    self.perfStartButton.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    self.perfStartButton.backgroundColor = [UIColor colorWithRed:0.62 green:0.95 blue:0.66 alpha:1.0];
    self.perfStartButton.layer.cornerRadius = 10;
    [self.perfStartButton addTarget:self action:@selector(toggleBenchmarkTapped) forControlEvents:UIControlEventTouchUpInside];

    UISwitch* highSwitch = [UISwitch new];
    self.perfHighSwitch = highSwitch;
    [highSwitch addTarget:self action:@selector(highQualityChanged:) forControlEvents:UIControlEventValueChanged];
    UILabel* highLabel = [self label:@"Allow >720p (up to 1080p) when fast" size:12 color:[UIColor colorWithWhite:0.75 alpha:1.0]];
    UIStackView* highRow = [[UIStackView alloc] initWithArrangedSubviews:@[highLabel, highSwitch]];
    highRow.axis = UILayoutConstraintAxisHorizontal;
    highRow.alignment = UIStackViewAlignmentCenter;
    highRow.spacing = 8;
    highRow.translatesAutoresizingMaskIntoConstraints = NO;

    self.perfStatsLabel = [self label:@"Target: 1280x720 @ 30 fps\nTap Start to measure on this device." size:12 color:[UIColor colorWithWhite:0.85 alpha:1.0]];
    self.perfStatsLabel.numberOfLines = 0;
    self.perfStatsLabel.translatesAutoresizingMaskIntoConstraints = NO;

    self.benchmarkView = [[MetalBenchmarkView alloc] initWithFrame:CGRectZero];
    self.benchmarkView.translatesAutoresizingMaskIntoConstraints = NO;
    self.benchmarkView.layer.cornerRadius = 10;
    self.benchmarkView.clipsToBounds = YES;
    __weak OutlastViewController* weakSelf = self;
    self.benchmarkView.onStats = ^(NSString* summary) {
        weakSelf.perfStatsLabel.text = [NSString stringWithFormat:@"Target: 1280x720 @ 30 fps\n%@", summary];
    };

    [v addSubview:self.perfStartButton];
    [v addSubview:highRow];
    [v addSubview:self.perfStatsLabel];
    [v addSubview:self.benchmarkView];

    [NSLayoutConstraint activateConstraints:@[
        [self.perfStartButton.topAnchor constraintEqualToAnchor:v.topAnchor],
        [self.perfStartButton.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [self.perfStartButton.heightAnchor constraintEqualToConstant:44],
        [self.perfStartButton.widthAnchor constraintEqualToAnchor:v.widthAnchor multiplier:0.48],

        [highRow.topAnchor constraintEqualToAnchor:v.topAnchor constant:4],
        [highRow.leadingAnchor constraintEqualToAnchor:self.perfStartButton.trailingAnchor constant:10],
        [highRow.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [highRow.heightAnchor constraintEqualToConstant:44],

        [self.perfStatsLabel.topAnchor constraintEqualToAnchor:self.perfStartButton.bottomAnchor constant:8],
        [self.perfStatsLabel.leadingAnchor constraintEqualToAnchor:v.leadingAnchor constant:2],
        [self.perfStatsLabel.trailingAnchor constraintEqualToAnchor:v.trailingAnchor constant:-2],

        [self.benchmarkView.topAnchor constraintEqualToAnchor:self.perfStatsLabel.bottomAnchor constant:8],
        [self.benchmarkView.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [self.benchmarkView.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [self.benchmarkView.bottomAnchor constraintEqualToAnchor:v.bottomAnchor],
        [self.benchmarkView.heightAnchor constraintGreaterThanOrEqualToConstant:180],
    ]];
    return v;
}

- (void)toggleBenchmarkTapped {
    self.benchmarkRunning = !self.benchmarkRunning;
    if (self.benchmarkRunning) {
        try { outlast::graphics::MetalShim::Instance().Initialize(); } catch (...) {}
        [self.perfStartButton setTitle:@"Stop Test" forState:UIControlStateNormal];
        [self.perfStartButton setBackgroundColor:[UIColor colorWithRed:1.0 green:0.65 blue:0.60 alpha:1.0]];
        [self.benchmarkView startBenchmark];
        [self appendLog:@"720p30 benchmark started."];
    } else {
        [self.perfStartButton setTitle:@"Start 720p30 Test" forState:UIControlStateNormal];
        [self.perfStartButton setBackgroundColor:[UIColor colorWithRed:0.62 green:0.95 blue:0.66 alpha:1.0]];
        [self.benchmarkView stopBenchmark];
        [self appendLog:@"720p30 benchmark stopped."];
    }
}

- (void)highQualityChanged:(UISwitch*)sw {
    [self.benchmarkView setHighQualityMode:sw.on];
    [self appendLog:sw.on ? @"High quality mode: up to 1080p when fast." : @"Balanced mode: 720p @ 30 fps."];
}

- (UIView*)buildAboutView {
    UIView* v = [UIView new];
    v.translatesAutoresizingMaskIntoConstraints = NO;
    UITextView* tv = [UITextView new];
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.editable = NO;
    tv.selectable = YES;
    tv.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1.0];
    tv.textColor = [UIColor colorWithWhite:0.9 alpha:1.0];
    tv.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    tv.layer.cornerRadius = 10;
    tv.text =
    @"Outlast Port (Inspector / Wrapper) - Phase 1\n"
     "Version: 0.2.0\n"
     "Target: iPadOS ARM64 (A13 / iPad 9), Metal shim\n\n"
     "What this app does now:\n"
     "- Scans PC Outlast files you place in Documents\n"
     "- Reads PE headers / DLL imports (OLGame.exe)\n"
     "- Lists UE3 assets (UPK/PAK/TFC) and sizes\n"
     "- Writes outlast_port.log + outlast_inspector_report.txt\n\n"
     "Important:\n"
     "- This build does NOT run Outlast. OLGame.exe is x86/x64 Win32/DirectX\n"
     "  and cannot execute natively on ARM64 iPad.\n"
     "- iOS does not allow x86->ARM JIT for sideloaded apps.\n\n"
     "Planned native path (needs source/reimplementation):\n"
     "1) Map DLL imports to iOS shims\n"
     "2) Native ARM64 UE3 asset loader/runtime (CookedPCConsole)\n"
     "3) D3D9->Metal, XInput->GCController, XAudio->AVAudio\n"
     "4) Strict memory budget (<1.81GB) with texture streaming\n\n"
     "Device limits:\n"
     "- iPad 9: 3GB RAM, ~1.81GB usable per app\n"
     "- Only lightweight inspection + shim scaffolding fits today\n\n"
     "Where to put files:\n"
     "Files > On My iPad > OutlastPort > Outlast/\n"
     "  Binaries/Win64/OLGame.exe + DLLs\n"
     "  OLGame/CookedPCConsole/*.upk *.tfc\n"
     "Tap Run Scan after copying files.";
    [v addSubview:tv];
    [NSLayoutConstraint activateConstraints:@[
        [tv.topAnchor constraintEqualToAnchor:v.topAnchor],
        [tv.leadingAnchor constraintEqualToAnchor:v.leadingAnchor],
        [tv.trailingAnchor constraintEqualToAnchor:v.trailingAnchor],
        [tv.bottomAnchor constraintEqualToAnchor:v.bottomAnchor],
    ]];
    return v;
}

- (UIView*)cardWithTitle:(NSString*)title body:(UIView*)body {
    UIView* card = [UIView new];
    card.backgroundColor = [UIColor colorWithWhite:0.10 alpha:1.0];
    card.layer.cornerRadius = 10;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel* t = [self label:title size:14 color:[UIColor colorWithRed:0.75 green:1.0 blue:0.78 alpha:1.0]];
    t.font = [UIFont boldSystemFontOfSize:14];
    body.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:t];
    [card addSubview:body];
    [NSLayoutConstraint activateConstraints:@[
        [t.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
        [t.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [t.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [body.topAnchor constraintEqualToAnchor:t.bottomAnchor constant:10],
        [body.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
        [body.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
        [body.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
    ]];
    return card;
}

- (UIStackView*)switchRow:(NSString*)text sw:(UISwitch*)sw {
    UILabel* l = [self label:text size:13 color:[UIColor whiteColor]];
    l.numberOfLines = 0;
    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[l, sw]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 10;
    return row;
}

- (UILabel*)label:(NSString*)text size:(CGFloat)size color:(UIColor*)color {
    UILabel* l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:size];
    l.textColor = color;
    l.numberOfLines = 0;
    l.translatesAutoresizingMaskIntoConstraints = NO;
    return l;
}

- (void)applySettingsToUI {
    self.folderField.text = self.settings.gameFolder;
    self.depthSlider.value = (float)self.settings.maxDepth;
    self.depthLabel.text = [NSString stringWithFormat:@"Depth: %ld", (long)self.settings.maxDepth];
    self.fallbackSwitch.on = self.settings.scanRootFallback;
    self.autoScanSwitch.on = self.settings.autoScanOnLaunch;
    self.verboseSwitch.on = self.settings.verboseLogging;
    [self updatePathsLabel];
}

- (void)pullSettingsFromUI {
    NSString* folder = [self.folderField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    self.settings.gameFolder = folder.length ? folder : @"Outlast";
    self.settings.maxDepth = (NSInteger)lroundf(self.depthSlider.value);
    self.settings.scanRootFallback = self.fallbackSwitch.on;
    self.settings.autoScanOnLaunch = self.autoScanSwitch.on;
    self.settings.verboseLogging = self.verboseSwitch.on;
}

- (void)updatePathsLabel {
    std::string docs = SafeDocumentsPath();
    std::string folder = std::string([self.settings.gameFolder UTF8String] ?: "Outlast");
    std::string scan = SafeDocumentsFile(folder.c_str());
    std::string logp = SafeDocumentsFile("outlast_port.log");
    std::string rep = SafeDocumentsFile("outlast_inspector_report.txt");
    self.pathsLabel.text = [NSString stringWithFormat:@"Scan: %s\nLog: %s\nReport: %s", scan.c_str(), logp.c_str(), rep.c_str()];
}

- (void)tabChanged:(UISegmentedControl*)seg { [self showTab:seg.selectedSegmentIndex]; }
- (void)showTab:(NSInteger)idx {
    self.scanView.hidden = idx != 0;
    self.settingsView.hidden = idx != 1;
    self.perfView.hidden = idx != 2;
    self.aboutView.hidden = idx != 3;
    if (idx != 2 && self.benchmarkRunning) [self toggleBenchmarkTapped];
}

- (void)handleMemoryWarning {
    [self.benchmarkView handleMemoryWarning];
    [self appendLog:@"Memory warning: lowered render scale."];
}

- (void)depthChanged:(UISlider*)slider {
    NSInteger v = (NSInteger)lroundf(slider.value);
    self.depthLabel.text = [NSString stringWithFormat:@"Depth: %ld", (long)v];
}

- (BOOL)textFieldShouldReturn:(UITextField*)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)saveSettingsTapped {
    [self.folderField resignFirstResponder];
    [self pullSettingsFromUI];
    [self.settings save];
    [self updatePathsLabel];
    [self appendLog:@"Settings saved."];
    [self setBadge:@"SAVED" color:[UIColor colorWithRed:0.75 green:0.9 blue:1.0 alpha:1.0]];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self.isScanning) [self setBadge:@"IDLE" color:[UIColor colorWithRed:0.7 green:0.9 blue:0.7 alpha:1.0]];
    });
}

- (void)resetSettingsTapped {
    self.settings = [OutlastSettings new];
    self.settings.gameFolder = @"Outlast";
    self.settings.maxDepth = 5;
    self.settings.scanRootFallback = YES;
    self.settings.autoScanOnLaunch = YES;
    self.settings.verboseLogging = YES;
    [self.settings save];
    [self applySettingsToUI];
    [self appendLog:@"Settings reset to defaults."];
}

- (void)copyPathsTapped {
    [self updatePathsLabel];
    UIPasteboard.generalPasteboard.string = self.pathsLabel.text ?: @"";
    [self appendLog:@"Paths copied to clipboard."];
}

- (void)clearLogTapped {
    self.logView.text = @"";
    [self appendLog:@"Log cleared."];
}

- (void)setBadge:(NSString*)text color:(UIColor*)color {
    void (^b)(void) = ^{ self.statusBadge.text = [NSString stringWithFormat:@"  %@  ", text]; self.statusBadge.backgroundColor = color; };
    if ([NSThread isMainThread]) b(); else dispatch_async(dispatch_get_main_queue(), b);
}

- (void)appendLog:(NSString*)line {
    if (!line) return;
    void (^b)(void) = ^{
        NSDateFormatter* f = [NSDateFormatter new];
        [f setDateFormat:@"HH:mm:ss"];
        NSString* ts = [f stringFromDate:[NSDate date]];
        NSString* cur = self.logView.text ?: @"";
        self.logView.text = [cur stringByAppendingFormat:@"%@[%@] %@\n", cur.length ? @"" : @"", ts, line];
        NSRange r = NSMakeRange(self.logView.text.length > 0 ? self.logView.text.length - 1 : 0, 1);
        [self.logView scrollRangeToVisible:r];
    };
    if ([NSThread isMainThread]) b(); else dispatch_async(dispatch_get_main_queue(), b);
}

- (void)runScanTapped {
    if (self.isScanning) {
        [self appendLog:@"A scan is already running..."];
        return;
    }
    [self.folderField resignFirstResponder];
    [self pullSettingsFromUI];
    [self.settings save];
    [self updatePathsLabel];

    self.isScanning = YES;
    self.scanButton.enabled = NO;
    self.scanButton.alpha = 0.5;
    [self setBadge:@"SCANNING" color:[UIColor colorWithRed:1.0 green:0.9 blue:0.55 alpha:1.0]];
    [self appendLog:@"=== Starting scan ==="];
    [self appendLog:[NSString stringWithFormat:@"Folder: %@ | depth=%ld | fallback=%@",
                     self.settings.gameFolder, (long)self.settings.maxDepth, self.settings.scanRootFallback ? @"YES" : @"NO"]];

    OutlastSettings* snapshot = [OutlastSettings new];
    snapshot.gameFolder = self.settings.gameFolder;
    snapshot.maxDepth = self.settings.maxDepth;
    snapshot.scanRootFallback = self.settings.scanRootFallback;
    snapshot.verboseLogging = self.settings.verboseLogging;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self runScanWithSettings:snapshot];
    });
}

- (void)runScanWithSettings:(OutlastSettings*)cfg {
    @try {
        std::string docs = SafeDocumentsPath();
        std::string logPath = SafeDocumentsFile("outlast_port.log");
        std::string reportPath = SafeDocumentsFile("outlast_inspector_report.txt");

        try { outlast::platform::EnsureDirectory(docs); } catch (...) {}
        try { outlast::Logger::Init(logPath.c_str()); } catch (...) {}

        OL_LOGI("app", "=== Manual scan requested ===");
        OL_LOGI("app", "Documents: %s", docs.c_str());
        OL_LOGI("app", "Folder: %s depth=%ld fallback=%d verbose=%d",
                [cfg.gameFolder UTF8String], (long)cfg.maxDepth, cfg.scanRootFallback ? 1 : 0, cfg.verboseLogging ? 1 : 0);

        [self appendLog:[NSString stringWithFormat:@"Documents: %s", docs.c_str()]];

        outlast::loader::InspectorOptions opt;
        opt.gameSubdir = std::string(cfg.gameFolder.UTF8String ? cfg.gameFolder.UTF8String : "Outlast");
        opt.maxDepth = (int)cfg.maxDepth;
        opt.scanDocumentsRootFallback = cfg.scanRootFallback;

        int rc = 1;
        try {
            rc = outlast::loader::RunInspector(docs, opt);
        } catch (const std::exception& e) {
            OL_LOGE("app", "RunInspector exception: %s", e.what());
            [self appendLog:[NSString stringWithFormat:@"Inspector exception: %s", e.what()]];
            rc = 2;
        } catch (...) {
            OL_LOGE("app", "RunInspector unknown exception");
            [self appendLog:@"Inspector exception: unknown"];
            rc = 2;
        }

        if (rc != 0 && cfg.scanRootFallback && !opt.gameSubdir.empty()) {
            [self appendLog:@"Primary folder empty. Falling back to Documents root scan..."];
            outlast::loader::InspectorOptions rootOpt = opt;
            rootOpt.gameSubdir = "";
            try { rc = outlast::loader::RunInspector(docs, rootOpt); } catch (...) { OL_LOGE("app", "Root fallback scan failed"); }
        }

        // Init subsystems once (safe).
        [self initSubsystemsIfNeeded];

        NSString* result = (rc == 0)
            ? @"Scan complete. See the report and log in Documents."
            : @"No game files found. Put PC Outlast files in Documents/Outlast and scan again.";
        [self appendLog:result];
        [self appendLog:[NSString stringWithFormat:@"Log: %s", logPath.c_str()]];
        [self appendLog:[NSString stringWithFormat:@"Report: %s", reportPath.c_str()]];
        [self appendLog:@"Send outlast_port.log and outlast_inspector_report.txt to continue Phase 2."];

        dispatch_async(dispatch_get_main_queue(), ^{
            self.isScanning = NO;
            self.scanButton.enabled = YES;
            self.scanButton.alpha = 1.0;
            if (rc == 0) [self setBadge:@"DONE" color:[UIColor colorWithRed:0.62 green:0.95 blue:0.66 alpha:1.0]];
            else [self setBadge:@"NO FILES" color:[UIColor colorWithRed:1.0 green:0.75 blue:0.55 alpha:1.0]];
        });
        OL_LOGI("app", "Scan finished rc=%d", rc);
    } @catch (NSException* ex) {
        OL_LOGE("app", "Scan NSException: %s", ex.reason.UTF8String ? ex.reason.UTF8String : "unknown");
        [self appendLog:[NSString stringWithFormat:@"Fatal NSException: %@", ex.reason ?: @"unknown"]];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.isScanning = NO; self.scanButton.enabled = YES; self.scanButton.alpha = 1.0;
            [self setBadge:@"ERROR" color:[UIColor colorWithRed:1.0 green:0.55 blue:0.55 alpha:1.0]];
        });
    }
}

- (void)initSubsystemsIfNeeded {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        @try {
            bool metalOk = outlast::graphics::MetalShim::Instance().Initialize();
            OL_LOGI("app", "Metal init: %s", metalOk ? "ok" : "failed/stub");
            [self appendLog: metalOk ? @"Metal: initialized." : @"Metal: unavailable (stub)."];
        } @catch (...) { OL_LOGE("app", "Metal init exception"); [self appendLog:@"Metal: exception."]; }
        @try { outlast::platform::AudioSystem::Instance().Initialize(); [self appendLog:@"Audio: initialized (stub)."]; } @catch (...) { OL_LOGE("app", "Audio init exception"); }
        @try { outlast::platform::InputSystem::Instance().Initialize(); [self appendLog:@"Input: initialized."]; } @catch (...) { OL_LOGE("app", "Input init exception"); }
    });
}

@end

@interface OutlastAppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation OutlastAppDelegate
+ (void)load { BootTrace("OutlastAppDelegate: +load"); }
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application; (void)launchOptions;
    @try {
        std::string docs = SafeDocumentsPath();
        BootTrace("didFinishLaunching: enter");
#if defined(OUTLAST_MINIMAL_LAUNCH)
        self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
        UIViewController* vc = [UIViewController new];
        vc.view.backgroundColor = [UIColor blackColor];
        UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(30, 100, 300, 60)];
        l.textColor = [UIColor whiteColor];
        l.text = @"DIAG OK";
        [vc.view addSubview:l];
        self.window.rootViewController = vc;
        [self.window makeKeyAndVisible];
        BootTrace("didFinishLaunching: DIAG OK");
        return YES;
#else
        try { outlast::platform::EnsureDirectory(docs); } catch (...) {}
        try { outlast::Logger::Init(SafeDocumentsFile("outlast_port.log").c_str()); } catch (...) {}
        OL_LOGI("app", "Outlast iOS wrapper (Phase 1 UI) launching. docs=%s", docs.c_str());
        BootTrace("didFinishLaunching: logger ready");

        self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
        BootTrace("didFinishLaunching: window created");
        OutlastViewController* vc = [OutlastViewController new];
        BootTrace("didFinishLaunching: VC created");
        UINavigationController* nav = [[UINavigationController alloc] initWithRootViewController:vc];
        nav.navigationBarHidden = YES;
        self.window.rootViewController = nav;
        self.window.backgroundColor = [UIColor blackColor];
        [self.window makeKeyAndVisible];
        BootTrace("didFinishLaunching: visible");
        return YES;
#endif
    } @catch (NSException* ex) {
        NSLog(@"Launch exception: %@", ex);
        BootTrace("didFinishLaunching: NSException");
        self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
        UIViewController* vc = [UIViewController new];
        vc.view.backgroundColor = [UIColor blackColor];
        CGRect b = vc.view.bounds;
        UILabel* l = [[UILabel alloc] initWithFrame:CGRectMake(b.origin.x + 20, b.origin.y + 80, b.size.width - 40, b.size.height - 160)];
        l.numberOfLines = 0; l.textColor = [UIColor whiteColor];
        l.text = [NSString stringWithFormat:@"Launch error:\n%@", ex.reason ?: @"unknown"];
        [vc.view addSubview:l];
        self.window.rootViewController = vc; [self.window makeKeyAndVisible];
        return YES;
    } @catch (...) {
        BootTrace("didFinishLaunching: C++ exception");
        return YES;
    }
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)application {
    (void)application;
    @try {
        const auto& s = outlast::graphics::MetalShim::Instance().GetMemoryStats();
        OL_LOGE("app", "MEMORY WARNING tracked=%llu peak=%llu failures=%u",
                (unsigned long long)(s.textureBytesUsed+s.meshBytesUsed+s.renderTargetBytesUsed+s.miscBytesUsed),
                (unsigned long long)s.peakBytesUsed, s.allocationFailures);
    } @catch (...) {}
    @try {
        UINavigationController* nav = (UINavigationController*)self.window.rootViewController;
        id top = nav.topViewController;
        if ([top respondsToSelector:@selector(handleMemoryWarning)]) {
            [top performSelector:@selector(handleMemoryWarning)];
        }
    } @catch (...) {}
}

- (void)applicationWillTerminate:(UIApplication *)application {
    (void)application;
    @try { OL_LOGI("app", "Terminate"); outlast::Logger::Shutdown(); } @catch (...) {}
}
@end

static void RecordFatalException(const char* tag, NSException* ex) {
    const char* safeTag = tag ? tag : "EXCEPTION";
    NSString* details = [NSString stringWithFormat:@"%s: %@ | %@\n%@\n",
                         safeTag,
                         ex.name ?: @"unknown",
                         ex.reason ?: @"unknown",
                         [ex.callStackSymbols componentsJoinedByString:@"\n"] ?: @""];
    const char* utf8 = [details UTF8String];
    if (utf8) CrashAppendAsyncSafe(utf8, strlen(utf8));
    BootTrace("FATAL: exception recorded");
    NSLog(@"%@", details);
}

int main(int argc, char * argv[]) {
    @autoreleasepool {
        InstallCrashHandlers();
        BootTrace("main: before UIApplicationMain");
        @try {
            int rc = UIApplicationMain(argc, argv, nil, NSStringFromClass([OutlastAppDelegate class]));
            BootTrace("main: UIApplicationMain returned");
            return rc;
        }
        @catch (NSException* ex) {
            RecordFatalException("MAIN NSException", ex);
            return 1;
        }
        @catch (...) {
            CrashAppendAsyncSafe("MAIN C++ exception\n", strlen("MAIN C++ exception\n"));
            BootTrace("FATAL: C++ exception");
            return 1;
        }
    }
}
