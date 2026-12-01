//
//  LCGridLayoutBeautify.m
//  LCGridLayoutBeautify — standalone companion tweak for LCGridLayout_v24
//
//  Purpose:
//  Restyle the two buttons of the LCGridLayout_v24 grid app list —
//  "恢复原生" (restore native list) and "网格设置" (grid settings) —
//  to 13pt system font in secondary grey (#8e8e93), exactly as the
//  user confirmed. The original layout, positions and texts are NOT
//  changed; only the font size and color of those two buttons change
//  (icons 13pt too).
//
//  Why a runtime tweak:
//  The button titles are NOT in the LCGridLayout_v24 binary — they are
//  loaded at runtime via localizedStringForKey:value:table: — so there
//  is no string to edit and no source to patch. This tweak therefore
//  finds the two buttons in the live view hierarchy and restyles them
//  in place.
//
//  Standalone plugin:
//  This file is NOT part of the LiveContainer source and is NOT linked
//  into the app. It is built as its own dylib and loaded by TweakLoader
//  from the tweak folder, alongside LCGridLayout_v24.dylib. It imports
//  only Foundation, UIKit and <objc/runtime.h>; it references no
//  LiveContainer class or header, so it links standalone.
//
//  Hooks:
//  Exactly ONE hook: -[LGGridController viewDidLayoutSubviews]. The
//  grid module itself installs no method hooks; this companion is the
//  exception, by design — the hook only calls the original
//  implementation first, then restyles the grid's own view, wrapped in
//  @try/@catch so it can never crash the host.
//
//  ARC-compatible, iOS 15.0+ (UIButtonConfiguration needs iOS 15).
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#pragma mark - Constants

static const CGFloat kLCGBFontSize = 13.0;

static NSString * const kLCGBTitleRestoreNative = @"恢复原生";
static NSString * const kLCGBTitleGridSettings = @"网格设置";

static NSString * const kLCGBLogFileName = @"LCGridLayoutBeautify.log";

static const NSInteger kLCGBMaxInstallAttempts = 30;

#pragma mark - Helpers

/// Secondary grey #8e8e93, as confirmed by the user.
static UIColor *LCGB_greyColor(void) {
    return [UIColor colorWithRed:0x8E / 255.0
                           green:0x8E / 255.0
                            blue:0x93 / 255.0
                           alpha:1.0];
}

static BOOL LCGB_isTargetTitle(NSString *title) {
    return [title isEqualToString:kLCGBTitleRestoreNative] ||
           [title isEqualToString:kLCGBTitleGridSettings];
}

#pragma mark - Logging

/// Append one short line to Documents/LCGridLayoutBeautify.log.
/// Tiny and nil-safe: any failure is silently ignored.
static void LCGB_log(NSString *message) {
    if (!message) return;
    @try {
        NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *dir = paths.firstObject;
        if (!dir) return;
        NSString *path = [dir stringByAppendingPathComponent:kLCGBLogFileName];
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], message];
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) return;
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
        if (handle) {
            @try {
                [handle seekToEndOfFile];
                [handle writeData:data];
            } @finally {
                [handle closeFile];
            }
        } else {
            [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
}

#pragma mark - Restyle

/// Restyle one plain UILabel whose text is one of the two titles.
/// Returns 1 if anything actually changed, 0 otherwise (idempotent).
static NSUInteger LCGB_restyleLabel(UILabel *label) {
    if (!LCGB_isTargetTitle(label.text)) return 0;
    UIColor *grey = LCGB_greyColor();
    BOOL changed = NO;
    if (label.font.pointSize != kLCGBFontSize) {
        label.font = [UIFont systemFontOfSize:kLCGBFontSize];
        changed = YES;
    }
    if (![label.textColor isEqual:grey]) {
        label.textColor = grey;
        changed = YES;
    }
    return changed ? 1 : 0;
}

static BOOL LCGB_buttonHasTargetTitle(UIButton *button) {
    if (LCGB_isTargetTitle([button titleForState:UIControlStateNormal])) return YES;
    if (LCGB_isTargetTitle(button.currentTitle)) return YES;
    UIButtonConfiguration *configuration = button.configuration;
    if (configuration && LCGB_isTargetTitle(configuration.title)) return YES;
    return NO;
}

/// Restyle one UIButton whose title is one of the two titles.
/// Handles both configuration-based buttons (iOS 15+) and plain
/// buttons. Returns 1 if anything actually changed, 0 otherwise
/// (idempotent: already-styled buttons are left alone, so repeated
/// layout passes do not rebuild anything).
static NSUInteger LCGB_restyleButton(UIButton *button) {
    if (!LCGB_buttonHasTargetTitle(button)) return 0;
    UIColor *grey = LCGB_greyColor();
    UIFont *font = [UIFont systemFontOfSize:kLCGBFontSize];
    UIImageSymbolConfiguration *symbolConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:kLCGBFontSize
                                                        weight:UIImageSymbolWeightRegular];

    UIButtonConfiguration *configuration = button.configuration;
    if (configuration) {
        // (a) Configuration-based button. Already styled by us if the
        // transformer is set and the base color is already grey; the
        // grid re-applying its own configuration clears both, so we
        // would simply style it again on the next layout pass.
        if (configuration.titleTextAttributesTransformer != nil &&
            [configuration.baseForegroundColor isEqual:grey]) {
            return 0;
        }
        UIButtonConfiguration *newConfiguration = [configuration copy];
        newConfiguration.baseForegroundColor = grey;
        newConfiguration.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *(NSDictionary<NSAttributedStringKey, id> *incoming) {
                NSMutableDictionary *attributes = incoming ? [incoming mutableCopy]
                                                          : [NSMutableDictionary dictionary];
                attributes[NSFontAttributeName] = [UIFont systemFontOfSize:kLCGBFontSize];
                attributes[NSForegroundColorAttributeName] = LCGB_greyColor();
                return attributes;
            };
        if (newConfiguration.image) {
            newConfiguration.image =
                [newConfiguration.image imageByApplyingSymbolConfiguration:symbolConfig];
        }
        button.configuration = newConfiguration;
        return 1;
    }

    // (b) Plain button.
    BOOL changed = NO;
    if (button.titleLabel && button.titleLabel.font.pointSize != kLCGBFontSize) {
        button.titleLabel.font = font;
        changed = YES;
    }
    if (![[button titleColorForState:UIControlStateNormal] isEqual:grey]) {
        [button setTitleColor:grey forState:UIControlStateNormal];
        changed = YES;
    }
    if (button.imageView) {
        button.imageView.preferredSymbolConfiguration = symbolConfig;
    }
    return changed ? 1 : 0;
}

/// Recursively walk a view hierarchy and restyle the two target
/// buttons/labels. Returns the number of views actually changed.
/// Buttons manage their own internal title label, so their subviews
/// are not recursed into; every other view's subviews are visited.
static NSUInteger LCGB_restyleView(UIView *view) {
    if (!view) return 0;
    if ([view isKindOfClass:[UIButton class]]) {
        return LCGB_restyleButton((UIButton *)view);
    }
    NSUInteger changed = 0;
    if ([view isKindOfClass:[UILabel class]]) {
        changed += LCGB_restyleLabel((UILabel *)view);
    }
    for (UIView *subview in view.subviews) {
        changed += LCGB_restyleView(subview);
    }
    return changed;
}

#pragma mark - Hook

static IMP sOriginalViewDidLayoutSubviews = NULL;
static BOOL sHookInstalled = NO;

/// Replacement for -[LGGridController viewDidLayoutSubviews].
/// Calls the original first, then restyles the grid's own view.
/// Never throws: everything after the original call is guarded.
static void LCGB_viewDidLayoutSubviews(id self, SEL _cmd) {
    if (sOriginalViewDidLayoutSubviews) {
        ((void (*)(id, SEL))sOriginalViewDidLayoutSubviews)(self, _cmd);
    }
    @try {
        UIView *rootView = nil;
        if ([self respondsToSelector:@selector(view)]) {
            rootView = (UIView *)[self view];
        }
        if (rootView) {
            NSUInteger changed = LCGB_restyleView(rootView);
            if (changed > 0) {
                LCGB_log([NSString stringWithFormat:@"restyled %lu view(s)",
                                                    (unsigned long)changed]);
            }
        }
    } @catch (NSException *exception) {
        (void)exception;
    }
}

/// Install the single hook on LGGridController. Returns YES on success.
/// Refuses to hook if the class does not override viewDidLayoutSubviews
/// itself: without that check, method_setImplementation would replace
/// UIViewController's implementation for every view controller.
static BOOL LCGB_installHook(Class gridControllerClass) {
    if (sHookInstalled) return YES;
    SEL sel = @selector(viewDidLayoutSubviews);
    Method method = class_getInstanceMethod(gridControllerClass, sel);
    if (!method) return NO;
    IMP superIMP = class_getMethodImplementation([UIViewController class], sel);
    if (method_getImplementation(method) == superIMP) return NO;
    sOriginalViewDidLayoutSubviews = method_getImplementation(method);
    method_setImplementation(method, (IMP)LCGB_viewDidLayoutSubviews);
    sHookInstalled = YES;
    return YES;
}

#pragma mark - Install with retry

/// Try to install the hook; if LGGridController is not loaded yet
/// (this tweak may load before LCGridLayout_v24), retry once per
/// second, up to kLCGBMaxInstallAttempts attempts. All on the main
/// queue; stops retrying as soon as the hook is installed.
static void LCGB_tryInstall(NSInteger attempt) {
    Class gridControllerClass = NSClassFromString(@"LGGridController");
    if (gridControllerClass) {
        if (LCGB_installHook(gridControllerClass)) {
            LCGB_log(@"hook installed on LGGridController");
        } else {
            LCGB_log(@"hook NOT installed: LGGridController has no own viewDidLayoutSubviews");
        }
        return;
    }
    if (attempt >= kLCGBMaxInstallAttempts) {
        LCGB_log(@"gave up: LGGridController not found after 30 attempts");
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCGB_tryInstall(attempt + 1);
    });
}

__attribute__((constructor))
static void LCGB_constructor(void) {
    LCGB_log(@"constructor start");
    dispatch_async(dispatch_get_main_queue(), ^{
        LCGB_tryInstall(1);
    });
}
