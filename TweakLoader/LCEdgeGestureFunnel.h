//
//  LCEdgeGestureFunnel.h
//  LiveContainer (TweakLoader)
//
//  v19: guest-process edge-gesture funnel.
//
//  Why this exists: guest apps run as a remote FBScene in the
//  LiveProcess process — touches landing on a guest app never enter
//  the host LiveContainer process, so the host's window recognizers
//  (v14), the host sendEvent funnel (v15), the Dock's own edge
//  recognizer (v16/v17) and the host UIPan driving the Dock (v18)
//  all fail inside guest apps. The only place that sees those
//  touches is the guest process itself. This funnel lives in
//  TweakLoader.dylib, which is injected into every guest app, and
//  swizzles UIApplication sendEvent: there — the same place the
//  enhanced build puts its gesture engine (CZFDockGestureHandler /
//  CZFDockGestureFunnel in TweakLoader.dylib, REA report §2.2).
//
//  It only OBSERVES: the original sendEvent still delivers every
//  touch to the guest app normally. When an edge swipe matches the
//  Dock toggle / Show-Desktop toggle, or a tap lands while the Dock
//  is expanded, it posts a Darwin notification; the host
//  (LCEdgeGestureManager) subscribes and performs the action.
//  Darwin notifications only — never direct performSelector: on the
//  host (that only works when TweakLoader is also loaded into the
//  host process, which is not guaranteed).
//
//  Install is unconditional: TweakLoaderConstructor calls
//  LCEdgeGestureFunnelInstall() first, before any early return for
//  "no tweaks to load". The one guard is process identity: in the
//  host LiveContainer process (TweakLoader loaded into LiveContainer
//  itself) the host UIPan owns the gestures, so the funnel does not
//  install there — otherwise every host touch would double-fire.
//

#import <Foundation/Foundation.h>

/// Installs the guest-process edge-gesture funnel (once).
/// No-op in the host LiveContainer process (isLiveProcess == NO).
void LCEdgeGestureFunnelInstall(void);
