#import "FoundationPrivate.h"
#import "AppSceneViewController.h"

API_AVAILABLE(ios(16.0))
@interface DecoratedAppSceneViewController : UIViewController<AppSceneViewControllerDelegate>
@property(nonatomic) AppSceneViewController* appSceneVC;
@property(nonatomic) UIStackView *view;
@property(nonatomic) UINavigationBar *navigationBar;
@property(nonatomic) UINavigationItem *navigationItem;
@property(nonatomic) UIView *resizeHandle;
@property(nonatomic) UIView* contentView;

@property(nonatomic) BOOL isMaximized;
@property(nonatomic) CGFloat scaleRatio;
// v14: the window's dataUUID (== DockAppModel.appUUID), exposed
// readonly so Swift (LCEdgeGestureManager.currentWindowUUID) can
// resolve the frontmost window from the live view hierarchy via
// the view's _viewDelegate. The .m keeps the readwrite declaration
// in its class extension; this header only publishes the getter.
@property(nonatomic, readonly) NSString *dataUUID;
- (instancetype)initWindowName:(NSString*)windowName bundleId:(NSString*)bundleId dataUUID:(NSString*)dataUUID rootVC:(UIViewController*)rootVC;
- (void)minimizeWindow;
- (void)minimizeWindowPiP;
- (void)unminimizeWindowPiP;
// Exposed so Swift (MultitaskDockManager) can close a window that
// was left minimised longer than the auto-close time.
- (void)closeWindow;
- (void)maximizeWindow;
- (void)updateVerticalConstraints;
// Stage Manager (v31): the centre window stays live and operable.
// enterStageWithFrame shrinks this window to the stage centre rect
// (un-maximising first when needed); exitStageRestore puts it back
// the way it was before stage (maximised or its old windowed frame).
// stageExitHandler fires when the user maximises / minimises /
// closes this window from its title bar while it is on stage, so
// the stage rail can be taken down. Programmatic stage swaps clear
// isOnStage first and do not fire it.
@property(nonatomic) BOOL isOnStage;
// Reason: 0 maximise, 1 minimise, 2 close.
@property(nonatomic, copy) void (^stageExitHandler)(NSInteger reason);
- (void)enterStageWithFrame:(CGRect)frame;
- (void)exitStageRestore;
- (void)applyScalePolicyForCurrentFrame;
- (void)updateOriginalFrame;
- (void)syncWindowStateForCurrentFrame;
- (void)clearStageState;
@property(nonatomic, copy) void (^pidAvailableHandler)(NSNumber *pid, NSError *error);
@end

