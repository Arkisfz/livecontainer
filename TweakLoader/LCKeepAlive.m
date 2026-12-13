//
//  LCKeepAlive.m
//  TweakLoader
//
//  Silent-audio background keep-alive for guest apps, written from
//  scratch for this build. When the guest app is sent to the
//  background it starts looping a synthesised silent buffer through
//  AVAudioEngine, so iOS treats the app as playing audio and lets it
//  keep running; a beginBackgroundTask is still requested as a
//  fallback for apps that cannot use silent audio.
//
//  Enabled only when BOTH of these are on:
//  - the global switch in Settings ("LCKeepAliveEnabled", off by
//    default), read from the shared App Group defaults, and
//  - the per-app switch in the app's own settings page
//    (guestAppInfo[@"keepAlive"], off by default).
//
//  Minimise power saving: when "LCMinimizePowerSaving" is on and this
//  guest was minimised from a multitask window (the host records its
//  bundle id in "LCMinimizedAppBundlePaths"), no keep-alive is
//  started at all, so a minimised app is allowed to suspend.
//
//  Limitation: silent audio only keeps the app alive while it is in
//  the background if the guest app itself declares the audio
//  background mode (UIBackgroundModes "audio"). Drama / music apps
//  almost always do. An app without it is suspended by iOS no matter
//  what we play, and then only the beginBackgroundTask fallback
//  applies (tens of seconds).
//
//  Implementation notes:
//  - AVFoundation is NEVER linked. TweakLoader.dylib links no
//    frameworks, and the guest process may not have AVFoundation
//    loaded at all; the framework is dlopen'ed at runtime and every
//    class is resolved with NSClassFromString, every call made with
//    objc_msgSend. If AVFoundation cannot be loaded, only the
//    background-task fallback runs.
//  - The audio session uses category Playback with MixWithOthers, so
//    starting silent audio never steals the user's music channel.
//  - No audio resource file: the silent buffer is synthesised in
//    code (1 second of zeroes, looped).
//  - Iron rule: never call [LCSharedUtils ...] directly in
//    TweakLoader. LCSharedUtils lives in
//    LiveContainerShared.framework, which TweakLoader.dylib does not
//    link; a direct reference fails the link with "Undefined symbols
//    _OBJC_CLASS_$_LCSharedUtils" (this is why the v2 build failed).
//    At runtime the class is present in the guest process, so the
//    string lookup works.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "../LiveContainer/utils.h"
#import "LCSharedUtils.h"

static UIBackgroundTaskIdentifier keepAliveTask = 0; // == UIBackgroundTaskInvalid (0), which is an extern const, not a compile-time constant, so it cannot initialise a static variable.

// Silent-audio engine state (kept in static strong references).
static id lcAudioEngine = nil;      // AVAudioEngine *
static id lcAudioPlayerNode = nil;  // AVAudioPlayerNode *
static BOOL lcAudioActive = NO;
static void *lcAVFoundationHandle = NULL;

static NSUserDefaults *lcKeepAliveSharedDefaults(void) {
    static NSUserDefaults *defaults = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // NOTE: use NSClassFromString, never [LCSharedUtils ...] directly.
        // See the header comment above.
        defaults = [[NSUserDefaults alloc] initWithSuiteName:[NSClassFromString(@"LCSharedUtils") appGroupID]];
    });
    return defaults;
}

static BOOL lcKeepAliveShouldRun(void) {
    NSUserDefaults *sharedDefaults = lcKeepAliveSharedDefaults();
    if (![sharedDefaults boolForKey:@"LCKeepAliveEnabled"]) return NO;
    if (![NSUserDefaults.guestAppInfo[@"keepAlive"] boolValue]) return NO;
    // A minimised app does not get keep-alive while power saving is on.
    BOOL minimizePowerSaving = [sharedDefaults objectForKey:@"LCMinimizePowerSaving"] == nil
        ? YES : [sharedDefaults boolForKey:@"LCMinimizePowerSaving"];
    if (minimizePowerSaving) {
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

// MARK: - Silent audio (dlopen'ed AVFoundation, never linked)

static BOOL lcLoadAVFoundation(void) {
    static BOOL tried = NO;
    static BOOL loaded = NO;
    if (tried) return loaded;
    tried = YES;
    lcAVFoundationHandle = dlopen("/System/Library/Frameworks/AVFoundation.framework/AVFoundation", RTLD_LAZY);
    loaded = (lcAVFoundationHandle != NULL)
        && NSClassFromString(@"AVAudioSession") != Nil
        && NSClassFromString(@"AVAudioEngine") != Nil
        && NSClassFromString(@"AVAudioPlayerNode") != Nil
        && NSClassFromString(@"AVAudioFormat") != Nil
        && NSClassFromString(@"AVAudioPCMBuffer") != Nil;
    if (!loaded) {
        NSLog(@"[LC] keep-alive: AVFoundation unavailable, background task only");
    }
    return loaded;
}

static void lcKeepAliveStartSilentAudio(void) {
    if (lcAudioActive) return;
    if (!lcLoadAVFoundation()) return;

    Class sessionClass = NSClassFromString(@"AVAudioSession");
    id session = ((id (*)(id, SEL))objc_msgSend)(sessionClass, @selector(sharedInstance));
    if (!session) return;

    NSError *error = nil;
    // Playback category + MixWithOthers (0x2): never steal the user's
    // music channel. The category is a plain string literal so no
    // AVFoundation constant symbol is referenced.
    BOOL ok = ((BOOL (*)(id, SEL, id, NSUInteger, NSError **))objc_msgSend)(
        session, @selector(setCategory:withOptions:error:),
        @"AVAudioSessionCategoryPlayback", (NSUInteger)2, &error);
    if (!ok) {
        NSLog(@"[LC] keep-alive: setCategory failed: %@", error);
        return;
    }
    error = nil;
    ok = ((BOOL (*)(id, SEL, BOOL, NSError **))objc_msgSend)(
        session, @selector(setActive:error:), YES, &error);
    if (!ok) {
        NSLog(@"[LC] keep-alive: setActive failed: %@", error);
        return;
    }

    id engine = ((id (*)(id, SEL))objc_msgSend)(
        ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"AVAudioEngine"), @selector(alloc)),
        @selector(init));
    id node = ((id (*)(id, SEL))objc_msgSend)(
        ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"AVAudioPlayerNode"), @selector(alloc)),
        @selector(init));
    // 1 channel, 44.1 kHz, synthesised silence (no audio file).
    id format = ((id (*)(id, SEL, double, uint32_t))objc_msgSend)(
        ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"AVAudioFormat"), @selector(alloc)),
        @selector(initWithStandardFormatWithSampleRate:channels:), 44100.0, (uint32_t)1);
    if (!engine || !node || !format) return;

    id buffer = ((id (*)(id, SEL, id, uint32_t))objc_msgSend)(
        ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"AVAudioPCMBuffer"), @selector(alloc)),
        @selector(initWithPCMFormat:frameCapacity:), format, (uint32_t)44100);
    if (!buffer) return;
    float **channels = ((float **(*)(id, SEL))objc_msgSend)(buffer, @selector(floatChannelData));
    if (channels && channels[0]) {
        memset(channels[0], 0, 44100 * sizeof(float));
    }
    ((void (*)(id, SEL, uint32_t))objc_msgSend)(buffer, @selector(setFrameLength:), (uint32_t)44100);

    ((void (*)(id, SEL, id))objc_msgSend)(engine, @selector(attachNode:), node);
    id mixer = ((id (*)(id, SEL))objc_msgSend)(engine, @selector(mainMixerNode));
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(engine, @selector(connect:to:format:), node, mixer, format);
    // Loop the 1-second silent buffer forever (options value 1 is
    // AVAudioPlayerNodeBufferLoops).
    ((void (*)(id, SEL, id, id, NSUInteger, id))objc_msgSend)(
        node, @selector(scheduleBuffer:atTime:options:completionHandler:),
        buffer, nil, (NSUInteger)1, nil);
    ((void (*)(id, SEL))objc_msgSend)(node, @selector(play));
    error = nil;
    ok = ((BOOL (*)(id, SEL, NSError **))objc_msgSend)(engine, @selector(startAndReturnError:), &error);
    if (!ok) {
        NSLog(@"[LC] keep-alive: audio engine start failed: %@", error);
        return;
    }
    lcAudioEngine = engine;
    lcAudioPlayerNode = node;
    lcAudioActive = YES;
    NSLog(@"[LC] keep-alive silent audio started for %@", NSUserDefaults.lcGuestAppId);
}

static void lcKeepAliveStopSilentAudio(void) {
    if (!lcAudioActive) return;
    if (lcAudioPlayerNode) ((void (*)(id, SEL))objc_msgSend)(lcAudioPlayerNode, @selector(stop));
    if (lcAudioEngine) ((void (*)(id, SEL))objc_msgSend)(lcAudioEngine, @selector(stop));
    lcAudioEngine = nil;
    lcAudioPlayerNode = nil;
    lcAudioActive = NO;
    // The audio session is left as-is: deactivating it could cut off
    // the guest's own audio. Stopping the engine ends the playback.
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
        // Background task first (fallback runtime), then silent audio.
        lcKeepAliveBeginTask();
        lcKeepAliveStartSilentAudio();
    }];
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationWillEnterForegroundNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification * _Nonnull note) {
        lcKeepAliveStopSilentAudio();
        lcKeepAliveEndTask();
    }];
}
