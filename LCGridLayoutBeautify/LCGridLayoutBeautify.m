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
//  implementation first, then restyles the whole window the grid is
//  in, wrapped in @try/@catch so it can never crash the host.
//  (The grid mounts onto the native app-list hosting controller, so
//  its top bar lives outside LGGridController's own view.)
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

static const NSInteger kLCGBMaxInstallAttempts = 150;
static const NSTimeInterval kLCGBInstallRetryInterval = 2.0;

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

/// Return a copy of an attributed string with NSFontAttributeName forced
/// to 13pt and NSForegroundColorAttributeName forced to grey over the
/// whole range; every other attribute (including attachments) is kept.
/// Ranges are collected first, then mutated, so enumeration is never
/// disturbed by the mutation.
static NSAttributedString *LCGB_forcedStyleAttributedString(NSAttributedString *source) {
    if (!source) return nil;
    NSMutableAttributedString *result = [[NSMutableAttributedString alloc] initWithAttributedString:source];
    if (result.length == 0) return result;
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    [result enumerateAttributesInRange:NSMakeRange(0, result.length)
                               options:0
                            usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs,
                                         NSRange range,
                                         BOOL *stop) {
        (void)attrs;
        (void)stop;
        [ranges addObject:[NSValue valueWithRange:range]];
    }];
    UIFont *font = [UIFont systemFontOfSize:kLCGBFontSize];
    UIColor *grey = LCGB_greyColor();
    for (NSValue *value in ranges) {
        NSRange range = value.rangeValue;
        [result addAttribute:NSFontAttributeName value:font range:range];
        [result addAttribute:NSForegroundColorAttributeName value:grey range:range];
    }
    return result;
}

/// YES when every text character of an attributed string already has
/// the 13pt system font and grey color (i.e. already styled by us).
/// Ranges holding only an attachment are skipped: they carry no font
/// or color of their own, so they must not force a rebuild on every
/// layout pass.
static BOOL LCGB_attributedStringAlreadyStyled(NSAttributedString *source) {
    if (!source || source.length == 0) return NO;
    __block BOOL styled = YES;
    UIFont *font = [UIFont systemFontOfSize:kLCGBFontSize];
    UIColor *grey = LCGB_greyColor();
    [source enumerateAttributesInRange:NSMakeRange(0, source.length)
                               options:0
                            usingBlock:^(NSDictionary<NSAttributedStringKey, id> *attrs,
                                         NSRange range,
                                         BOOL *stop) {
        (void)range;
        if (attrs[NSAttachmentAttributeName]) return;
        if (![attrs[NSFontAttributeName] isEqual:font] ||
            ![attrs[NSForegroundColorAttributeName] isEqual:grey]) {
            styled = NO;
            *stop = YES;
        }
    }];
    return styled;
}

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
    // Titles carried only as attributed strings: plain titleForState /
    // currentTitle return nil for those, so check the attributed forms
    // too. (currentAttributedTitle synthesizes from the plain title
    // when no attributed title was set, which is harmless here.)
    if (LCGB_isTargetTitle([button attributedTitleForState:UIControlStateNormal].string)) return YES;
    if (LCGB_isTargetTitle(button.currentAttributedTitle.string)) return YES;
    UIButtonConfiguration *configuration = button.configuration;
    if (configuration) {
        if (LCGB_isTargetTitle(configuration.title)) return YES;
        if (LCGB_isTargetTitle(configuration.attributedTitle.string)) return YES;
    }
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
        // (a) Configuration-based button.
        NSAttributedString *attributedTitle = configuration.attributedTitle;
        if (attributedTitle && LCGB_isTargetTitle(attributedTitle.string)) {
            // Title carried as an attributed string: the transformer
            // below does NOT apply to it, so rebuild the string with
            // 13pt font + grey color forced, preserving every other
            // attribute (including attachments).
            if ([configuration.baseForegroundColor isEqual:grey] &&
                LCGB_attributedStringAlreadyStyled(attributedTitle)) {
                return 0;
            }
            UIButtonConfiguration *newConfiguration = [configuration copy];
            newConfiguration.baseForegroundColor = grey;
            newConfiguration.attributedTitle =
                LCGB_forcedStyleAttributedString(attributedTitle);
            if (newConfiguration.image) {
                newConfiguration.image =
                    [newConfiguration.image imageByApplyingSymbolConfiguration:symbolConfig];
            }
            button.configuration = newConfiguration;
            return 1;
        }
        // Plain title string. Already styled by us if the transformer
        // is set and the base color is already grey; the grid
        // re-applying its own configuration clears both, so we would
        // simply style it again on the next layout pass.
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
    NSAttributedString *plainAttributed = [button attributedTitleForState:UIControlStateNormal];
    if (plainAttributed && LCGB_isTargetTitle(plainAttributed.string)) {
        // Title carried as an attributed string: titleLabel.font and
        // setTitleColor do not affect it, so rebuild the string.
        if (LCGB_attributedStringAlreadyStyled(plainAttributed)) {
            return 0;
        }
        [button setAttributedTitle:LCGB_forcedStyleAttributedString(plainAttributed)
                          forState:UIControlStateNormal];
        if (button.imageView) {
            button.imageView.preferredSymbolConfiguration = symbolConfig;
        }
        return 1;
    }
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
/// Calls the original first, then restyles the window the grid is in.
/// Never throws: everything after the original call is guarded.
static void LCGB_viewDidLayoutSubviews(id self, SEL _cmd) {
    if (sOriginalViewDidLayoutSubviews) {
        ((void (*)(id, SEL))sOriginalViewDidLayoutSubviews)(self, _cmd);
    }
    @try {
        // The grid mounts onto the native app-list hosting controller,
        // so its top bar ("恢复原生" / "网格设置") may live outside
        // LGGridController's own view — in the hosting controller's
        // view or another container. Walk the whole window when there
        // is one, falling back to the controller's own view.
        UIView *rootView = nil;
        if ([self respondsToSelector:@selector(view)]) {
            UIView *gridView = (UIView *)[self view];
            rootView = gridView.window ?: gridView;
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
/// (this tweak may load before LCGridLayout_v24), retry every
/// kLCGBInstallRetryInterval seconds, up to kLCGBMaxInstallAttempts
/// attempts (about 5 minutes — the class took longer than 30 seconds
/// to appear on some launches). All on the main queue; stops retrying
/// as soon as the hook is installed.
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
        LCGB_log(@"gave up: LGGridController not found after 150 attempts");
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLCGBInstallRetryInterval * NSEC_PER_SEC)),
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
