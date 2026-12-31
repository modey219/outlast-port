#pragma once

#import <UIKit/UIKit.h>

// Self-contained Metal performance harness used to measure the 720p @ 30 fps
// target profile on the device (and to exercise the Metal render path).
@interface MetalBenchmarkView : UIView

// Start/stop the paced render loop.
- (void)startBenchmark;
- (void)stopBenchmark;

// NO = 1280x720 @ 30 fps battery profile (default).
// YES = allow dynamic scaling up to 1920x1080 when p95 frame time has headroom.
- (void)setHighQualityMode:(BOOL)enabled;

// Forward UIApplication memory warnings to lower internal resolution immediately.
- (void)handleMemoryWarning;

// Called roughly twice per second with a human-readable stats summary.
@property (nonatomic, copy, nullable) void (^onStats)(NSString* _Nonnull summary);

@end
