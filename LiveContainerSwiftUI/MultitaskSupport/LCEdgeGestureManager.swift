//
//  LCEdgeGestureManager.swift
//  LiveContainerSwiftUI
//
//  Central edge-gesture manager (step 1 of the gesture rebuild,
//  retuned in v10 from the REA reverse-engineering report on the
//  enhanced build — see rea-enhanced-analysis.md §9).
//  Owns ONE UIPanGestureRecognizer on the key window and judges
//  every edge gesture twice: live, while the finger is still moving
//  (state .changed), and again at the end (state .ended, with the
//  larger, more conservative end classifier). One swipe fires at
//  most once (liveFired latch + 0.35 s lock).
//
//  Why a plain pan, not UIScreenEdgePanGestureRecognizer: the
//  Sources-panel outward flick can never trigger an edge-pan
//  recognizer, and the Dock's cleanup used to delete every edge-pan
//  recognizer on the key window. A plain pan is unaffected by that.
//
//  Rules (right-handed wording; every left/right direction mirrors
//  when LCEdgeSwipeLeftHanded is on — the mirror of the enhanced
//  build's default, which has no left-handed mode of its own):
//  - Edge zone is 44 pt (enhanced): a swipe counts as an edge
//    gesture when it starts within 44 pt of the edge. The 20 pt
//    inner zone is kept for the App-panel live trigger and for the
//    -3/-8 pt Sources end threshold (see below).
//  - The swipe must also start inside the vertical trigger band
//    (LCEdgeSwipeVerticalZone): full = whole edge height,
//    middle = y 55%-93% of the screen (default — the enhanced
//    build's hardcoded wide band), lower = y 70%-90% (narrow band).
//    A swipe starting outside the band is ignored entirely. This
//    setting is OUR OWN — the enhanced build has no trigger-zone
//    setting; its band is hardcoded.
//  - Live triggers (while swiping): switch inward 24 pt,
//    switch outward 6 pt, App-panel inward 30 pt (and the start
//    must be inside the 20 pt inner zone), Sources outward 6 pt
//    or a fast outward flick over 300 pt/s; drag from anywhere to
//    the switch edge = next window (travel over 50 pt, landing
//    within 30 pt of the edge). All distances are scaled by the
//    sensitivity of that gesture: low x1.5, medium x1.0 (the
//    enhanced build's own values), high x0.75.
//  - End classifier (if the live path did not fire): switch
//    inward 44 pt, switch outward 8 pt, App-panel inward 44 pt,
//    Sources outward 3 pt (8 pt when the swipe started more than
//    20 pt from the edge), same sensitivity scaling.
//  - Horizontal dominance: live 0.9 (1.5 when moving outward),
//    end 0.8 inward / 0.4 outward.
//  - Touch filtering (shouldReceive:): the recognizer must
//    sit on a UIWindow; a touch on a UIControl in the middle of
//    the screen (44 pt from either edge) belongs to the control;
//    touches on sliders / scrubbers / seek bars / progress views
//    never start a gesture (video progress bars are safe).
//  - Panel gestures are judged first and consume the swipe. While
//    a panel is open, no app switching happens (panel priority).
//  - Switch edge inward = previous running window, switch edge
//    outward = next running window; a drag starting anywhere that
//    ends at the switch edge = next window. With only ONE app
//    open, the switch gesture minimizes it instead of doing
//    nothing. Never launches an app that is not already running.
//  - If no gesture matched and the Dock is hidden, an inward
//    swipe from either edge (travel > 30 pt) reveals the Dock —
//    the Dock's old slide-back, now a fallback here. (The enhanced
//    build's "drag to edge = hide Dock" gesture stays removed:
//    Zoe chose the direct hide switch only, v5.)
//  - The yellow arc and the window-preview overview are NOT
//    rebuilt here — they belong to the LCFloatingMenu bead
//    plugin, not to the enhanced build's own gestures.
//
//  Settings are read live on every gesture, so a change in Settings
//  takes effect without relaunch. @AppStorage defaults are re-applied
//  here because UserDefaults.bool/double return false/0 for keys the
//  user never touched.
//

import UIKit

@objc class LCEdgeGestureManager: NSObject, UIGestureRecognizerDelegate {

    @objc static let shared = LCEdgeGestureManager()

    // MARK: - Settings keys

    private static let switchEnabledKey = "LCEdgeSwipeEnabled"
    private static let switchThresholdKey = "LCEdgeSwipeThreshold"
    private static let leftHandedKey = "LCEdgeSwipeLeftHanded"
    private static let verticalZoneKey = "LCEdgeSwipeVerticalZone"
    private static let lastWindowUUIDKey = "LCEdgeSwipeLastWindowUUID"

    /// Edge zone (points): a swipe counts as an edge gesture when
    /// it starts within this distance of the screen edge. 44 pt is
    /// the enhanced build's hardcoded edge zone (rea report §2.3.3).
    private static let edgeZone: CGFloat = 44
    /// Inner zone (points): the App-panel live trigger requires the
    /// swipe to start inside this zone, and the Sources end
    /// threshold switches between -3/-8 pt at this distance.
    /// Kept at 20 pt — the v1 grid-overshoot fix for panel swipes.
    private static let innerZone: CGFloat = 20
    /// Drag-to-edge: travel needed plus how close to the edge the
    /// swipe must land (enhanced: 50 pt travel, landing within
    /// 30 pt of the edge).
    private static let dragToEdgeTravel: CGFloat = 50
    private static let dragToEdgeLanding: CGFloat = 30
    /// Velocity trigger for the fast outward flick (enhanced:
    /// -300 pt/s). Only the Sources-panel outward flick uses it.
    private static let flickVelocity: CGFloat = 300
    private static let switchLockInterval: TimeInterval = 0.35

    /// Live trigger distances (points, before sensitivity scaling)
    /// — enhanced constants, rea report §2.3.3.
    private static let liveSwitchInward: CGFloat = 24
    private static let liveSwitchOutward: CGFloat = 6
    private static let livePanelInward: CGFloat = 30
    private static let livePanelOutward: CGFloat = 6
    /// End-classifier distances (points, before sensitivity scaling).
    private static let endSwitchInward: CGFloat = 44
    private static let endSwitchOutward: CGFloat = 8
    private static let endPanelInward: CGFloat = 44
    /// Sources end threshold: 3 pt when the swipe started inside
    /// the inner zone, 8 pt when it started further from the edge.
    private static let endPanelOutwardNear: CGFloat = 3
    private static let endPanelOutwardFar: CGFloat = 8

    // MARK: - State

    private var panRecognizer: UIPanGestureRecognizer?
    private weak var installedWindow: UIWindow?
    private var lockedUntil = Date.distantPast
    private var gestureStartPoint: CGPoint = .zero
    /// Set when the live (.changed) path already fired an action
    /// for the current swipe, so the .ended classifier does not
    /// fire a second one. One swipe = one action.
    private var liveFired = false

    /// UUID of the window the last switch landed on, persisted so the
    /// fallback order survives a relaunch.
    private var lastSwitchedUUID: String? {
        get { UserDefaults.standard.string(forKey: Self.lastWindowUUIDKey) }
        set {
            if let value = newValue {
                UserDefaults.standard.set(value, forKey: Self.lastWindowUUIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.lastWindowUUIDKey)
            }
        }
    }

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: UIWindow.didBecomeKeyNotification,
            object: nil)
    }

    // MARK: - Install

    private var keyWindow: UIWindow? {
        // The real key window, not windows.first: the first window
        // is not always the one receiving touches, so the recognizer
        // must follow the key window. Same lookup as
        // LCPanelView.keyWindow.
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    private var isVirtualWindowMode: Bool {
        let mode = MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        return mode == .virtualWindow
    }

    /// Installs the single pan recognizer on the key window.
    /// Idempotent; safe to call repeatedly and from any thread.
    /// Called from MultitaskDockManager.init (the same timing the
    /// Dock itself appears) and again whenever the key window changes.
    /// Virtual-window mode only; native-window scene switching is a
    /// later step.
    @objc func installIfNeeded() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.installIfNeeded() }
            return
        }
        guard isVirtualWindowMode else { return }
        guard let window = keyWindow else { return }
        if installedWindow === window, panRecognizer != nil { return }
        uninstall()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.cancelsTouchesInView = false
        // One finger only: a three-finger drag belongs to the future
        // minimize gesture, not to app switching.
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        window.addGestureRecognizer(pan)
        panRecognizer = pan
        installedWindow = window
    }

    private func uninstall() {
        if let pan = panRecognizer, let window = installedWindow {
            window.removeGestureRecognizer(pan)
        }
        panRecognizer = nil
        installedWindow = nil
    }

    @objc private func windowDidBecomeKey(_ note: Notification) {
        installIfNeeded()
    }

    // MARK: - Settings (read live; @AppStorage defaults re-applied)

    private var switchAppEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.switchEnabledKey) == nil
            ? true : UserDefaults.standard.bool(forKey: Self.switchEnabledKey)
    }

    private var leftHanded: Bool {
        UserDefaults.standard.object(forKey: Self.leftHandedKey) == nil
            ? true : UserDefaults.standard.bool(forKey: Self.leftHandedKey)
    }

    private var switchThreshold: CGFloat {
        let value = UserDefaults.standard.double(forKey: Self.switchThresholdKey)
        return value > 0 ? CGFloat(value) : 80
    }

    /// Sensitivity scale — the REAL mapping (rea report §6.3: the
    /// enhanced build stores a sensitivity Int but its engine never
    /// reads it, so its thresholds are effectively fixed; ours
    /// actually scales the trigger distances):
    /// low = x1.5 (harder to trigger, fewer mis-touches),
    /// medium = x1.0 (the enhanced build's own values),
    /// high = x0.75 (easier to trigger).
    private static func sensitivityScale(for level: String) -> CGFloat {
        switch level {
        case "low": return 1.5
        case "high": return 0.75
        default: return 1.0 // "medium" and any unknown value
        }
    }

    /// Switch-app sensitivity scale. LCEdgeSwipeThreshold stores
    /// 80 (low) / 60 (medium) / 40 (high); the default when the
    /// user never touched it is 80 = low, matching the settings page.
    private var switchSensitivityScale: CGFloat {
        let threshold = switchThreshold
        let level = threshold >= 80 ? "low" : (threshold <= 40 ? "high" : "medium")
        return Self.sensitivityScale(for: level)
    }

    /// App-panel (and Sources-panel) sensitivity scale, from the
    /// three-level menu stored in the App Group. Default "medium".
    private var panelSensitivityScale: CGFloat {
        Self.sensitivityScale(for: appPanelSensitivity)
    }

    /// Vertical trigger band: "full" | "middle" (default) | "lower".
    private var verticalZone: String {
        UserDefaults.standard.string(forKey: Self.verticalZoneKey) ?? "middle"
    }

    // App 面板 / 源面板 settings (App Group suite; step 2 will use
    // these — the same @AppStorage defaults as the settings page).
    private var appPanelGestureEnabled: Bool {
        LCUtils.appGroupUserDefault.object(forKey: "LCPanelGestureApp") == nil
            ? true : LCUtils.appGroupUserDefault.bool(forKey: "LCPanelGestureApp")
    }

    private var appPanelSensitivity: String {
        LCUtils.appGroupUserDefault.string(forKey: "LCPanelGestureAppSensitivity") ?? "medium"
    }

    private var sourcesPanelGestureEnabled: Bool {
        // @AppStorage default is false; bool(forKey:) already returns
        // false for a key the user never touched.
        LCUtils.appGroupUserDefault.bool(forKey: "LCPanelGestureSources")
    }

    // MARK: - Gesture judging

    /// The gesture the swipe resolved to, if any.
    private enum GestureAction {
        case toggleAppPanel
        case toggleSourcesPanel
        case switchPrevious
        case switchNext
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let window = installedWindow else { return }
        switch recognizer.state {
        case .began:
            gestureStartPoint = recognizer.location(in: window)
            liveFired = false
        case .changed:
            handlePanLive(recognizer, in: window)
        case .ended:
            handlePanEnded(recognizer, in: window)
        case .cancelled, .failed:
            gestureStartPoint = .zero
            liveFired = false
        default:
            break
        }
    }

    /// Live path (state .changed): fire as soon as the swipe crosses
    /// the small live thresholds, so a quick short flick works
    /// instead of dying at the old 80 pt .ended-only threshold.
    /// Sets liveFired so the .ended classifier does not fire again.
    private func handlePanLive(_ recognizer: UIPanGestureRecognizer, in window: UIWindow) {
        guard isVirtualWindowMode else { return }
        guard !liveFired else { return }
        let start = gestureStartPoint
        let current = recognizer.location(in: window)
        let width = window.bounds.width
        let height = window.bounds.height
        let dx = current.x - start.x
        let dy = current.y - start.y
        // Must start inside the vertical trigger band, or the swipe
        // is ignored entirely (also checked in shouldReceive:;
        // kept here as a safety net).
        guard isInsideVerticalBand(y: start.y, height: height) else { return }
        guard let action = evaluateGesture(start: start, end: current, dx: dx, dy: dy,
                                           velocity: recognizer.velocity(in: window),
                                           width: width, live: true) else { return }
        liveFired = true
        perform(action)
    }

    /// End path (state .ended): if the live path did not fire, run
    /// the larger, more conservative end classifier once. If that
    /// also matches nothing, fall through to the Dock slide-back.
    private func handlePanEnded(_ recognizer: UIPanGestureRecognizer, in window: UIWindow) {
        guard isVirtualWindowMode else { return }
        // Already fired live: one swipe = one action.
        guard !liveFired else { return }
        let start = gestureStartPoint
        let end = recognizer.location(in: window)
        let width = window.bounds.width
        let height = window.bounds.height
        let dx = end.x - start.x
        let dy = end.y - start.y
        guard isInsideVerticalBand(y: start.y, height: height) else { return }
        if let action = evaluateGesture(start: start, end: end, dx: dx, dy: dy,
                                        velocity: recognizer.velocity(in: window),
                                        width: width, live: false) {
            perform(action)
            return
        }
        // No gesture matched: Dock slide-back fallback, but never
        // while a panel is open (panel priority).
        if !LCPanelManager.shared.isOpen {
            revealHiddenDockIfNeeded(start: start, dx: dx)
        }
    }

    /// The single judging function, used by both the live path and
    /// the end classifier — only the thresholds differ. Directions
    /// are written right-handed; left/right mirror through
    /// `leftHanded` (switch edge = left when left-handed, panel
    /// edge = the opposite edge).
    ///
    /// Priority: panel gestures first (they consume the swipe), then
    /// — only when no panel is open — the switch gestures and the
    /// drag-to-edge rule.
    private func evaluateGesture(start: CGPoint, end: CGPoint, dx: CGFloat, dy: CGFloat,
                                 velocity: CGPoint, width: CGFloat, live: Bool) -> GestureAction? {
        let switchEdgeIsLeft = leftHanded
        let panelEdgeIsLeft = !leftHanded

        // MARK: Panel gestures (panel edge)
        let fromPanelEdge = panelEdgeIsLeft
            ? start.x <= Self.edgeZone
            : start.x >= width - Self.edgeZone
        if fromPanelEdge {
            let movingInward = panelEdgeIsLeft ? dx > 0 : dx < 0
            let movingOutward = !movingInward
            let inInnerZone = panelEdgeIsLeft
                ? start.x <= Self.innerZone
                : start.x >= width - Self.innerZone
            if movingInward, appPanelGestureEnabled {
                // Horizontal dominance: live 0.9, end 0.8.
                let dominant = live ? abs(dx) >= 0.9 * abs(dy) : abs(dx) > 0.8 * abs(dy)
                // App panel requires the swipe to start inside the
                // 20 pt inner zone on the live path (enhanced live
                // path). At the end of the gesture, starting anywhere
                // inside the 44 pt edge zone is enough — the enhanced
                // end classifier is just 44 pt of travel, so a swipe
                // that starts a little further from the edge still
                // opens the panel once it has travelled far enough.
                let threshold = (live ? Self.livePanelInward : Self.endPanelInward)
                    * panelSensitivityScale
                let zoneOK = live ? inInnerZone : true
                if dominant, zoneOK, abs(dx) > threshold {
                    return .toggleAppPanel
                }
            }
            if movingOutward, sourcesPanelGestureEnabled {
                // Horizontal dominance: live 1.5 (outward is stricter),
                // end 0.4.
                let dominant = live ? abs(dx) >= 1.5 * abs(dy) : abs(dx) > 0.4 * abs(dy)
                let outwardVelocity = panelEdgeIsLeft ? -velocity.x : velocity.x
                if live {
                    // Live: 6 pt of travel, or a fast outward flick
                    // (over 300 pt/s with more than 2 pt of travel).
                    let distanceThreshold = Self.livePanelOutward * panelSensitivityScale
                    let flick = outwardVelocity > Self.flickVelocity && abs(dx) > 2
                    if dominant && (abs(dx) > distanceThreshold || flick) {
                        return .toggleSourcesPanel
                    }
                } else {
                    // End classifier: 3 pt when the swipe started
                    // inside the inner zone, 8 pt when it started
                    // further from the edge (enhanced -3/-8 rule).
                    let base = inInnerZone ? Self.endPanelOutwardNear : Self.endPanelOutwardFar
                    if dominant, abs(dx) > base * panelSensitivityScale {
                        return .toggleSourcesPanel
                    }
                }
            }
        }

        // MARK: Panel open blocks switching (enhanced: panel priority)
        if LCPanelManager.shared.isOpen { return nil }

        // MARK: Switch gestures (switch edge)
        if switchAppEnabled {
            let fromSwitchEdge = switchEdgeIsLeft
                ? start.x <= Self.edgeZone
                : start.x >= width - Self.edgeZone
            let movingInward = switchEdgeIsLeft ? dx > 0 : dx < 0
            if fromSwitchEdge {
                if movingInward {
                    // Inward from the switch edge = previous window.
                    let dominant = live ? abs(dx) >= 0.9 * abs(dy) : abs(dx) > 0.8 * abs(dy)
                    let threshold = (live ? Self.liveSwitchInward : Self.endSwitchInward)
                        * switchSensitivityScale
                    if dominant, abs(dx) > threshold {
                        return .switchPrevious
                    }
                } else {
                    // Outward from the switch edge = next window.
                    let dominant = live ? abs(dx) >= 1.5 * abs(dy) : abs(dx) > 0.4 * abs(dy)
                    let threshold = (live ? Self.liveSwitchOutward : Self.endSwitchOutward)
                        * switchSensitivityScale
                    if dominant, abs(dx) > threshold {
                        return .switchNext
                    }
                }
            }
            // Drag from anywhere ending at the switch edge = next
            // window (enhanced: over 50 pt of travel, landing within
            // 30 pt of the edge). The start must not be on the switch
            // edge itself — those swipes are handled above.
            if !fromSwitchEdge {
                let endsAtSwitchEdge = switchEdgeIsLeft
                    ? end.x <= Self.dragToEdgeLanding
                    : end.x >= width - Self.dragToEdgeLanding
                let movingTowardSwitchEdge = switchEdgeIsLeft ? dx < 0 : dx > 0
                let dominant = live ? abs(dx) >= 0.9 * abs(dy) : abs(dx) > 0.8 * abs(dy)
                if endsAtSwitchEdge, movingTowardSwitchEdge, dominant,
                   abs(dx) > Self.dragToEdgeTravel * switchSensitivityScale {
                    return .switchNext
                }
            }
        }
        return nil
    }

    /// Performs a judged gesture action. Panel toggles and switches
    /// share the 0.35 s lock, so one swipe can never fire twice.
    private func perform(_ action: GestureAction) {
        switch action {
        case .toggleAppPanel:
            guard Date() >= lockedUntil else { return }
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            LCPanelManager.shared.togglePanel(.app)
        case .toggleSourcesPanel:
            guard Date() >= lockedUntil else { return }
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            LCPanelManager.shared.togglePanel(.sources)
        case .switchPrevious:
            switchWindow(next: false)
        case .switchNext:
            switchWindow(next: true)
        }
    }

    /// Vertical trigger band check for the gesture's start point.
    /// "full" = whole edge height; "middle" = y 55%-93% (default —
    /// the enhanced build's hardcoded wide band); "lower" = y
    /// 70%-90% (narrow band). This setting is OUR OWN — the
    /// enhanced build has no trigger-zone setting.
    private func isInsideVerticalBand(y: CGFloat, height: CGFloat) -> Bool {
        switch verticalZone {
        case "full":
            return true
        case "lower":
            return y >= height * 0.7 && y <= height * 0.9
        default: // "middle" and any unknown value
            return y >= height * 0.55 && y <= height * 0.93
        }
    }

    /// The Dock's old slide-back: when the Dock is hidden, an inward
    /// swipe from either edge (travel past the Dock's 30 pt threshold)
    /// reveals it. Only runs when no switch gesture matched.
    private func revealHiddenDockIfNeeded(start: CGPoint, dx: CGFloat) {
        // MultitaskDockManager is iOS 16+ only (deployment target is
        // iOS 15): on iOS 15 the Dock slide-back simply does not happen.
        guard #available(iOS 16.0, *) else { return }
        let dock = MultitaskDockManager.shared
        guard dock.isDockHidden else { return }
        guard let window = installedWindow else { return }
        let width = window.bounds.width
        let zone = Self.edgeZone
        let fromLeftEdge = start.x <= zone
        let fromRightEdge = start.x >= width - zone
        guard fromLeftEdge || fromRightEdge else { return }
        let movingInward = (fromLeftEdge && dx > 0) || (fromRightEdge && dx < 0)
        guard movingInward else { return }
        guard abs(dx) > MultitaskDockManager.Constants.edgeSwipeThreshold else { return }
        dock.showDockFromHidden()
    }

    // MARK: - Switch app (running windows only, never launches)

    /// UUID of the frontmost visible window, or nil when the app list
    /// is showing (no window frontmost).
    private func currentWindowUUID() -> String? {
        // MultitaskDockManager is iOS 16+ only; on iOS 15 there is no
        // frontmost window to report.
        guard #available(iOS 16.0, *) else { return nil }
        let dock = MultitaskDockManager.shared
        for view in dock.windowHostingView.subviews.reversed() where !view.isHidden {
            if let uuid = dock.apps.first(where: { $0.view === view })?.appUUID {
                return uuid
            }
        }
        return nil
    }

    private func switchWindow(next: Bool) {
        // MultitaskDockManager is iOS 16+ only; on iOS 15 there are no
        // multitask windows to switch between.
        guard #available(iOS 16.0, *) else { return }
        // Panel priority (enhanced): while a panel is open, the
        // switch gesture does nothing. (evaluateGesture already
        // enforces this; the guard here is defence in depth.)
        guard !LCPanelManager.shared.isOpen else { return }
        // One swipe = one switch (0.35 s lock). The lock lives here so
        // it only gates switching, never the Dock slide-back fallback.
        guard Date() >= lockedUntil else { return }
        let dock = MultitaskDockManager.shared
        let apps = dock.apps
        // No window at all: nothing to do.
        guard !apps.isEmpty else { return }
        // Exactly one app open (enhanced): the switch gesture
        // minimizes it when it is the frontmost window, and brings
        // it forward when it is not.
        if apps.count == 1 {
            let single = apps[0]
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            if currentWindowUUID() == single.appUUID {
                minimizeWindow(uuid: single.appUUID)
            } else {
                _ = dock.bringMultitaskViewToFront(uuid: single.appUUID)
            }
            return
        }
        let currentUUID = currentWindowUUID() ?? lastSwitchedUUID ?? apps.last?.appUUID
        let currentIndex = currentUUID.flatMap { uuid in
            apps.firstIndex(where: { $0.appUUID == uuid })
        } ?? (apps.count - 1)
        let targetIndex = next
            ? (currentIndex + 1) % apps.count
            : (currentIndex - 1 + apps.count) % apps.count
        let target = apps[targetIndex]
        // Already on it (can happen when the fallback resolved to the
        // current window): do nothing instead of re-animating it.
        guard target.appUUID != currentUUID else { return }
        lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
        lastSwitchedUUID = target.appUUID
        // Switching apps closes an open panel, so it does not linger
        // over the newly-front window.
        LCPanelManager.shared.closePanel()
        _ = dock.bringMultitaskViewToFront(uuid: target.appUUID)
    }

    /// Minimizes one running window through its view delegate —
    /// the same path MultitaskDockManager.minimizeAllWindows uses
    /// (DecoratedAppSceneViewController.minimizeWindow).
    private func minimizeWindow(uuid: String) {
        guard #available(iOS 16.0, *) else { return }
        let dock = MultitaskDockManager.shared
        guard let app = dock.apps.first(where: { $0.appUUID == uuid }),
              let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController else { return }
        vc.minimizeWindow()
    }

    // MARK: - UIGestureRecognizerDelegate

    /// Touch filtering, copied from the enhanced build's
    /// `gestureRecognizer:shouldReceive:` (rea report §2.2).
    /// Decides whether this recognizer should even track a touch:
    /// 1. The recognizer must sit on a UIWindow (ours always does;
    ///    the check is defensive). A single recognizer on the key
    ///    window covers both the app-list layer and the guest-app
    ///    layer.
    /// 2. UIControl protection: a touch on a button/control in the
    ///    middle of the screen (44 pt from either edge) belongs to
    ///    the control, not to the edge gesture; only touches on
    ///    controls hugging the edge are allowed through.
    /// 3. Slider / progress protection: a touch on (or inside) a
    ///    slider, scrubber, seek bar or progress view never starts
    ///    an edge gesture — dragging a video progress bar is safe.
    /// 4. Vertical trigger band: a touch starting outside the band
    ///    is ignored entirely (same check as the judging path).
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        guard let window = gestureRecognizer.view as? UIWindow else { return false }
        let location = touch.location(in: window)
        if touchesControl(touch.view) {
            let width = window.bounds.width
            if location.x >= Self.edgeZone && location.x <= width - Self.edgeZone {
                return false
            }
        }
        if touchesSliderOrProgress(touch.view) { return false }
        if !isInsideVerticalBand(y: location.y, height: window.bounds.height) {
            return false
        }
        return true
    }

    /// True when the touched view (or one of its ancestors) is a
    /// UIControl such as a button.
    private func touchesControl(_ view: UIView?) -> Bool {
        var current = view
        while let view = current {
            if view is UIControl { return true }
            current = view.superview
        }
        return false
    }

    /// True when the touched view (or one of its ancestors) is a
    /// slider / scrubber / seek bar / progress view.
    private func touchesSliderOrProgress(_ view: UIView?) -> Bool {
        var current = view
        while let view = current {
            if view is UISlider { return true }
            let name = String(describing: type(of: view)).lowercased()
            if name.contains("slider") || name.contains("scrub")
                || name.contains("seek") || name.contains("progress") {
                return true
            }
            current = view.superview
        }
        return false
    }

    /// Let scroll views and other recognizers work at the same time;
    /// this manager only judges the gesture when it ends, and it
    /// never cancels touches in the view.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
