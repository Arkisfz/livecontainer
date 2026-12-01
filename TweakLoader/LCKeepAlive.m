//
//  LCKeepAlive.m
//  TweakLoader
//
//  Conservative background keep-alive for guest apps, written from
//  scratch for this build. It does exactly one thing: when the guest
//  app is sent to the background, it asks iOS for a short background
//  task so the app is not killed immediately. No silent audio, no
//  location tracking, no background fetch tricks.
//
//  Enabled only when BOTH of these are on:
//  - the global switch in Settings ("LCKeepAliveEnabled", off by
//    default), read from the shared App Group defaults, and
//  - the per-app switch in the app's own settings page
//    (guestAppInfo[@"keepAlive"], off by default).
//
//  Minimise power saving: when "LCMinimizePowerSaving" is on and this
//  guest was minimised from a multitask window (the host records its
//  bundle id in "LCMinimizedAppBundlePaths"), no background task is
//  requested at all, so a minimised app is allowed to suspend.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "../LiveContainer/utils.h"
#import "LCSharedUtils.h"

static UIBackgroundTaskIdentifier keepAliveTask = UIBackgroundTaskInvalid;

static NSUserDefaults *lcKeepAliveSharedDefaults(void) {
    static NSUserDefaults *defaults = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // NOTE: use NSClassFromString, never [LCSharedUtils ...] directly.
        // LCSharedUtils lives in LiveContainerShared.framework, which
        // TweakLoader.dylib does not link; a direct reference fails the
        // link with "Undefined symbols _OBJC_CLASS_$_LCSharedUtils"
        // (this is why the v2 build failed). At runtime the class is
        // present in the guest process, so the string lookup works.
        defaults = [[NSUserDefaults alloc] initWithSuiteName:[NSClassFromString(@"LCSharedUtils") appGroupID]];
    });
    return defaults;
}

static BOOL lcKeepAliveShouldRun(void) {
    NSUserDefaults *sharedDefaults = lcKeepAliveSharedDefaults();
    if (![sharedDefaults boolForKey:@"LCKeepAliveEnabled"]) return NO;
    if (![NSUserDefaults.guestAppInfo[@"keepAlive"] boolValue]) return NO;
    // A minimised app does not get keep-alive while power saving is on.
    if ([sharedDefaults boolForKey:@"LCMinimizePowerSaving"]) {
        NSArray *minimised = [sharedDefaults arrayForKey:@"LCMinimizedAppBundlePaths"];
        NSString *guestId = NSUserDefaults.lcGuestAppId;
        if (guestId.length > 0 && [minimised containsObject:guestId]) return NO;
    }
    return YES;
}

static void lcKeepAliveEndTask(void) {
    if (keepAliveTask != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:keepAliveTask];
        keepAliveTask = UIBackgroundTaskInvalid;
    }
}

static void lcKeepAliveBeginTask(void) {
    if (!lcKeepAliveShouldRun()) return;
    if (keepAliveTask != UIBackgroundTaskInvalid) return;
    keepAliveTask = [[UIApplication sharedApplication]
        beginBackgroundTaskWithName:@"com.kdt.livecontainer.keepalive"
        expirationHandler:^{
            lcKeepAliveEndTask();
        }];
    if (keepAliveTask == UIBackgroundTaskInvalid) return;
    NSLog(@"[LC] keep-alive background task started for %@", NSUserDefaults.lcGuestAppId);
}

__attribute__((constructor))
static void LCKeepAliveInit(void) {
    // Guest processes only; the host app itself has no guest id.
    if (!NSUserDefaults.lcGuestAppId) return;
    if (!lcKeepAliveShouldRun()) return;
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification * _Nonnull note) {
        lcKeepAliveBeginTask();
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillEnterForegroundNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification * _Nonnull note) {
        lcKeepAliveEndTask();
    }];
}
