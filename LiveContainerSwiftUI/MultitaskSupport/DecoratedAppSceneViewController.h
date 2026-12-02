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
- (void)updateVerticalConstraints;
@property(nonatomic, copy) void (^pidAvailableHandler)(NSNumber *pid, NSError *error);
@end

