//
//  LCEdgeGestureFunnel.m
//  LiveContainer (TweakLoader)
//
//  v19: guest-process edge-gesture funnel. See LCEdgeGestureFunnel.h.
//
//  Judging mirrors the host LCEdgeGestureManager exactly (same
//  constants, same thresholds, same vertical band, same sensitivity
//  scaling, same left/right mirroring) so a swipe feels identical
//  on the grid and inside an app. The two differences are
//  deliberate:
//  - The funnel tracks EVERY touch (one at a time) for the tap-
//    dismiss check, but only judges gestures for touches that
//    START in the 44 pt edge zone — a mid-screen drag must never
//    become an edge gesture.
//  - It only observes: it never consumes or cancels a touch, so a
//    tap that dismisses the Dock still reaches the guest app
//    underneath (the host's dismiss overlay can consume the tap;
//    a sendEvent hook cannot). Known limitation, see README in
//    the report.
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "../LiveContainer/utils.h"
#import "LCSharedUtils.h"
#import "LCEdgeGestureFunnel.h"

// MARK: - Darwin notification names (must match
// LCEdgeGestureManager.swift exactly — same literals, same prefix).

static NSString *const LCEdgeGuestToggleDockNotification = @"com.kdt.livecontainer.edge.toggleDock";
static NSString *const LCEdgeGuestToggleDesktopNotification = @"com.kdt.livecontainer.edge.toggleDesktop";
static NSString *const LCEdgeGuestDismissDockNotification = @"com.kdt.livecontainer.edge.dismissDock";
// v28 card-switcher snapshot channel (must match LCAppSwitcherView.swift).
static NSString *const LCSwitcherSnapshotRequestNotification = @"com.kdt.livecontainer.switcher.snapshot.request";
static NSString *const LCSwitcherSnapshotDoneNotification = @"com.kdt.livecontainer.switcher.snapshot.done";
static NSString *const LCStageTransformNotification = @"com.kdt.livecontainer.stage.transform";

// MARK: - Constants (copied from LCEdgeGestureManager.swift —
// keep the two files in sync when these change).

static const CGFloat LCEdgeZone = 44.0;
static const CGFloat LCDockToggleDistance = 30.0; // original Dock edgeSwipeThreshold
static const CGFloat LCLiveSwitchInward = 24.0;
static const CGFloat LCLiveSwitchOutward = 6.0;
static const CGFloat LCEndSwitchInward = 44.0;
static const CGFloat LCEndSwitchOutward = 8.0;
static const NSTimeInterval LCSwitchLockInterval = 0.35;
static const CGFloat LCTapMaxDisplacement = 10.0; // points
static const NSTimeInterval LCTapMaxDuration = 0.5; // seconds

static NSString *const LCEdgeGuestLogFileName = @"LCEdgeGestureGuest.log";
static const unsigned long long LCEdgeGuestLogMaxBytes = 100 * 1024;

// MARK: - App Group settings (the guest process cannot see the
// host's UserDefaults.standard — the gesture keys live there — so
// the host mirrors them into the App Group suite; see
// LCEdgeGestureManager.syncGestureSettingsToAppGroup. Defaults
// re-applied here, same as the host.)

static NSUserDefaults *LCEdgeSharedDefaults(void) {
    static NSUserDefaults *defaults = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // NOTE: NSClassFromString, never [LCSharedUtils ...]
        // directly — TweakLoader does not link
        // LiveContainerShared.framework (same reason as
        // Notification.m).
        NSString *groupID = [NSClassFromString(@"LCSharedUtils") appGroupID];
        defaults = [[NSUserDefaults alloc] initWithSuiteName:groupID];
    });
    return defaults;
}

static BOOL LCEdgeMasterEnabled(void) {
    NSUserDefaults *d = LCEdgeSharedDefaults();
    return [d objectForKey:@"LCEdgeGesturesEnabled"] == nil ? YES : [d boolForKey:@"LCEdgeGesturesEnabled"];
}

static BOOL LCEdgeSwitchEnabled(void) {
    NSUserDefaults *d = LCEdgeSharedDefaults();
    return [d objectForKey:@"LCEdgeSwipeEnabled"] == nil ? YES : [d boolForKey:@"LCEdgeSwipeEnabled"];
}

static BOOL LCEdgeLeftHanded(void) {
    NSUserDefaults *d = LCEdgeSharedDefaults();
    return [d objectForKey:@"LCEdgeSwipeLeftHanded"] == nil ? YES : [d boolForKey:@"LCEdgeSwipeLeftHanded"];
}

static CGFloat LCEdgeSwitchThreshold(void) {
    double v = [LCEdgeSharedDefaults() doubleForKey:@"LCEdgeSwipeThreshold"];
    return v > 0 ? (CGFloat)v : 40.0;
}

static NSString *LCEdgeVerticalZone(void) {
    NSString *z = [LCEdgeSharedDefaults() stringForKey:@"LCEdgeSwipeVerticalZone"];
    return z ?: @"lower";
}

/// Sensitivity scale (host mapping): threshold 80 = low (x1.5),
/// 40 = high (x0.75), anything between = medium (x1.0).
static CGFloat LCEdgeSensitivityScale(void) {
    CGFloat t = LCEdgeSwitchThreshold();
    if (t >= 80) return 1.5;
    if (t <= 40) return 0.75;
    return 1.0;
}

/// v28: Dock-edge style mirrored by the host. Cards are allowed
/// even when the taskbar itself is hidden by setting.
static BOOL LCEdgeUsesCardSwitcher(void) {
    NSString *style = [LCEdgeSharedDefaults() stringForKey:@"LCEdgeDockGestureStyle"];
    return ![style isEqualToString:@"taskbar"];
}

static BOOL LCEdgeHideDockSetting(void) {
    NSUserDefaults *d = LCEdgeSharedDefaults();
    return [d objectForKey:@"LCHideDock"] == nil ? NO : [d boolForKey:@"LCHideDock"];
}

/// v19: the host mirrors MultitaskDockManager.isTaskbarOut here
/// (LCDockIsTaskbarOut) whenever it changes.
static BOOL LCEdgeDockIsOut(void) {
    return [LCEdgeSharedDefaults() boolForKey:@"LCDockIsTaskbarOut"];
}

/// Virtual-window mode only (LCMultitaskMode: 0 = virtualWindow,
/// 1 = nativeWindow; absent = 0 = virtualWindow, same as the host).
static BOOL LCEdgeIsVirtualWindowMode(void) {
    return [LCEdgeSharedDefaults() integerForKey:@"LCMultitaskMode"] == 0;
}

// MARK: - Diagnostics (guest log)
//
// Written to the App Group container so the host can read it:
// <AppGroup>/LCEdgeGestureGuest.log. Falls back to the guest app's
// own Documents when the group path is unavailable. Logs at ENTRY
// for every edge-zone touch (v15 lesson: the host funnel only
// logged after all guards passed, so a silent funnel looked
// identical to a missing funnel), plus every guard outcome and
// every posted notification. Rotates past 100 KB.

// v22: persistent log handle (mirrors the host's v13 fix). The old
// code opened + seeked + wrote + closed the file on EVERY log line,
// on the guest app's main thread, for every edge-zone touch. Now
// the handle is opened once and reused; rotation (close, wipe,
// reopen) only happens past 100 KB.
static NSFileHandle *LCEdgeGuestLogHandle = nil;
static unsigned long long LCEdgeGuestLogBytesWritten = 0;

static NSFileHandle *LCEdgeGuestLogOpenHandle(NSURL *url) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:url.path]) [fm createFileAtPath:url.path contents:nil attributes:nil];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:url.path];
    if (!handle) return nil;
    [handle seekToEndOfFile];
    NSDictionary *attrs = [fm attributesOfItemAtPath:url.path error:nil];
    LCEdgeGuestLogBytesWritten = [attrs[NSFileSize] unsignedLongLongValue];
    return handle;
}

static NSURL *LCEdgeGuestLogURL(void) {
    NSURL *groupPath = [NSClassFromString(@"LCSharedUtils") appGroupPath];
    if (groupPath) return [groupPath URLByAppendingPathComponent:LCEdgeGuestLogFileName];
    NSURL *docs = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    return docs ? [docs URLByAppendingPathComponent:LCEdgeGuestLogFileName] : nil;
}

static void LCEdgeGuestLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [formatter stringFromDate:[NSDate date]], msg];
    NSURL *url = LCEdgeGuestLogURL();
    if (!url) return;
    if (!LCEdgeGuestLogHandle) {
        LCEdgeGuestLogHandle = LCEdgeGuestLogOpenHandle(url);
    }
    // Rotate: close, wipe, reopen on a fresh file.
    if (LCEdgeGuestLogBytesWritten > LCEdgeGuestLogMaxBytes) {
        [LCEdgeGuestLogHandle closeFile];
        LCEdgeGuestLogHandle = nil;
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
        LCEdgeGuestLogBytesWritten = 0;
        LCEdgeGuestLogHandle = LCEdgeGuestLogOpenHandle(url);
    }
    if (!LCEdgeGuestLogHandle) return;
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    [LCEdgeGuestLogHandle writeData:data];
    LCEdgeGuestLogBytesWritten += data.length;
}

// MARK: - Judging (mirror of LCEdgeGestureManager.evaluateGesture)

typedef NS_ENUM(NSInteger, LCEdgeGuestAction) {
    LCEdgeGuestActionNone,
    LCEdgeGuestActionToggleDesktop,
    LCEdgeGuestActionToggleDock,
};

static BOOL LCEdgeInsideVerticalBand(CGFloat y, CGFloat width, CGFloat height, NSString *zone) {
    if ([zone isEqualToString:@"full"]) return YES;
    if ([zone isEqualToString:@"lower"]) return y >= height * (2.0 / 3.0);
    return y >= height * 0.55 && y <= height * 0.93; // "middle" and any unknown value
}

typedef NS_ENUM(NSInteger, LCEdgeTouchBlocker) {
    LCEdgeTouchBlockerNone,
    LCEdgeTouchBlockerControl,
    LCEdgeTouchBlockerSliderOrProgress,
};

/// One walk up the view chain (host touchBlocker, v13): a slider /
/// scrubber / seek bar / progress view always blocks; a UIControl
/// is reported but — same as the host — only blocks a touch that
/// starts in the middle of the screen, which can never happen here
/// (the funnel only judges edge-zone touches).
static LCEdgeTouchBlocker LCEdgeTouchBlockerForView(UIView *view) {
    BOOL foundControl = NO;
    UIView *current = view;
    while (current) {
        if ([current isKindOfClass:[UISlider class]]) return LCEdgeTouchBlockerSliderOrProgress;
        NSString *name = [NSStringFromClass([current class]) lowercaseString];
        if ([name containsString:@"slider"] || [name containsString:@"scrub"] ||
            [name containsString:@"seek"] || [name containsString:@"progress"]) {
            return LCEdgeTouchBlockerSliderOrProgress;
        }
        if ([current isKindOfClass:[UIControl class]]) foundControl = YES;
        current = current.superview;
    }
    return foundControl ? LCEdgeTouchBlockerControl : LCEdgeTouchBlockerNone;
}

/// The single judging function, used by the live path and the end
/// classifier — only the thresholds differ. Directions are written
/// right-handed; left/right mirror through `leftHanded`, read live
/// on every call, so flipping the mirror switch swaps the edges on
/// the next swipe with no relaunch.
static LCEdgeGuestAction LCEdgeEvaluateGesture(CGPoint start, CGFloat dx, CGFloat dy,
                                               CGFloat width, BOOL live,
                                               BOOL leftHanded, CGFloat sensitivityScale,
                                               BOOL switchEnabled) {
    // MARK: Switch edge — Show-Desktop toggle (v14)
    if (switchEnabled) {
        BOOL switchEdgeIsLeft = leftHanded;
        BOOL fromSwitchEdge = switchEdgeIsLeft ? (start.x <= LCEdgeZone) : (start.x >= width - LCEdgeZone);
        if (fromSwitchEdge) {
            BOOL movingInward = switchEdgeIsLeft ? (dx > 0) : (dx < 0);
            BOOL dominant;
            CGFloat threshold;
            if (movingInward) {
                dominant = live ? (fabs(dx) >= 0.9 * fabs(dy)) : (fabs(dx) > 0.8 * fabs(dy));
                threshold = live ? LCLiveSwitchInward : LCEndSwitchInward;
            } else {
                dominant = live ? (fabs(dx) >= 1.5 * fabs(dy)) : (fabs(dx) > 0.4 * fabs(dy));
                threshold = live ? LCLiveSwitchOutward : LCEndSwitchOutward;
            }
            if (dominant && fabs(dx) > threshold * sensitivityScale) return LCEdgeGuestActionToggleDesktop;
        }
    }
    // MARK: Dock edge — toggle the Dock (v18)
    // No sensitivity, no velocity — the original Dock only asked
    // how far the swipe travelled: 30 pt, horizontal-dominant (so
    // a vertical scroll starting at the edge cannot pop the Dock
    // out). Either direction toggles. v23: the vertical rule is
    // enforced at touch-began (start below the screen midline —
    // lower half only), not here, so this branch stays a pure
    // distance check.
    {
        BOOL dockEdgeIsLeft = !leftHanded;
        BOOL fromDockEdge = dockEdgeIsLeft ? (start.x <= LCEdgeZone) : (start.x >= width - LCEdgeZone);
        if (fromDockEdge) {
            BOOL dockDominant = live ? (fabs(dx) >= 0.9 * fabs(dy)) : (fabs(dx) > 0.8 * fabs(dy));
            if (dockDominant && fabs(dx) > LCDockToggleDistance) return LCEdgeGuestActionToggleDock;
        }
    }
    return LCEdgeGuestActionNone;
}

// MARK: - Funnel state (one touch at a time, like the host)

static UITouch *trackedTouch = nil;
static CGPoint gestureStartPoint = {0, 0};
static NSTimeInterval gestureStartTime = 0;
static BOOL liveFired = NO;
/// Set at .began when the touch started in the edge zone AND
/// passed the band / slider guards — only then is it judged as a
/// gesture. A mid-screen touch is still tracked (for tap-dismiss)
/// but never judged.
static BOOL trackedIsEdgeGesture = NO;
static NSDate *lockedUntil = nil;

static void LCEdgePostNotification(NSString *name) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)name, NULL, NULL, true);
}

/// Performs a judged action: shared 0.35 s lock (same as the host),
/// so one swipe can never fire twice. The host plays the haptic
/// when it handles the notification — the guest posts only.
static void LCEdgePerformAction(LCEdgeGuestAction action) {
    // The 隐藏快捷栏 switch is authoritative (v18): while it is
    // ON, an edge swipe must NOT bring the Dock back. Checked
    // BEFORE the lock, so a blocked swipe does not consume it.
    if (action == LCEdgeGuestActionToggleDock && !LCEdgeUsesCardSwitcher() && LCEdgeHideDockSetting()) {
        LCEdgeGuestLog(@"guest toggleDock NO-OP hidden-by-switch");
        return;
    }
    if (lockedUntil && [[NSDate date] compare:lockedUntil] == NSOrderedAscending) {
        LCEdgeGuestLog(@"guest NO-OP locked");
        return;
    }
    lockedUntil = [NSDate dateWithTimeIntervalSinceNow:LCSwitchLockInterval];
    switch (action) {
        case LCEdgeGuestActionToggleDesktop:
            LCEdgePostNotification(LCEdgeGuestToggleDesktopNotification);
            LCEdgeGuestLog(@"guest post toggleDesktop");
            break;
        case LCEdgeGuestActionToggleDock:
            LCEdgePostNotification(LCEdgeGuestToggleDockNotification);
            LCEdgeGuestLog(@"guest post toggleDock");
            break;
        default:
            break;
    }
}

static void LCEdgeJudgeLive(CGPoint start, CGPoint current, CGFloat width, CGFloat height) {
    if (!trackedIsEdgeGesture || liveFired) return;
    CGFloat dx = current.x - start.x;
    CGFloat dy = current.y - start.y;
    LCEdgeGuestAction action = LCEdgeEvaluateGesture(start, dx, dy, width, YES,
                                                     LCEdgeLeftHanded(), LCEdgeSensitivityScale(),
                                                     LCEdgeSwitchEnabled());
    if (action == LCEdgeGuestActionNone) return;
    liveFired = YES;
    LCEdgeGuestLog(@"guest live action=%ld dx=%d dy=%d", (long)action, (int)dx, (int)dy);
    LCEdgePerformAction(action);
}

static void LCEdgeJudgeEnded(CGPoint start, CGPoint end, CGFloat width, CGFloat height) {
    if (!trackedIsEdgeGesture || liveFired) return;
    CGFloat dx = end.x - start.x;
    CGFloat dy = end.y - start.y;
    LCEdgeGuestAction action = LCEdgeEvaluateGesture(start, dx, dy, width, NO,
                                                     LCEdgeLeftHanded(), LCEdgeSensitivityScale(),
                                                     LCEdgeSwitchEnabled());
    if (action != LCEdgeGuestActionNone) {
        LCEdgeGuestLog(@"guest ended action=%ld dx=%d dy=%d", (long)action, (int)dx, (int)dy);
        LCEdgePerformAction(action);
        return;
    }
    LCEdgeGuestLog(@"guest ended action=nil dx=%d dy=%d", (int)dx, (int)dy);
}

// MARK: - Funnel touch handling (observe only, never consume)

static void LCEdgeFunnelTouchBegan(UITouch *touch, UIEvent *event) {
    if (trackedTouch != nil) return;
    if (!LCEdgeMasterEnabled()) return;
    // v36: on stage the centre window is operable — swipes on it
    // belong to the guest app, never to edge gestures (Zoe).
    // Leaving stage is rail/background swipe or blank tap (host).
    // v73: tap any overlapping window brings it front (Zoe).
    {
        const char *home = getenv("HOME");
        if (home) {
            NSString *uuid = [[NSString stringWithUTF8String:home] lastPathComponent];
            [LCEdgeSharedDefaults() setObject:uuid forKey:@"LCBringFrontUUID"];
            CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFSTR("com.kdt.livecontainer.window.bringfront"), NULL, NULL, true);
        }
    }
    if ([LCEdgeSharedDefaults() boolForKey:@"LCStageActive"]) return;
    if (!LCEdgeIsVirtualWindowMode()) return;
    UIWindow *window = touch.window;
    if (!window) window = [UIApplication sharedApplication].keyWindow;
    if (!window) return;
    CGPoint location = [touch locationInView:window];
    CGFloat width = window.bounds.size.width;
    CGFloat height = window.bounds.size.height;
    trackedTouch = touch;
    gestureStartPoint = location;
    gestureStartTime = [NSDate timeIntervalSinceReferenceDate];
    liveFired = NO;
    trackedIsEdgeGesture = NO;
    BOOL inEdgeZone = location.x <= LCEdgeZone || location.x >= width - LCEdgeZone;
    if (!inEdgeZone) return; // mid-screen touch: only tap-dismiss applies
    // Log at ENTRY for every edge-zone touch (v15 lesson).
    LCEdgeGuestLog(@"guest began start=(%d,%d) zone=%@ leftHanded=%d",
                   (int)location.x, (int)location.y, LCEdgeVerticalZone(), LCEdgeLeftHanded());
    BOOL leftHanded = LCEdgeLeftHanded();
    BOOL dockEdgeIsLeft = !leftHanded;
    BOOL onDockEdge = dockEdgeIsLeft ? (location.x <= LCEdgeZone) : (location.x >= width - LCEdgeZone);
    // v23: the Dock edge only fires in the lower half of the screen
    // (start below the screen midline), to stop accidental triggers.
    // The switch edge keeps the existing vertical-band rule.
    if (onDockEdge) {
        if (location.y < height * (2.0 / 3.0)) {
            LCEdgeGuestLog(@"guest REJECT dock-above-midline");
            return;
        }
    } else if (!LCEdgeInsideVerticalBand(location.y, width, height, LCEdgeVerticalZone())) {
        LCEdgeGuestLog(@"guest REJECT outside-band");
        return;
    }
    // The touch's own .view is not set yet at sendEvent time
    // (hit-testing happens inside UIWindow.sendEvent:), so ask the
    // window directly. hitTest is a pure hierarchy query — it does
    // not deliver anything.
    UIView *hitView = touch.view ?: [window hitTest:location withEvent:event];
    if (LCEdgeTouchBlockerForView(hitView) == LCEdgeTouchBlockerSliderOrProgress) {
        LCEdgeGuestLog(@"guest REJECT slider-or-progress");
        return;
    }
    // UIControl at the edge does NOT block (host rule: only a
    // control in the middle of the screen blocks, and this touch
    // is in the edge zone by construction).
    trackedIsEdgeGesture = YES;
}

static void LCEdgeFunnelTouchMoved(UITouch *touch) {
    UIWindow *window = touch.window;
    if (!window) window = [UIApplication sharedApplication].keyWindow;
    if (!window) return;
    LCEdgeJudgeLive(gestureStartPoint, [touch locationInView:window],
                    window.bounds.size.width, window.bounds.size.height);
}

static void LCEdgeFunnelTouchEnded(UITouch *touch) {
    UIWindow *window = touch.window;
    if (!window) window = [UIApplication sharedApplication].keyWindow;
    if (window) {
        CGPoint end = [touch locationInView:window];
        LCEdgeJudgeEnded(gestureStartPoint, end,
                         window.bounds.size.width, window.bounds.size.height);
        // Tap-dismiss (v19): a tap (tiny displacement, short
        // duration) anywhere in the app hides the Dock when it is
        // expanded — same "tap anywhere" rule as the host's
        // dismiss overlay on the grid. Only when the Dock is
        // actually out (host mirrors isTaskbarOut into the App
        // Group), so ordinary taps do not spam notifications.
        // NOTE: unlike the host overlay, this hook cannot consume
        // the tap — it still reaches the app underneath.
        if (!liveFired) {
            CGFloat dx = end.x - gestureStartPoint.x;
            CGFloat dy = end.y - gestureStartPoint.y;
            NSTimeInterval duration = [NSDate timeIntervalSinceReferenceDate] - gestureStartTime;
            if (hypot(dx, dy) <= LCTapMaxDisplacement && duration <= LCTapMaxDuration && LCEdgeDockIsOut()) {
                LCEdgePostNotification(LCEdgeGuestDismissDockNotification);
                LCEdgeGuestLog(@"guest post dismissDock tap dx=%d dy=%d", (int)dx, (int)dy);
            }
        }
    }
    trackedTouch = nil;
    gestureStartPoint = CGPointZero;
    liveFired = NO;
    trackedIsEdgeGesture = NO;
}

static CGPoint LCStageLastCentroid = {0, 0};
static CGFloat LCStageLastDistance = 0;
static CGFloat LCStageLastDX = 0;
static CGFloat LCStageLastDY = 0;
static BOOL LCStageTwoFingerActive = NO;
static NSTimeInterval LCStageLastTwoFingerTap = 0;
static NSTimeInterval LCStageTwoFingerBeganAt = 0;

static void LCStageTwoFingerEvent(UIEvent *event) {
    if (![LCEdgeSharedDefaults() boolForKey:@"LCStageActive"]) {
        LCStageTwoFingerActive = NO; return;
    }
    NSMutableArray<UITouch *> *active = [NSMutableArray array];
    for (UITouch *t in event.allTouches) {
        if (t.phase == UITouchPhaseBegan || t.phase == UITouchPhaseMoved ||
            t.phase == UITouchPhaseStationary) [active addObject:t];
    }
    if (active.count != 2) {
        // v64: two-finger double tap resets window (Zoe).
        if (LCStageTwoFingerActive && LCStageTwoFingerBeganAt > 0 &&
            [NSDate timeIntervalSinceReferenceDate] - LCStageTwoFingerBeganAt < 0.25) {
            NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
            if (now - LCStageLastTwoFingerTap < 0.45) {
                LCEdgePostNotification(@"com.kdt.livecontainer.stage.reset");
                LCStageLastTwoFingerTap = 0;
            } else {
                LCStageLastTwoFingerTap = now;
            }
        }
        LCStageTwoFingerActive = NO; return;
    }
    if (!LCStageTwoFingerActive) {
        LCStageTwoFingerBeganAt = [NSDate timeIntervalSinceReferenceDate];
    }
    UIWindow *window = active[0].window ?: [UIApplication sharedApplication].keyWindow;
    if (!window) return;
    CGPoint a = [active[0] locationInView:window];
    CGPoint b = [active[1] locationInView:window];
    CGPoint centroid = CGPointMake((a.x + b.x) / 2, (a.y + b.y) / 2);
    CGFloat distance = hypot(a.x - b.x, a.y - b.y);
    if (LCStageTwoFingerActive && LCStageLastDistance > 10) {
        NSUserDefaults *d = LCEdgeSharedDefaults();
        [d setDouble:distance / LCStageLastDistance forKey:@"LCStagePinchScale"];
        CGFloat dxDist = fabs(a.x - b.x), dyDist = fabs(a.y - b.y);
        [d setDouble:(LCStageLastDX > 10 ? dxDist / LCStageLastDX : 1) forKey:@"LCStagePinchScaleX"];
        [d setDouble:(LCStageLastDY > 10 ? dyDist / LCStageLastDY : 1) forKey:@"LCStagePinchScaleY"];
        [d setDouble:centroid.x - LCStageLastCentroid.x forKey:@"LCStageMoveX"];
        [d setDouble:centroid.y - LCStageLastCentroid.y forKey:@"LCStageMoveY"];
        LCEdgePostNotification(LCStageTransformNotification);
    }
    LCStageLastCentroid = centroid;
    LCStageLastDistance = distance;
    LCStageLastDX = fabs(a.x - b.x);
    LCStageLastDY = fabs(a.y - b.y);
    LCStageTwoFingerActive = YES;
}

static void LCEdgeFunnelEvent(UIEvent *event) {
    NSSet<UITouch *> *touches = event.allTouches;
    if (!touches.count) return;
    // v72: two-finger gestures removed (Zoe).
    for (UITouch *touch in touches) {
        switch (touch.phase) {
            case UITouchPhaseBegan:
                LCEdgeFunnelTouchBegan(touch, event);
                break;
            case UITouchPhaseMoved:
                if (touch == trackedTouch) LCEdgeFunnelTouchMoved(touch);
                break;
            case UITouchPhaseEnded:
                if (touch == trackedTouch) LCEdgeFunnelTouchEnded(touch);
                break;
            case UITouchPhaseCancelled:
                if (touch == trackedTouch) {
                    trackedTouch = nil;
                    gestureStartPoint = CGPointZero;
                    liveFired = NO;
                    trackedIsEdgeGesture = NO;
                }
                break;
            default:
                break;
        }
    }
}

// MARK: - Card-switcher snapshot capture (v28)
//
// The host cannot capture a guest window: it only holds a remote
// FBScene projection, and hierarchy drawing there yields a black
// image. So the host broadcasts a Darwin request and each guest
// captures its OWN key window, writing <dataUUID>.jpg into the App
// Group cache for the host's card switcher to read. The dataUUID
// is the last component of the guest HOME path
// (.../Data/Application/<dataUUID>), set by LCBootstrap.

static NSString *LCSwitcherSanitizedUUID(void) {
    const char *home = getenv("HOME");
    if (!home) return nil;
    NSString *name = [[NSString stringWithUTF8String:home] lastPathComponent];
    NSMutableString *safe = [NSMutableString stringWithCapacity:name.length];
    NSCharacterSet *allowed = [NSCharacterSet alphanumericCharacterSet];
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if ([allowed characterIsMember:c] || c == '-' || c == '_') {
            [safe appendFormat:@"%C", c];
        }
    }
    return safe.length > 0 ? safe : nil;
}

static void LCSwitcherCaptureSnapshot(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ LCSwitcherCaptureSnapshot(); });
        return;
    }
    NSString *uuid = LCSwitcherSanitizedUUID();
    NSURL *groupPath = [NSClassFromString(@"LCSharedUtils") appGroupPath];
    if (!uuid || !groupPath) {
        LCEdgeGuestLog(@"switcher snapshot skipped uuid=%@ group=%@", uuid, groupPath);
        return;
    }

    UIWindow *bestWindow = nil;
    CGFloat bestArea = 0;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *window in [(UIWindowScene *)scene windows]) {
            if (window.hidden || window.alpha < 0.05) continue;
            if (window.windowLevel != UIWindowLevelNormal) continue;
            CGFloat area = window.bounds.size.width * window.bounds.size.height;
            if (window.isKeyWindow || area > bestArea) {
                bestWindow = window;
                bestArea = area;
                if (window.isKeyWindow) break;
            }
        }
        if (bestWindow.isKeyWindow) break;
    }
    if (!bestWindow || bestWindow.bounds.size.width < 1 || bestWindow.bounds.size.height < 1) {
        LCEdgeGuestLog(@"switcher snapshot skipped no-window uuid=%@", uuid);
        return;
    }

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1.0;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer =
        [[UIGraphicsImageRenderer alloc] initWithSize:bestWindow.bounds.size format:format];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [bestWindow drawViewHierarchyInRect:bestWindow.bounds afterScreenUpdates:NO];
    }];
    NSData *jpeg = UIImageJPEGRepresentation(image, 0.72);
    if (!jpeg.length) {
        LCEdgeGuestLog(@"switcher snapshot failed encode uuid=%@", uuid);
        return;
    }

    NSURL *directory = [[[[groupPath URLByAppendingPathComponent:@"LiveContainer" isDirectory:YES]
        URLByAppendingPathComponent:@"Library" isDirectory:YES]
        URLByAppendingPathComponent:@"Caches" isDirectory:YES]
        URLByAppendingPathComponent:@"SwitcherSnapshots" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:directory
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:nil];
    NSURL *fileURL = [directory URLByAppendingPathComponent:
        [NSString stringWithFormat:@"%@.jpg", uuid]];
    BOOL written = [jpeg writeToURL:fileURL atomically:YES];
    LCEdgeGuestLog(@"switcher snapshot uuid=%@ written=%d bytes=%lu",
                   uuid, written, (unsigned long)jpeg.length);
    if (written) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             (__bridge CFStringRef)LCSwitcherSnapshotDoneNotification,
                                             NULL, NULL, true);
    }
}

static void LCSwitcherSnapshotRequestCallback(CFNotificationCenterRef center,
                                              void *observer,
                                              CFNotificationName name,
                                              const void *object,
                                              CFDictionaryRef userInfo) {
    dispatch_async(dispatch_get_main_queue(), ^{ LCSwitcherCaptureSnapshot(); });
}

// MARK: - Hook + install
//
// Distinct category/method names from the host's
// UIApplication (LCEdgeGestureFunnel) / hook_sendEvent: —
// TweakLoader can also be loaded into the host LiveContainer
// process itself, and two categories defining the same method on
// the same class in one process is undefined behaviour.

@interface UIApplication (LCEdgeGuestFunnel)
- (void)lc_guestHook_sendEvent:(UIEvent *)event;
@end

@implementation UIApplication (LCEdgeGuestFunnel)
- (void)lc_guestHook_sendEvent:(UIEvent *)event {
    // Funnel guest touches BEFORE the original sendEvent delivers
    // them. Observe only — never consume or cancel.
    if (event.type == UIEventTypeTouches) {
        LCEdgeFunnelEvent(event);
    }
    // Implementations are exchanged by the swizzle, so this calls
    // the ORIGINAL sendEvent.
    [self lc_guestHook_sendEvent:event];
}
@end

void LCEdgeGestureFunnelInstall(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // Guest-process only: in the host LiveContainer process
        // the host UIPan owns the gestures — installing here would
        // double-fire every host touch.
        if (!NSUserDefaults.isLiveProcess) {
            LCEdgeGuestLog(@"guest funnel skipped (host process)");
            return;
        }
        swizzle([UIApplication class], @selector(sendEvent:), @selector(lc_guestHook_sendEvent:));
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        LCSwitcherSnapshotRequestCallback,
                                        (__bridge CFStringRef)LCSwitcherSnapshotRequestNotification,
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
        LCEdgeGuestLog(@"guest funnel installed");
    });
}
