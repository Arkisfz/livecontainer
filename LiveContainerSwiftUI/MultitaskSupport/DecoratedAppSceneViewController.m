#import "DecoratedAppSceneViewController.h"
#import "ResizeHandleView.h"
#import "LiveContainerSwiftUI-Swift.h"
#import "AppSceneViewController.h"
#import "UIKitPrivate+MultitaskSupport.h"
#import "PiPManager.h"
#import "VirtualWindowsHostView.h"
#import "../../LiveContainer/Localization.h"
#import "LCSharedUtils.h"
#import "utils.h"

@interface DecoratedAppSceneViewController()
@property(nonatomic) NSArray* activatedVerticalConstraints;
@property(nonatomic) NSString* dataUUID;
@property(nonatomic) int pid;
@property(nonatomic) CGRect originalFrame;
@property(nonatomic) UIBarButtonItem *maximizeButton;
@property(nonatomic) bool isAppTerminationRequested;
// YES when this window collapsed the Dock because it was maximised
// (LCMaximizeCollapseDock); cleared when the Dock is expanded again.
@property(nonatomic) BOOL collapsedDockForMaximize;
// Stage Manager state: how this window looked before it went on
// stage, so exit can restore it exactly.
@property(nonatomic) BOOL stageWasMaximized;
@property(nonatomic) CGRect stagePreviousFrame;
@property(nonatomic) BOOL stageEntering;
@property(nonatomic) UIView *dragPill;
@property(nonatomic) UIButton *resetDot;
@property(nonatomic) UIView *trafficCapsule;
@end

@implementation DecoratedAppSceneViewController
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC {
    self = [super initWithNibName:nil bundle:nil];
    self.view = [[UIStackView alloc] initWithFrame:self.view.frame];
    [MultitaskDockManager.shared.windowHostingView addSubview:self.view];
    [rootVC addChildViewController:self];
    
    _dataUUID = dataUUID;
    // v14: windows open maximised by default (like single-task
    // mode). An absent key means YES — the Settings toggle
    // (LCLaunchMultitaskMaximized, default ON) and this read stay
    // in agreement.
    // v16: the SETTING decides — OFF means windowed, ON means
    // maximised. The saved per-app geometry NO LONGER decides the
    // launch state: an app Zoe opened while maximised saved
    // maximized=YES, so with the setting OFF it still opened
    // fullscreen and the switch looked dead (v15 feedback #3).
    // The saved frame (ox/oy/w/h) is still applied by
    // applySavedWindowGeometry below as the restore target — it
    // only sets the frame when !isMaximized — so a windowed
    // window still restores its old size and position.
    BOOL launchMaximized = [NSUserDefaults.lcUserDefaults objectForKey:@"LCLaunchMultitaskMaximized"] == nil
        ? YES : [NSUserDefaults.lcUserDefaults boolForKey:@"LCLaunchMultitaskMaximized"];
    _isMaximized = launchMaximized;
    _appSceneVC = [[AppSceneViewController alloc] initWithBundleId:bundleId dataUUID:dataUUID delegate:self];
    self.title = windowName;
    NSDictionary *savedGeometry = [self savedWindowGeometry];
    // v16: no panel snapshot any more — the title bar reads the
    // Dock's live state (MultitaskDockManager.shared.isTaskbarOut)
    // in updateVerticalConstraints, so a window created while the
    // Dock is out starts with its title bar shown (window
    // fullscreen), not hidden.
    [self setupDecoratedView];
    if (savedGeometry) {
        [self applySavedWindowGeometry:savedGeometry];
    }
    // 默认缩放比例 / 自适应缩放比例: new windows open at the
    // initial scale (the frame is final now).
    [self applyInitialScaleRatio];
    
    [MultitaskDockManager.shared addRunningApp:windowName appUUID:dataUUID view:self.view];
    
    NSArray *menuItems = @[
        [UIAction actionWithTitle:@"lc.multitask.copyPid".loc image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction * _Nonnull action) {
            UIPasteboard.generalPasteboard.string = @(self.appSceneVC.pid).stringValue;
        }],
        [UIAction actionWithTitle:@"lc.multitask.enablePip".loc image:[UIImage systemImageNamed:@"pip.enter"] identifier:nil handler:^(UIAction * _Nonnull action) {
            if ([PiPManager.shared isPiPWithVC:self.appSceneVC]) {
                [PiPManager.shared stopPiP];
            } else {
                [PiPManager.shared startPiPWithVC:self.appSceneVC];
            }
        }],
        [UICustomViewMenuElement elementWithViewProvider:^UIView *(UICustomViewMenuElement *element) {
            return [self scaleSliderViewWithTitle:@"lc.multitask.scale".loc min:0.5 max:2.0 value:self.scaleRatio stepInterval:0.01];
        }]
    ];
    

    __weak typeof(self) weakSelf = self;
    [self.navigationItem setTitleMenuProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions){
        if(!weakSelf.appSceneVC.isAppRunning) {
            return [UIMenu menuWithTitle:NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", nil) children:@[]];
        } else {
            NSString *pidText = [NSString stringWithFormat:@"PID: %d", weakSelf.pid];
            return [UIMenu menuWithTitle:pidText children:menuItems];
        }
    }];
    
    UIImage *minimizeImage = [UIImage systemImageNamed:@"minus.circle"];
    UIImageConfiguration *minimizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    minimizeImage = [minimizeImage imageWithConfiguration:minimizeConfig];
    UIBarButtonItem *minimizeButton = [[UIBarButtonItem alloc] initWithImage:minimizeImage style:UIBarButtonItemStylePlain target:self action:@selector(minimizeWindow)];
    minimizeButton.tintColor = [UIColor systemYellowColor];
    
    NSString *maximizeImageName = _isMaximized ? @"arrow.down.right.and.arrow.up.left.circle" : @"arrow.up.left.and.arrow.down.right.circle";
    UIImage *maximizeImage = [UIImage systemImageNamed:maximizeImageName];
    UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    maximizeImage = [maximizeImage imageWithConfiguration:maximizeConfig];
    self.maximizeButton = [[UIBarButtonItem alloc] initWithImage:maximizeImage style:UIBarButtonItemStylePlain target:self action:@selector(maximizeWindow)];
    self.maximizeButton.tintColor = [UIColor systemGreenColor];
    
    UIImage *closeImage = [UIImage systemImageNamed:@"xmark.circle"];
    UIImageConfiguration *closeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
    closeImage = [closeImage imageWithConfiguration:closeConfig];
    UIBarButtonItem *closeButton = [[UIBarButtonItem alloc] initWithImage:closeImage style:UIBarButtonItemStylePlain target:self action:@selector(closeWindow)];
    closeButton.tintColor = [UIColor systemRedColor];
    
    NSArray *barButtonItems = @[closeButton, self.maximizeButton, minimizeButton];
    if([self bottomWindowBarEnabled]) {
        // resize handle overlaps the close button, so put the buttons on the left
        self.navigationItem.leftBarButtonItems = barButtonItems;
    } else {
        self.navigationItem.rightBarButtonItems = barButtonItems;
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
    });

    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)setupDecoratedView {
    CGFloat navBarHeight = 44;
    BOOL isLandscape = UIInterfaceOrientationIsLandscape(UIApp.statusBarOrientation);
    CGRect frame = CGRectMake(0, 0, isLandscape ? 480 : 320, (isLandscape ? 320 : 480) + navBarHeight);
    CGPoint rootViewCenter = self.view.superview.center;
    frame.origin = CGPointMake(rootViewCenter.x - frame.size.width / 2, rootViewCenter.y - frame.size.height / 2);
    
    if(_isMaximized) {
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        // save origin as normalized coordinates
        frame.origin.x /= maxFrame.size.width;
        frame.origin.y /= maxFrame.size.height;
        self.originalFrame = frame;
    } else {
        self.view.frame = frame;
    }
    
    // Navigation bar
    UINavigationBar *navigationBar = [[UINavigationBar alloc] initWithFrame:CGRectMake(0, 0, self.view.frame.size.width, navBarHeight)];
    navigationBar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UINavigationItem *navigationItem = [[UINavigationItem alloc] initWithTitle:self.title];
    navigationBar.items = @[navigationItem];
    
    self.view.axis = UILayoutConstraintAxisVertical;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    self.view.layer.cornerRadius = 10;
    self.view.layer.masksToBounds = YES;

    self.navigationBar = navigationBar;
    self.navigationItem = navigationBar.items.firstObject;
    if (!self.navigationBar.superview) {
        [self.view addArrangedSubview:self.navigationBar];
    }
    
    CGRect contentFrame = CGRectMake(0, 0, self.view.frame.size.width, self.view.frame.size.height - navBarHeight);
    UIView *fixedPositionContentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    if([self bottomWindowBarEnabled]) {
        [self.view insertArrangedSubview:fixedPositionContentView atIndex:0];
    } else {
        [self.view addArrangedSubview:fixedPositionContentView];
    }
    [self.view sendSubviewToBack:fixedPositionContentView];
    
    self.contentView = [[UIView alloc] initWithFrame:contentFrame];
    self.contentView.layer.anchorPoint = self.contentView.layer.position = CGPointMake(0, 0);
    self.contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [fixedPositionContentView addSubview:self.contentView];
    
    UIPanGestureRecognizer *moveGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(moveWindow:)];
    moveGesture.minimumNumberOfTouches = 1;
    moveGesture.maximumNumberOfTouches = 1;
    [self.navigationBar addGestureRecognizer:moveGesture];

    // Resize handle (idea stolen from Notes debugging window)
    UIPanGestureRecognizer *resizeGesture = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)];
    resizeGesture.minimumNumberOfTouches = 1;
    resizeGesture.maximumNumberOfTouches = 1;
    self.resizeHandle = [[ResizeHandleView alloc] initWithFrame:CGRectMake(self.view.frame.size.width - navBarHeight, self.view.frame.size.height - navBarHeight, navBarHeight, navBarHeight)];
    self.resizeHandle.alpha = _isMaximized ? 0.0 : 1.0;
    [self.resizeHandle addGestureRecognizer:resizeGesture];
    [self.view addSubview:self.resizeHandle];

    // v56: top drag pill to move the window when the window bar
    // is hidden on stage (Zoe: 没法移).
    self.dragPill = [[UIView alloc] initWithFrame:CGRectMake(
        (self.view.frame.size.width - 72) / 2, self.view.frame.size.height - 26, 72, 22)];
    self.dragPill.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin |
        UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin;
    UIView *pillBar = [[UIView alloc] initWithFrame:CGRectMake(18, 8, 36, 5)];
    pillBar.backgroundColor = [UIColor.labelColor colorWithAlphaComponent:0.35];
    pillBar.layer.cornerRadius = 2.5;
    [self.dragPill addSubview:pillBar];
    UIPanGestureRecognizer *dragGesture = [[UIPanGestureRecognizer alloc]
        initWithTarget:self action:@selector(moveWindow:)];
    [self.dragPill addGestureRecognizer:dragGesture];
    [self.view addSubview:self.dragPill];

    // v59: bottom-left dot, mirror of resize arc — tap resets
    // window size/position to stage default (Zoe).
    self.resetDot = [UIButton buttonWithType:UIButtonTypeSystem];
    self.resetDot.frame = CGRectMake(0, self.view.frame.size.height - 44, 44, 44);
    self.resetDot.autoresizingMask = UIViewAutoresizingFlexibleRightMargin |
        UIViewAutoresizingFlexibleTopMargin;
    // Mirror arc of the resize handle (Zoe: 做和右下角一样).
    CAShapeLayer *arc = [CAShapeLayer layer];
    UIBezierPath *path = [UIBezierPath bezierPathWithArcCenter:CGPointMake(23, 21)
        radius:16 startAngle:M_PI_2 endAngle:M_PI clockwise:YES];
    arc.path = path.CGPath;
    arc.fillColor = UIColor.clearColor.CGColor;
    arc.strokeColor = [UIColor.labelColor colorWithAlphaComponent:0.55].CGColor;
    arc.lineWidth = 3;
    arc.lineCap = kCALineCapRound;
    [self.resetDot.layer addSublayer:arc];
    [self.resetDot addTarget:self action:@selector(resetWindowFrame)
            forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:self.resetDot];
    // v69: native traffic-light capsule, bottom-left (Zoe A).
    self.trafficCapsule = [[UIView alloc] initWithFrame:CGRectMake(8, self.view.frame.size.height - 92, 86, 36)];
    self.trafficCapsule.autoresizingMask = UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleTopMargin;
    self.trafficCapsule.backgroundColor = [UIColor colorWithWhite:0.22 alpha:0.88];
    self.trafficCapsule.layer.cornerRadius = 18;
    NSArray *colors = @[UIColor.systemRedColor, UIColor.systemYellowColor, UIColor.systemGreenColor];
    NSArray *actions = @[@"closeWindow", @"minimizeWindow", @"maximizeWindow"];
    for (NSInteger i = 0; i < 3; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(8 + i * 26, 6, 24, 24);
        b.backgroundColor = colors[i];
        b.layer.cornerRadius = 12;
        [b addTarget:self action:NSSelectorFromString(actions[i]) forControlEvents:UIControlEventTouchUpInside];
        [self.trafficCapsule addSubview:b];
    }
    [self.view addSubview:self.trafficCapsule];

    
    self.view.layer.borderWidth = 0.0;
    // v42: no white border like native cards — shadow separates.
    self.view.layer.shadowColor = UIColor.blackColor.CGColor;
    self.view.layer.shadowOpacity = 0.35;
    self.view.layer.shadowRadius = 18;
    self.view.layer.shadowOffset = CGSizeMake(0, 6);
    
    [self addChildViewController:_appSceneVC];
    [self.view insertSubview:_appSceneVC.view atIndex:0];
    _appSceneVC.view.translatesAutoresizingMaskIntoConstraints = NO;
    
    [self updateVerticalConstraints];
    [NSLayoutConstraint activateConstraints:@[
        [_appSceneVC.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [_appSceneVC.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor]
    ]];
    
    
    NSUserDefaults *defaults = NSUserDefaults.lcSharedDefaults;

    [defaults addObserver:self forKeyPath:@"LCMultitaskBottomWindowBar" options:NSKeyValueObservingOptionNew context:NULL];
    [self updateOriginalFrame];
}


// Stolen from UIKitester
- (UIView *)scaleSliderViewWithTitle:(NSString *)title min:(CGFloat)minValue max:(CGFloat)maxValue value:(CGFloat)initialValue stepInterval:(CGFloat)step {
    UIView *containerView = [[UIView alloc] init];
    containerView.translatesAutoresizingMaskIntoConstraints = NO;
    containerView.exclusiveTouch = YES;

    UIStackView *stackView = [[UIStackView alloc] init];
    stackView.axis = UILayoutConstraintAxisVertical;
    stackView.spacing = 0.0;
    stackView.translatesAutoresizingMaskIntoConstraints = NO;
    [containerView addSubview:stackView];
    
    [NSLayoutConstraint activateConstraints:@[
        [stackView.topAnchor constraintEqualToAnchor:containerView.topAnchor constant:10.0],
        [stackView.bottomAnchor constraintEqualToAnchor:containerView.bottomAnchor constant:-8.0],
        [stackView.leadingAnchor constraintEqualToAnchor:containerView.leadingAnchor constant:16.0],
        [stackView.trailingAnchor constraintEqualToAnchor:containerView.trailingAnchor constant:-16.0]
    ]];
    
    UILabel *label = [[UILabel alloc] init];
    label.text = title;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.font = [UIFont boldSystemFontOfSize:12.0];
    [stackView addArrangedSubview:label];
    
    _UIPrototypingMenuSlider *slider = [[_UIPrototypingMenuSlider alloc] init];
    slider.minimumValue = minValue;
    slider.maximumValue = maxValue;
    slider.value = initialValue;
    slider.stepSize = step;
    
    NSLayoutConstraint *sliderHeight = [slider.heightAnchor constraintEqualToConstant:40.0];
    sliderHeight.active = YES;
    
    [stackView addArrangedSubview:slider];
    
    [slider addTarget:self action:@selector(scaleSliderChanged:) forControlEvents:UIControlEventValueChanged];
    
    return containerView;
}

// MARK: - Window state / scale settings (enhanced parity)
//
// The enhanced build persists each window (czfSaveWindowState /
// czfApplySavedWindowStateIfNeeded) and scales it
// (czfApplyInitialScaleRatio / czfApplyAdaptiveScaleRatio). The same
// three settings drive it here: LCRememberWindowPosition,
// LCDefaultWindowScale, LCAdaptiveWindowScale. All three live in the
// App Group suite (lcSharedDefaults).

- (BOOL)multitaskBoolSetting:(NSString *)key defaultValue:(BOOL)def {
    NSUserDefaults *defaults = [NSUserDefaults lcSharedDefaults];
    if ([defaults objectForKey:key] == nil) return def;
    return [defaults boolForKey:key];
}

- (double)multitaskDoubleSetting:(NSString *)key defaultValue:(double)def {
    NSUserDefaults *defaults = [NSUserDefaults lcSharedDefaults];
    if ([defaults objectForKey:key] == nil) return def;
    return [defaults doubleForKey:key];
}

// 记住窗口位置: the saved geometry for one app, keyed by bundle id
// inside the App Group dict "LCWindowGeometry". The origin is
// normalised (0..1 of the fullscreen size) so the position survives
// rotation and different screen sizes; the size is absolute points.
- (NSDictionary *)savedWindowGeometry {
    if (![self multitaskBoolSetting:@"LCRememberWindowPosition" defaultValue:YES]) return nil;
    NSString *bundleId = self.appSceneVC.bundleId;
    if (bundleId.length == 0) return nil;
    NSDictionary *all = [[NSUserDefaults lcSharedDefaults] dictionaryForKey:@"LCWindowGeometry"];
    NSDictionary *geometry = all[bundleId];
    if (![geometry isKindOfClass:[NSDictionary class]]) return nil;
    return geometry;
}

- (BOOL)bottomWindowBarEnabled {
    id value = [NSUserDefaults.lcSharedDefaults objectForKey:@"LCMultitaskBottomWindowBar"];
    return value == nil ? YES : [value boolValue];
}

- (void)saveWindowGeometry {
    // v80: never persist stage centre frame over desktop/split
    // geometry (Zoe: 记住窗口位置与手势记录冲突).
    if (self.isOnStage) return;
    if (![self multitaskBoolSetting:@"LCRememberWindowPosition" defaultValue:YES]) return;
    NSString *bundleId = self.appSceneVC.bundleId;
    if (bundleId.length == 0) return;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    if (maxFrame.size.width <= 0 || maxFrame.size.height <= 0) return;
    // Maximised: save the pre-maximise windowed frame (originalFrame,
    // whose origin is already normalised) plus the maximised flag.
    // Windowed: save the current frame with a normalised origin.
    CGFloat ox, oy, w, h;
    if (self.isMaximized) {
        ox = self.originalFrame.origin.x;
        oy = self.originalFrame.origin.y;
        w = self.originalFrame.size.width;
        h = self.originalFrame.size.height;
    } else {
        ox = self.view.frame.origin.x / maxFrame.size.width;
        oy = self.view.frame.origin.y / maxFrame.size.height;
        w = self.view.frame.size.width;
        h = self.view.frame.size.height;
    }
    NSDictionary *geometry = @{
        @"ox": @(ox), @"oy": @(oy), @"w": @(w), @"h": @(h),
        @"maximized": @(self.isMaximized)
    };
    NSUserDefaults *defaults = [NSUserDefaults lcSharedDefaults];
    NSMutableDictionary *all = [[defaults dictionaryForKey:@"LCWindowGeometry"] mutableCopy];
    if (!all) all = [NSMutableDictionary dictionary];
    all[bundleId] = geometry;
    [defaults setObject:all forKey:@"LCWindowGeometry"];
}

- (void)applySavedWindowGeometry:(NSDictionary *)geometry {
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    if (maxFrame.size.width <= 0 || maxFrame.size.height <= 0) return;
    CGFloat w = MIN([geometry[@"w"] doubleValue], maxFrame.size.width);
    CGFloat h = MIN([geometry[@"h"] doubleValue], maxFrame.size.height);
    CGFloat ox = [geometry[@"ox"] doubleValue];
    CGFloat oy = [geometry[@"oy"] doubleValue];
    self.originalFrame = CGRectMake(ox, oy, w, h);
    if (!self.isMaximized) {
        self.view.frame = CGRectMake(ox * maxFrame.size.width, oy * maxFrame.size.height, w, h);
    }
}

// 默认缩放比例: new windows open at this scale (default 100%).
// 自适应缩放比例: when on, the scale is the window width /
// fullscreen width ratio instead (recomputed on resize, maximise
// and restore), so the whole interface scales into the window.
- (void)applyInitialScaleRatio {
    CGFloat ratio;
    if ([self multitaskBoolSetting:@"LCAdaptiveWindowScale" defaultValue:YES]) {
        ratio = [self adaptiveScaleRatio];
    } else {
        double percent = [self multitaskDoubleSetting:@"LCDefaultWindowScale" defaultValue:100];
        ratio = (CGFloat)(percent / 100.0);
        ratio = MAX(0.5, MIN(2.0, ratio));
    }
    self.scaleRatio = ratio;
    self.appSceneVC.scaleRatio = ratio;
}

- (CGFloat)adaptiveScaleRatio {
    CGFloat fullscreenWidth = self.view.window.frame.size.width;
    if (fullscreenWidth <= 0) fullscreenWidth = UIScreen.mainScreen.bounds.size.width;
    if (fullscreenWidth <= 0) return 1.0;
    CGFloat ratio = self.view.frame.size.width / fullscreenWidth;
    return MAX(0.2, MIN(1.0, ratio));
}

- (void)applyScaleRatio:(CGFloat)ratio {
    self.scaleRatio = ratio;
    self.appSceneVC.scaleRatio = ratio;
    if (self.appSceneVC.usesHostingControllerAPI) {
        self.appSceneVC.contentView.transform = CGAffineTransformMakeScale(ratio, ratio);
    } else {
        self.appSceneVC.contentView.layer.sublayerTransform = CATransform3DMakeScale(ratio, ratio, 1.0);
    }
    __weak typeof(self) weakSelf = self;
    [self.appSceneVC updateFrameWithSettingsBlock:^(UIMutableApplicationSceneSettings *settings) {
        if (weakSelf.isMaximized) {
            [weakSelf updateMaximizedSafeAreaWithSettings:settings];
        } else {
            // it seems some apps don't honor these settings so we don't cover the top of the app
            settings.peripheryInsets = UIEdgeInsetsZero;
            settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
        }
    }];
}

- (void)applyAdaptiveScaleRatio {
    [self applyScaleRatio:[self adaptiveScaleRatio]];
}

// Re-apply the scale policy for the current frame: adaptive on
// means recompute the ratio from the frame; adaptive off means the
// default scale already applied at creation stays.
- (void)applyScalePolicyForCurrentFrame {
    if ([self multitaskBoolSetting:@"LCAdaptiveWindowScale" defaultValue:YES]) {
        [self applyAdaptiveScaleRatio];
    }
}

// MARK: - Maximise / Dock collapse

// 最大化时收起快捷栏: collapse the Dock when a window is maximised;
// the flag remembers that this window did it, so the Dock is only
// expanded again when the last maximised window is restored.
- (void)collapseDockForMaximizedWindowIfNeeded {
    if (![self multitaskBoolSetting:@"LCMaximizeCollapseDock" defaultValue:YES]) return;
    MultitaskDockManager *dock = MultitaskDockManager.shared;
    if (dock.isCollapsed) return;
    dock.isCollapsed = YES;
    self.collapsedDockForMaximize = YES;
    [dock notifyDockCollapseChanged];
}

- (void)restoreDockAfterMaximizedWindowIfNeeded {
    if (!self.collapsedDockForMaximize) return;
    self.collapsedDockForMaximize = NO;
    // Another window may still be maximised; only expand the Dock
    // when none is.
    for (UIView *subview in MultitaskDockManager.shared.windowHostingView.subviews) {
        DecoratedAppSceneViewController *vc = (DecoratedAppSceneViewController *)subview._viewDelegate;
        if (vc != self && [vc isKindOfClass:[DecoratedAppSceneViewController class]] && vc.isMaximized) {
            return;
        }
    }
    MultitaskDockManager *dock = MultitaskDockManager.shared;
    dock.isCollapsed = NO;
    [dock notifyDockCollapseChanged];
}

- (void)scaleSliderChanged:(_UIPrototypingMenuSlider *)slider {
    [self applyScaleRatio:slider.value];
}

- (void)closeWindow {
    if (self.isOnStage) {
        self.isOnStage = NO;
        if (self.stageExitHandler) self.stageExitHandler(2);
    }
    _isAppTerminationRequested = true;
    // 记住窗口位置: persist the window before it goes away.
    [self saveWindowGeometry];
    // A closed window is no longer minimised: drop its minimise
    // records (list entry + auto-close timestamp).
    NSString *closedBundleId = self.appSceneVC.bundleId;
    if (closedBundleId.length > 0) {
        NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
        NSMutableArray *minimised = [[sharedDefaults arrayForKey:@"LCMinimizedAppBundlePaths"] mutableCopy];
        if (minimised) {
            [minimised removeObject:closedBundleId];
            [sharedDefaults setObject:minimised forKey:@"LCMinimizedAppBundlePaths"];
        }
        NSMutableDictionary *minimisedAt = [[sharedDefaults dictionaryForKey:@"LCMinimizedAtTimestamps"] mutableCopy];
        if (minimisedAt) {
            [minimisedAt removeObjectForKey:closedBundleId];
            [sharedDefaults setObject:minimisedAt forKey:@"LCMinimizedAtTimestamps"];
        }
    }
    if([_appSceneVC isAppRunning]) {
        [_appSceneVC terminate];
    } else {
        [self appSceneVCAppDidExit:self.appSceneVC];
    }
}

- (void)minimizeWindow {
    if (self.view.hidden) return;
    if (self.isOnStage) {
        self.isOnStage = NO;
        if (self.stageExitHandler) self.stageExitHandler(1);
    }
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
        self.view.transform = CGAffineTransformMakeScale(0.1, 0.1);
    } completion:^(BOOL finished) {
        if (!finished) return;
        self.view.hidden = YES;
        self.view.transform = CGAffineTransformIdentity;
        [self.view.superview sendSubviewToBack:self.view];
        // Record that this guest was minimised, so its keep-alive
        // module can skip it while "save power when minimised" is on
        // in Settings. The entry is cleared when the window is
        // brought back (see MultitaskDockView.animateViewAppearance).
        NSString *minimisedBundleId = self.appSceneVC.bundleId;
        if (minimisedBundleId.length > 0) {
            NSUserDefaults *sharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:[LCSharedUtils appGroupID]];
            NSMutableArray *minimised = [[sharedDefaults arrayForKey:@"LCMinimizedAppBundlePaths"] mutableCopy];
            if (!minimised) minimised = [NSMutableArray array];
            if (![minimised containsObject:minimisedBundleId]) {
                [minimised addObject:minimisedBundleId];
                [sharedDefaults setObject:minimised forKey:@"LCMinimizedAppBundlePaths"];
            }
            // Minimise auto-close: record when this window was
            // minimised, so MultitaskDockManager can close it once it
            // has been left alone longer than the chosen time (see
            // closeExpiredMinimizedWindows). Cleared when the window
            // is brought back or closed.
            NSMutableDictionary *minimisedAt = [[sharedDefaults dictionaryForKey:@"LCMinimizedAtTimestamps"] mutableCopy];
            if (!minimisedAt) minimisedAt = [NSMutableDictionary dictionary];
            minimisedAt[minimisedBundleId] = @([[NSDate date] timeIntervalSince1970]);
            [sharedDefaults setObject:minimisedAt forKey:@"LCMinimizedAtTimestamps"];
        }
    }];
}

- (void)minimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.alpha = 0;
    } completion:^(BOOL finished) {
        self.view.hidden = YES;
    }];
}

- (void)unminimizeWindowPiP {
    [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.hidden = NO;
        self.view.alpha = 1;
    } completion:nil];
}

- (void)maximizeWindow {
    // Maximising from the stage title bar leaves Stage Manager:
    // take the rail down, then expand as usual. (enterStage uses
    // this same method to un-maximise, with isOnStage already set
    // but stageEntering suppressing the exit callback.)
    if (self.isOnStage && !self.isMaximized && !self.stageEntering) {
        self.isOnStage = NO;
        if (self.stageExitHandler) self.stageExitHandler(0);
    }
    void (^updateSettingsBlock)(UIMutableApplicationSceneSettings *settings);
    
    [self.view layoutIfNeeded];
    if (self.isMaximized) {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateWindowedFrameWithSettings:settings];
        };
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
        // Flip synchronously: anything reading isMaximized during
        // the shrink (stage entry, title-bar refresh) must already
        // see windowed, not fullscreen.
        self.isMaximized = NO;
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            self.view.frame = newFrame;
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 1;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            // v38: scale content with the frame, not after it —
            // completion-only scaling showed content shrinking
            // visibly inside the already-small window (Zoe).
            [self applyScalePolicyForCurrentFrame];
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            [self restoreDockAfterMaximizedWindowIfNeeded];
            UIImage *maximizeImage = [UIImage systemImageNamed:@"arrow.up.left.and.arrow.down.right.circle"];
            UIImageConfiguration *maximizeConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [maximizeImage imageWithConfiguration:maximizeConfig];
        }];
    } else {
        updateSettingsBlock = ^(UIMutableApplicationSceneSettings *settings) {
            [self updateMaximizedFrameWithSettings:settings];
        };
        [self updateOriginalFrame];
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        [UIView animateWithDuration:0.3 delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            // v55: expand from current position, no jump to centre first (Zoe).
            self.view.frame = maxFrame;
            self.isMaximized = YES;
            [self updateVerticalConstraints];
            // 最大化时收起快捷栏: collapse the Dock while maximised.
            [self collapseDockForMaximizedWindowIfNeeded];
            
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 0;
            
            [self.appSceneVC updateSettingsWithBlock:updateSettingsBlock];
            [self applyScalePolicyForCurrentFrame];
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            UIImage *restoreImage = [UIImage systemImageNamed:@"arrow.down.right.and.arrow.up.left.circle"];
            UIImageConfiguration *restoreConfig = [UIImageSymbolConfiguration configurationWithPointSize:16.0 weight:UIImageSymbolWeightMedium];
            self.maximizeButton.image = [restoreImage imageWithConfiguration:restoreConfig];
        }];
    }
}


// MARK: - Stage Manager

- (void)clearStageState {
    self.isOnStage = NO;
    self.stageEntering = NO;
    self.stageExitHandler = nil;
    [self updateVerticalConstraints];
}

- (void)enterStageWithFrame:(CGRect)frame {
    if (!self.isOnStage) {
        self.stageWasMaximized = self.isMaximized;
        self.stagePreviousFrame = self.view.frame;
    }
    self.isOnStage = YES;
    // v38: hide window bar synchronously before showing, else
    // the three buttons flash once on stage entry (Zoe).
    if (![NSUserDefaults.lcSharedDefaults boolForKey:@"LCStageShowWindowBar"]) {
        self.navigationBar.hidden = YES;
        self.navigationBar.alpha = 0;
    }
    self.view.hidden = NO;
    self.view.alpha = 1;
    self.view.transform = CGAffineTransformIdentity;
    if (self.isMaximized) {
        // Un-maximise into the stage rect: originalFrame is the
        // restore target maximizeWindow animates to, with a
        // normalised origin.
        CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
        if (maxFrame.size.width > 0 && maxFrame.size.height > 0) {
            self.originalFrame = CGRectMake(frame.origin.x / maxFrame.size.width,
                                            frame.origin.y / maxFrame.size.height,
                                            frame.size.width, frame.size.height);
        }
        self.stageEntering = YES;
        [self maximizeWindow];
        self.stageEntering = NO;
    } else {
        [UIView animateWithDuration:0.32 delay:0
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:^{
            self.view.frame = frame;
            self.view.layer.borderWidth = 0;
            self.resizeHandle.alpha = 1;
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            [self updateOriginalFrame];
            [self applyScalePolicyForCurrentFrame];
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateWindowedFrameWithSettings:settings];
            }];
        }];
    }
    [self updateVerticalConstraints];
}

- (void)exitStageRestore {
    if (!self.isOnStage) return;
    self.isOnStage = NO;
    self.stageExitHandler = nil;
    // A window swapped into centre from the rail may have lost
    // its pre-stage maximised state (it was centre/minimised
    // before); with 默认最大化 on, leaving stage still means
    // fullscreen, not stranded as a small window (Zoe, v34).
    BOOL launchMaximized = [NSUserDefaults.lcUserDefaults objectForKey:@"LCLaunchMultitaskMaximized"] == nil
        ? YES : [NSUserDefaults.lcUserDefaults boolForKey:@"LCLaunchMultitaskMaximized"];
    BOOL restoreMaximized = self.stageWasMaximized || launchMaximized;
    if (restoreMaximized) {
        if (!self.isMaximized) {
            [self maximizeWindow];
        } else {
            // v86: already flagged maximised but frame is stage
            // small/square — force fullscreen frame + hide bar.
            CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
            [UIView animateWithDuration:0.3 animations:^{
                self.view.frame = maxFrame;
                [self updateVerticalConstraints];
                [self applyScalePolicyForCurrentFrame];
                [self.view layoutIfNeeded];
            }];
        }
    } else {
        CGRect target = self.stagePreviousFrame;
        [UIView animateWithDuration:0.32 delay:0
                            options:UIViewAnimationOptionCurveEaseInOut
                         animations:^{
            self.view.frame = target;
            [self.view layoutIfNeeded];
        } completion:^(BOOL finished) {
            [self updateOriginalFrame];
            [self applyScalePolicyForCurrentFrame];
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateWindowedFrameWithSettings:settings];
            }];
        }];
    }
}

- (void)appSceneVCAppDidExit:(AppSceneViewController*)vc {
    // 记住窗口位置: also persist here, so a window that exits on its
    // own (crash / terminate) is remembered too.
    [self saveWindowGeometry];
    BOOL skipTerminationScreen = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCSkipTerminatedScreen"];
    BOOL isManual = _isAppTerminationRequested;
    if(isManual || skipTerminationScreen) {
        
        MultitaskDockManager *dock = [MultitaskDockManager shared];
        [dock removeRunningApp:self.dataUUID];
        
        self.view.layer.masksToBounds = NO;
        [UIView transitionWithView:self.view duration:0.4 options:UIViewAnimationOptionTransitionCurlUp animations:^{
            self.view.hidden = YES;
        } completion:^(BOOL b){
            [self.view removeFromSuperview];
        }];
        
        if(skipTerminationScreen) {
            [MultitaskRelaunchManager scheduleRelaunchIfNeededWithBundleId:self.appSceneVC.bundleId dataUUID:self.dataUUID isManualTermination:isManual];
        }
    } else {
        UILabel *label = [[UILabel alloc] initWithFrame:self.view.bounds];
        label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        label.lineBreakMode = NSLineBreakByWordWrapping;
        label.numberOfLines = 0;
        label.text = NSLocalizedString(@"lc.multitaskAppWindow.appTerminated", @"");
        label.textAlignment = NSTextAlignmentCenter;
        [self.view insertSubview:label atIndex:0];
    }
}

- (void)appSceneVC:(AppSceneViewController*)vc didInitializeWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if(error) {
            [vc appTerminationCleanUp];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"lc.common.error".loc message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.ok".loc style:UIAlertActionStyleCancel handler:nil]];
            [alert addAction:[UIAlertAction actionWithTitle:@"lc.common.copy".loc style:UIAlertActionStyleDefault handler:^(UIAlertAction * _Nonnull action) {
                UIPasteboard.generalPasteboard.string = error.localizedDescription;
            }]];
            [self presentViewController:alert animated:YES completion:nil];
        } else {
            self.pid = vc.pid;
            [self updateOriginalFrame];
            if (self.pidAvailableHandler) {
                self.pidAvailableHandler(@(self.pid), nil);
            }
        }
    });
}

- (void)appSceneVCWillActivateScene:(AppSceneViewController *)vc {
    // Set up initial settings such as frame, safe area, etc
    [self appSceneVC:vc didUpdateFromSettings:vc.presenter.scene.settings.mutableCopy transitionContext:nil lifecycleActionType:0];
}

- (void)appSceneVC:(AppSceneViewController*)vc didUpdateFromSettings:(UIMutableApplicationSceneSettings *)baseSettings transitionContext:(id)newContext lifecycleActionType:(uint32_t)actionType {
    [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
        settings.userInterfaceStyle = baseSettings.userInterfaceStyle;
        settings.interfaceOrientation = baseSettings.interfaceOrientation;
        settings.deviceOrientation = baseSettings.deviceOrientation;
        settings.foreground = YES;
        
        if(self.isMaximized) {
            [self updateMaximizedFrameWithSettings:settings];
        } else {
            [self updateWindowedFrameWithSettings:settings];
        }
        CGRect newFrame = CGRectMake(0, 0, self.view.bounds.size.width, self.view.bounds.size.height - self.navigationBar.frame.size.height/self.scaleRatio);
        
        if(UIInterfaceOrientationIsLandscape(baseSettings.interfaceOrientation)) {
            settings.frame = CGRectMake(0, 0, newFrame.size.height, newFrame.size.width);
        } else {
            settings.frame = CGRectMake(0, 0, newFrame.size.width, newFrame.size.height);
        }
    }];
}

- (void)adjustNavigationBarButtonSpacingWithNegativeSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    if (!self.navigationBar) return;
    [self findAndAdjustButtonBarStackView:self.navigationBar withSpacing:spacing rightMargin:margin];
}

- (void)findAndAdjustButtonBarStackView:(UIView *)view withSpacing:(CGFloat)spacing rightMargin:(CGFloat)margin {
    for (UIView *subview in view.subviews) {
        if ([subview isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            if ([subview respondsToSelector:@selector(setSpacing:)]) {
                [(_UIButtonBarStackView *)subview setSpacing:spacing];
            }
            
            if (subview.superview) {
                for (NSLayoutConstraint *constraint in subview.superview.constraints) {
                    if ((constraint.firstItem == subview && constraint.firstAttribute == NSLayoutAttributeTrailing) ||
                        (constraint.secondItem == subview && constraint.secondAttribute == NSLayoutAttributeTrailing)) {
                        constraint.constant = (constraint.firstItem == subview) ? -margin : margin;
                        break;
                    }
                }
                
                [subview setNeedsLayout];
                [subview.superview setNeedsLayout];
            }
            
            return;
        }
        
        [self findAndAdjustButtonBarStackView:subview withSpacing:spacing rightMargin:margin];
    }
}


- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [change[NSKeyValueChangeNewKey] boolValue];
        if(bottomWindowBar) {
            self.navigationItem.leftBarButtonItems = self.navigationItem.rightBarButtonItems;
            self.navigationItem.rightBarButtonItems = nil;
            [self.view addArrangedSubview:self.navigationBar];
        } else {
            self.navigationItem.rightBarButtonItems = self.navigationItem.leftBarButtonItems;
            self.navigationItem.leftBarButtonItems = nil;
            [self.view insertArrangedSubview:self.navigationBar atIndex:0];
        }
        
        [self updateVerticalConstraints];
        [self adjustNavigationBarButtonSpacingWithNegativeSpacing:-8.0 rightMargin:-4.0];
        
        if(_isMaximized) {
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [self updateMaximizedFrameWithSettings:settings];
            }];
        }
        [self.view layoutIfNeeded];
    }];
}

- (void)resetWindowFrame {
    if (_isMaximized || !self.view.window) return;
    CGRect bounds = self.view.window.bounds;
    CGFloat width = MAX(220, bounds.size.width - 84);
    CGFloat height = width * bounds.size.height / bounds.size.width;
    CGRect frame = CGRectMake(72, MAX(self.view.window.safeAreaInsets.top + 8,
        (bounds.size.height - height) / 2), width, height);
    [UIView animateWithDuration:0.3 delay:0
        options:UIViewAnimationOptionCurveEaseInOut animations:^{
        self.view.frame = frame;
        [self applyScalePolicyForCurrentFrame];
        [self.view layoutIfNeeded];
    } completion:nil];
    [self updateOriginalFrame];
}

- (void)moveWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    self.view.center = CGPointMake(self.view.center.x + point.x, self.view.center.y + point.y);
    [self updateOriginalFrame];
    if (sender.state == UIGestureRecognizerStateEnded ||
        sender.state == UIGestureRecognizerStateCancelled) {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LCSplitChanged" object:nil];
    }
    // v76: drag to top/bottom edge = split half (zContainer idea).
    if (sender.state == UIGestureRecognizerStateEnded && self.view.window) {
        CGRect bounds = self.view.window.bounds;
        CGRect frame = self.view.frame;
        if (frame.origin.y < 40) {
            frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height / 2);
        } else if (CGRectGetMaxY(frame) > bounds.size.height - 110) {
            frame = CGRectMake(0, bounds.size.height / 2, bounds.size.width, bounds.size.height / 2);
        } else { return; }
        [UIView animateWithDuration:0.25 animations:^{ self.view.frame = frame; }];
        [self updateOriginalFrame];
        [self applyScalePolicyForCurrentFrame];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"LCSplitChanged" object:nil];
    }
}

- (void)resizeWindow:(UIPanGestureRecognizer*)sender {
    if(_isMaximized) return;
    
    CGPoint point = [sender translationInView:self.view];
    [sender setTranslation:CGPointZero inView:self.view];

    CGRect frame = self.view.frame;
    frame.size.width = MAX(50, frame.size.width + point.x);
    frame.size.height = MAX(50, frame.size.height + point.y);
    self.view.frame = frame;
    [self updateOriginalFrame];
    // 自适应缩放比例: recompute the ratio once the resize ends
    // (the footer promises a re-calculation after resizing).
    if (sender.state == UIGestureRecognizerStateEnded ||
        sender.state == UIGestureRecognizerStateCancelled) {
        [self applyScalePolicyForCurrentFrame];
        // v71: release after resize -> desktop window mode (Zoe).
        if (self.isOnStage && self.stageExitHandler) {
            void (^handler)(NSInteger) = self.stageExitHandler;
            self.isOnStage = NO;
            self.stageExitHandler = nil;
            handler(3);
            [self updateVerticalConstraints];
        }
    }
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesBegan:touches withEvent:event];
    // FIXME: how to bring view to front when touching the passthrough view?
    [self.view.superview bringSubviewToFront:self.view];
    // v16 always-on-top: a window coming forward must not cover
    // the Dock — re-assert the Dock above it.
    [MultitaskDockManager.shared bringDockToFront];
}

- (void)updateVerticalConstraints {
    // v51: hide the window bar synchronously, not inside the
    // 0.3s animation — it flashed during expand (Zoe).
    BOOL stageBarNow = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCStageShowWindowBar"];
    if ((self.isOnStage && !stageBarNow) ||
        (self.isMaximized && !self.isOnStage && !MultitaskDockManager.shared.isTaskbarOut)) {
        self.navigationBar.hidden = YES;
        self.navigationBar.alpha = 0;
    }
    [self.view layoutIfNeeded];
    [UIView animateWithDuration:0.3 animations:^{
        BOOL bottomWindowBar = [self bottomWindowBarEnabled];
        // v16: the title bar follows the DOCK, not a panel. Maximised
        // + Dock out = window fullscreen (title bar shown, so the
        // user sees the window controls while picking from the
        // Dock); maximised + Dock away = screen fullscreen (title
        // bar hidden); windowed = title bar always shown. The Dock
        // state is read LIVE here (isTaskbarOut), and the Dock
        // re-runs this method via refreshWindowTitleBars whenever
        // it opens or closes — no snapshot, no notification.
        // v36: stage centre has no window bar — gestures cover
        // it all (blank tap fullscreen, edge swipe desktop,
        // swipe-up below closes; Zoe). Windowed mode keeps it.
        BOOL stageBar = [NSUserDefaults.lcSharedDefaults boolForKey:@"LCStageShowWindowBar"];
        BOOL hideWindowBar = (self.isOnStage && !stageBar) || (self.isMaximized && !self.isOnStage && !MultitaskDockManager.shared.isTaskbarOut);
        // Resize triangle: windowed only, not fullscreen/stage.
        self.resizeHandle.alpha = self.isMaximized ? 0 : 1; // v71 arc back on stage
        self.resizeHandle.userInteractionEnabled = !self.isMaximized;
        self.dragPill.alpha = 0;
        self.dragPill.userInteractionEnabled = !self.isMaximized;
        self.resetDot.alpha = 0;
        self.resetDot.userInteractionEnabled = !self.isMaximized;
        BOOL desktopWindow = !self.isMaximized && !self.isOnStage;
        self.trafficCapsule.alpha = 0; // v75 original window bar (Zoe)
        self.trafficCapsule.userInteractionEnabled = NO;
        if (desktopWindow) [self.view bringSubviewToFront:self.trafficCapsule];
        CGFloat navBarHeight = hideWindowBar ? 0 : 44;
        self.navigationBar.alpha = hideWindowBar ? 0 : 1;
        self.navigationBar.hidden = hideWindowBar;
        
        // Update safe area insets. Never while entering stage:
        // isMaximized flips in the shrink animation completion,
        // and re-applying the maximised frame here snapped the
        // stage window back to fullscreen (Zoe, v33).
        if(self.isMaximized && !self.isOnStage) {
            self.appSceneVC.shouldSkipDebounceOnce = YES;
            __weak typeof(self) weakSelf = self;
            [self.appSceneVC updateSettingsWithBlock:^(UIMutableApplicationSceneSettings *settings) {
                [weakSelf updateMaximizedFrameWithSettings:settings];
            }];
        }
        
        [NSLayoutConstraint deactivateConstraints:self.activatedVerticalConstraints];
        if(bottomWindowBar) {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-navBarHeight],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        } else {
            self.activatedVerticalConstraints = @[
                [self.appSceneVC.view.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:navBarHeight],
                [self.appSceneVC.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
                [self.navigationBar.heightAnchor constraintEqualToConstant:navBarHeight]
            ];
        }
        [NSLayoutConstraint activateConstraints:self.activatedVerticalConstraints];

        [self.view layoutIfNeeded];
    }];
}

- (UIEdgeInsets)updateMaximizedSafeAreaWithSettings:(UIMutableApplicationSceneSettings *)settings {
    BOOL bottomWindowBar = [self bottomWindowBarEnabled];
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    if(self.navigationBar.hidden) {
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets = UIEdgeInsetsZero;
    } else if(bottomWindowBar) {
        // allow the control bar to overlap the bottom safe area
        safeAreaInsets.bottom = 0;
        settings.peripheryInsets = safeAreaInsets;
        safeAreaInsets.top = safeAreaInsets.left = safeAreaInsets.right = 0;
    } else {
        settings.peripheryInsets = UIEdgeInsetsMake(0, safeAreaInsets.left, safeAreaInsets.bottom, safeAreaInsets.right);
        safeAreaInsets.bottom = safeAreaInsets.left = safeAreaInsets.right = 0;
    }
    
    // scale peripheryInsets to match the scale ratio
    settings.peripheryInsets = UIEdgeInsetsMake(settings.peripheryInsets.top/_scaleRatio, settings.peripheryInsets.left/_scaleRatio, settings.peripheryInsets.bottom/_scaleRatio, settings.peripheryInsets.right/_scaleRatio);
    if(UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad) {
        UIInterfaceOrientation currentOrientation = UIApp.statusBarOrientation;
        if(UIInterfaceOrientationIsLandscape(currentOrientation)) {
            safeAreaInsets.top = 0;
        }
        settings.safeAreaInsetsPortrait = LCUIEdgeInsetsRotateToOrientation(settings.peripheryInsets, currentOrientation);

    } else {
        settings.safeAreaInsetsPortrait = UIEdgeInsetsMake(settings.peripheryInsets.top, settings.peripheryInsets.left, settings.peripheryInsets.bottom, settings.peripheryInsets.right);
    }
    
    safeAreaInsets.bottom = 0;
    return safeAreaInsets;
}

- (void)updateMaximizedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, [self updateMaximizedSafeAreaWithSettings:settings]);
    self.view.frame = maxFrame;
}

- (void)updateWindowedFrameWithSettings:(UIMutableApplicationSceneSettings *)settings {
    UIEdgeInsets safeAreaInsets = self.view.window.safeAreaInsets;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, safeAreaInsets);
    settings.peripheryInsets = UIEdgeInsetsZero;
    settings.safeAreaInsetsPortrait = UIEdgeInsetsZero;
    
    CGRect newFrame = CGRectMake(self.originalFrame.origin.x * maxFrame.size.width, self.originalFrame.origin.y * maxFrame.size.height, self.originalFrame.size.width, self.originalFrame.size.height);
    CGPoint center = self.view.center;
    CGRect frame = CGRectZero;
    frame.size.width = MIN(newFrame.size.width, maxFrame.size.width);
    frame.size.height = MIN(newFrame.size.height, maxFrame.size.height);
    CGFloat oobOffset = MAX(30, frame.size.width - 30);
    frame.origin.x = MAX(maxFrame.origin.x - oobOffset, MIN(CGRectGetMaxX(maxFrame) - frame.size.width + oobOffset, center.x - frame.size.width / 2));
    frame.origin.y = MAX(maxFrame.origin.y, MIN(center.y - frame.size.height / 2, CGRectGetMaxY(maxFrame) - frame.size.height));
    [UIView animateWithDuration:0.3 animations:^{
        self.view.frame = frame;
    }];
}

- (void)updateOriginalFrame {
    if(_isMaximized) return;
    CGRect maxFrame = UIEdgeInsetsInsetRect(self.view.window.frame, self.view.window.safeAreaInsets);
    // save origin as normalized coordinates
    self.originalFrame = CGRectMake(self.view.frame.origin.x / maxFrame.size.width, self.view.frame.origin.y / maxFrame.size.height, self.view.frame.size.width, self.view.frame.size.height);
}

@end
