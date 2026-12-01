//
//  LCEdgeGestureManager.swift
//  LiveContainerSwiftUI
//
//  Central edge-gesture manager (step 1 of the gesture rebuild).
//  Owns ONE UIPanGestureRecognizer on the key window and judges every
//  edge gesture on .ended. Step 1 wires only 切换应用 (switch between
//  already-running multitask windows); App 面板 / 源面板 are step 2.
//
//  Why a plain pan, not UIScreenEdgePanGestureRecognizer: the
//  Sources-panel outward flick can never trigger an edge-pan
//  recognizer, and the Dock's cleanup used to delete every edge-pan
//  recognizer on the key window. A plain pan is unaffected by that.
//
//  Rules (right-handed wording; every left/right direction mirrors
//  when LCEdgeSwipeLeftHanded is on):
//  - Only swipes that START within 20 pt of the screen edge count.
//    That zone is FIXED, not a setting: 20 pt is the proven fix for
//    the grid "flash once then overshoot" bug — a swipe starting
//    mid-screen is never a gesture.
//  - The swipe must also start inside the vertical trigger band
//    (LCEdgeSwipeVerticalZone): full = whole edge height,
//    middle = y 20%-80% of the screen (default), lower = y 50%-100%.
//    A swipe starting outside the band is ignored entirely.
//  - Travel must exceed LCEdgeSwipeThreshold (low 80 / medium 60 /
//    high 40 pt) and be horizontal-dominant (|dx| > 1.5|dy|).
//  - Right-edge inward = previous running window, right-edge
//    outward = next running window; a drag starting anywhere that
//    ends within 20 pt of the right edge = next window.
//  - One swipe = one switch (0.35 s lock). Never launches an app
//    that is not already running; with 0-1 windows it does nothing.
//  - If no switch gesture matched and the Dock is hidden, an inward
//    swipe from either edge (travel > 30 pt) reveals the Dock —
//    the Dock's old slide-back, now a fallback here.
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

    /// Fixed edge-origin zone (points). Deliberately NOT a setting:
    /// 20 pt is the proven fix for the grid overshoot bug.
    private static let edgeOriginZone: CGFloat = 20
    private static let switchLockInterval: TimeInterval = 0.35

    // MARK: - State

    private var panRecognizer: UIPanGestureRecognizer?
    private weak var installedWindow: UIWindow?
    private var lockedUntil = Date.distantPast
    private var gestureStartPoint: CGPoint = .zero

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
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first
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

    /// App-panel sensitivity threshold (low 80 / medium 60 / high 40),
    /// the same 3-level menu as the switch-app sensitivity.
    private var appPanelThreshold: CGFloat {
        switch appPanelSensitivity {
        case "low": return 80
        case "high": return 40
        default: return 60 // "medium" and any unknown value
        }
    }

    // MARK: - Gesture judging

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let window = installedWindow else { return }
        switch recognizer.state {
        case .began:
            gestureStartPoint = recognizer.location(in: window)
        case .ended:
            handlePanEnded(recognizer, in: window)
        case .cancelled, .failed:
            gestureStartPoint = .zero
        default:
            break
        }
    }

    private func handlePanEnded(_ recognizer: UIPanGestureRecognizer, in window: UIWindow) {
        guard isVirtualWindowMode else { return }

        let start = gestureStartPoint
        let end = recognizer.location(in: window)
        let width = window.bounds.width
        let height = window.bounds.height
        let dx = end.x - start.x
        let dy = end.y - start.y

        // Must start inside the vertical trigger band, or the swipe
        // is ignored entirely (this also covers the drag-to-edge rule
        // below, whose start point is checked here).
        guard isInsideVerticalBand(y: start.y, height: height) else { return }
        // Horizontal-dominant, for both the switch rules and the
        // Dock fallback below.
        guard abs(dx) > abs(dy) * 1.5 else { return }

        // Panel gestures first (step 2): they live on the panel edge,
        // opposite the switch edge, and the settings page documents
        // them as the left-edge behaviour. A panel gesture consumes
        // the swipe, so it never also switches apps or reveals the
        // Dock. A short inward swipe (past the Dock's 30 pt but
        // below the panel threshold) still reaches the Dock fallback.
        if handlePanelGesture(start: start, dx: dx, velocity: recognizer.velocity(in: window)) {
            return
        }

        // Switch-app rules need the master switch on AND travel past
        // the sensitivity threshold. The Dock fallback below is
        // independent of the switch: turning off Switch App must not
        // also kill the Dock slide-back.
        if switchAppEnabled, abs(dx) > switchThreshold {
            let zone = Self.edgeOriginZone
            // The "switch edge": right edge normally, left edge when
            // left-handed mirroring is on.
            let switchEdgeIsLeft = leftHanded
            let fromSwitchEdge = switchEdgeIsLeft ? start.x <= zone : start.x >= width - zone
            let endsAtSwitchEdge = switchEdgeIsLeft ? end.x <= zone : end.x >= width - zone
            let movingTowardSwitchEdge = switchEdgeIsLeft ? dx < 0 : dx > 0
            let movingInwardFromSwitchEdge = switchEdgeIsLeft ? dx > 0 : dx < 0

            if fromSwitchEdge && movingInwardFromSwitchEdge {
                // Inward from the switch edge = previous window.
                switchWindow(next: false)
                return
            }
            if fromSwitchEdge && movingTowardSwitchEdge {
                // Outward from the switch edge = next window.
                switchWindow(next: true)
                return
            }
            if endsAtSwitchEdge && movingTowardSwitchEdge {
                // Drag from anywhere ending at the switch edge = next window.
                switchWindow(next: true)
                return
            }
        }
        // No switch gesture matched: Dock slide-back fallback.
        revealHiddenDockIfNeeded(start: start, dx: dx)
    }

    /// Vertical trigger band check for the gesture's start point.
    /// "full" = whole edge height; "middle" = y 20%-80% (default);
    /// "lower" = y 50%-100%.
    private func isInsideVerticalBand(y: CGFloat, height: CGFloat) -> Bool {
        switch verticalZone {
        case "full":
            return true
        case "lower":
            return y >= height * 0.5
        default: // "middle" and any unknown value
            return y >= height * 0.2 && y <= height * 0.8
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
        let zone = Self.edgeOriginZone
        let fromLeftEdge = start.x <= zone
        let fromRightEdge = start.x >= width - zone
        guard fromLeftEdge || fromRightEdge else { return }
        let movingInward = (fromLeftEdge && dx > 0) || (fromRightEdge && dx < 0)
        guard movingInward else { return }
        guard abs(dx) > MultitaskDockManager.Constants.edgeSwipeThreshold else { return }
        dock.showDockFromHidden()
    }

    // MARK: - Panel gestures (step 2, LCPanelView)
    //
    // The panel edge is the LEFT edge normally, the RIGHT edge when
    // left-handed mirroring is on — the opposite of the switch edge.
    // The 20 pt edge-origin rule and the vertical trigger-band check
    // (done in handlePanEnded) apply here too.
    //
    // App panel: edge-inward drag past the App-panel sensitivity
    // threshold (low 80 / medium 60 / high 40). Sources panel:
    // edge-outward FLICK, velocity-based (fixed threshold, no
    // sensitivity menu, matching the settings page). The same
    // gesture toggles its panel open/closed; firing the other
    // panel's gesture while one is open switches to that panel.
    private func handlePanelGesture(start: CGPoint, dx: CGFloat, velocity: CGPoint) -> Bool {
        guard let window = installedWindow else { return false }
        let width = window.bounds.width
        let zone = Self.edgeOriginZone
        let panelEdgeIsLeft = !leftHanded
        let fromPanelEdge = panelEdgeIsLeft ? start.x <= zone : start.x >= width - zone
        guard fromPanelEdge else { return false }
        let movingInward = panelEdgeIsLeft ? dx > 0 : dx < 0
        let movingOutward = !movingInward

        if movingInward, appPanelGestureEnabled, abs(dx) > appPanelThreshold {
            guard Date() >= lockedUntil else { return true }
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            LCPanelManager.shared.togglePanel(.app)
            return true
        }
        if movingOutward, sourcesPanelGestureEnabled {
            let outwardVelocity = panelEdgeIsLeft ? -velocity.x : velocity.x
            if outwardVelocity > 500 {
                guard Date() >= lockedUntil else { return true }
                lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
                LCPanelManager.shared.togglePanel(.sources)
                return true
            }
        }
        return false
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
        // One swipe = one switch (0.35 s lock). The lock lives here so
        // it only gates switching, never the Dock slide-back fallback.
        guard Date() >= lockedUntil else { return }
        let dock = MultitaskDockManager.shared
        let apps = dock.apps
        // Nothing to switch between.
        guard apps.count > 1 else { return }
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

    // MARK: - UIGestureRecognizerDelegate

    /// Let scroll views and other recognizers work at the same time;
    /// this manager only judges the gesture when it ends, and it
    /// never cancels touches in the view.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
