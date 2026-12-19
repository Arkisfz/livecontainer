//
//  LCEdgeGestureManager.swift
//  LiveContainerSwiftUI
//
//  Central edge-gesture manager (step 1 of the gesture rebuild,
//  retuned in v10 from the REA reverse-engineering report on the
//  enhanced build — see rea-enhanced-analysis.md §9).
//  Owns one UIPanGestureRecognizer per normal-level window (v12:
//  the key window alone missed touches inside guest apps, which
//  live in their own window layer) and judges every edge gesture
//  twice: live, while the finger is still moving (state .changed),
//  and again at the end (state .ended, with the larger, more
//  conservative end classifier). One swipe fires at most once
//  (liveFired latch + 0.35 s lock).
//
//  Why a plain pan, not UIScreenEdgePanGestureRecognizer, for
//  the SWITCH toggle: an edge-pan recognizer only fires for
//  swipes starting exactly on the edge and cannot judge our
//  44 pt zone, inward/outward direction and vertical band. A
//  plain pan is unaffected by that. (v16 tried the exception:
//  the DOCK gesture used the ORIGINAL Dock's
//  UIScreenEdgePanGestureRecognizer, restored in
//  MultitaskDockView.setupEdgeGestureRecognizers, because that
//  system edge recognizer was expected to fire inside a guest
//  app. It did not — the v17 log proves it never fired inside
//  fullscreen apps while this UIPan received those touches.
//  v18: the Dock edge is driven by THIS plain pan too, with
//  the original Dock's rules: no sensitivity, no velocity —
//  just the Dock edge + 30 pt of horizontal travel. v23: the
//  Dock edge only fires in the lower half of the screen (start
//  below the screen midline), to stop accidental triggers.)
//
//  Rules (right-handed wording; every left/right direction mirrors
//  when LCEdgeSwipeLeftHanded is on — the mirror of the enhanced
//  build's default, which has no left-handed mode of its own):
//  - Edge zone is 44 pt (enhanced): a swipe counts as an edge
//    gesture when it starts within 44 pt of the edge.
//  - The swipe must also start inside the vertical trigger band
//    (LCEdgeSwipeVerticalZone): full = whole edge height,
//    middle = y 55%-93% of the screen (default — the enhanced
//    build's hardcoded wide band), lower = y 70%-90% (narrow band).
//    A swipe starting outside the band is ignored entirely. This
//    setting is OUR OWN — the enhanced build has no trigger-zone
//    setting; its band is hardcoded. (v16: the band governs ONLY
//    the Show-Desktop toggle. The Dock gesture has its own rule
//    instead: v23, it only fires below the screen midline —
//    lower half only, independent of this setting.)
//  - Live triggers (while swiping): toggle inward 24 pt,
//    toggle outward 6 pt. All distances are scaled by the
//    sensitivity of that gesture: low x1.5,
//    medium x1.0 (the enhanced build's own values), high x0.75.
//  - End classifier (if the live path did not fire): toggle
//    inward 44 pt, toggle outward 8 pt,
//    same sensitivity scaling.
//  - Horizontal dominance: live 0.9 (1.5 when moving outward),
//    end 0.8 inward / 0.4 outward.
//  - Touch filtering (shouldReceive:): the recognizer must
//    sit on a UIWindow; a touch starting on the Dock edge is
//    rejected (the Dock's own edge recognizer owns it); a touch
//    on a UIControl in the middle of the screen (44 pt from
//    either edge) belongs to the control; touches on sliders /
//    scrubbers / seek bars / progress views never start a
//    gesture (video progress bars are safe).
//  - While the Dock is expanded, the toggle does nothing (the
//    Dock has the user's attention).
//  - Switch edge inward = previous running window, switch edge
//    outward = next running window; a drag starting anywhere that
//    ends at the switch edge = next window. With only ONE app
//    open, the switch gesture minimizes it instead of doing
//    nothing. Never launches an app that is not already running.
//    (v14: replaced by the Show-Desktop toggle — see below.)
//  - v14 Show-Desktop toggle (switch edge): ONE swipe from the
//    switch edge minimizes every open window (back to the grid
//    home) and remembers the frontmost window; the next swipe
//    restores just that one window — like Windows "Show Desktop".
//    Either direction (inward or outward) triggers it, with a
//    medium haptic both ways. The old previous/next cycle and the
//    drag-to-edge = next rule are gone. The switch edge is the
//    left edge when left-handed, the right edge otherwise — read
//    live from `leftHanded` on every gesture (never cached at
//    install time), so flipping the left-handed switch in Settings
//    swaps the edges immediately, no relaunch.
//  - v16 Dock gesture (Dock edge — the opposite edge): the
//    ORIGINAL Dock's edge-swipe logic, restored in
//    MultitaskDockView (UIScreenEdgePanGestureRecognizer on the
//    key window, |translation.x| > 30 pt, no velocity,
//    no sensitivity). One swipe toggles the Dock: collapsed /
//    hidden -> expanded (pop-out), expanded -> collapsed (close).
//    v23: it only fires below the screen midline (lower half
//    only), to stop accidental triggers.
//    The Sources-panel gesture and the hide-Dock gesture stay
//    deleted (v14); LCHideDock direct-hide switch stays.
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
    /// Master switch (v13): when OFF, all built-in edge gestures
    /// are disabled — see edgeGesturesEnabled.
    private static let masterEnabledKey = "LCEdgeGesturesEnabled"
    private static let switchThresholdKey = "LCEdgeSwipeThreshold"
    private static let leftHandedKey = "LCEdgeSwipeLeftHanded"
    private static let verticalZoneKey = "LCEdgeSwipeVerticalZone"
    /// Dock-edge presentation (v28): "cards" (system-style card
    /// switcher, default) or "taskbar" (the original Dock).
    private static let dockGestureStyleKey = "LCEdgeDockGestureStyle"
    private static let lastWindowUUIDKey = "LCEdgeSwipeLastWindowUUID"

    /// Darwin notification names the guest-process funnel posts
    /// (v19 — must match TweakLoader/LCEdgeGestureFunnel.m
    /// exactly: same literals, same com.kdt.livecontainer.edge.*
    /// prefix). The guest (LiveProcess) posts these when an edge
    /// swipe / tap lands inside a guest app — touches the host
    /// never sees (remote FBScene).
    private static let guestToggleDockNotification = "com.kdt.livecontainer.edge.toggleDock"
    private static let guestToggleDesktopNotification = "com.kdt.livecontainer.edge.toggleDesktop"
    private static let guestDismissDockNotification = "com.kdt.livecontainer.edge.dismissDock"

    /// Edge zone (points): a swipe counts as an edge gesture when
    /// it starts within this distance of the screen edge. 44 pt is
    /// the enhanced build's hardcoded edge zone (rea report §2.3.3).
    private static let edgeZone: CGFloat = 44
    private static let switchLockInterval: TimeInterval = 0.35

    /// Live trigger distances (points, before sensitivity scaling)
    /// — enhanced constants, rea report §2.3.3.
    private static let liveSwitchInward: CGFloat = 24
    private static let liveSwitchOutward: CGFloat = 6
    /// End-classifier distances (points, before sensitivity scaling).
    private static let endSwitchInward: CGFloat = 44
    private static let endSwitchOutward: CGFloat = 8
    /// Dock toggle distance (points): a Dock-edge swipe toggles the
    /// Dock once it travels this far horizontally. 30 pt is the
    /// ORIGINAL Dock's edgeSwipeThreshold (upstream
    /// MultitaskDockView.Constants.edgeSwipeThreshold, copied in
    /// v16). No sensitivity scaling, no velocity — the Dock only
    /// asks how far the swipe travelled.
    private static let dockToggleDistance: CGFloat = 30

    // MARK: - State

    /// One pan recognizer per normal-level window (v12). The key
    /// window alone missed touches inside guest apps, which live in
    /// their own window layer — a recognizer only sees touches in
    /// its own window. Keyed by window; stale entries are pruned in
    /// installIfNeeded (a dismissed window leaves every scene).
    private var installedRecognizers: [UIWindow: UIPanGestureRecognizer] = [:]
    private var lockedUntil = Date.distantPast
    private var gestureStartPoint: CGPoint = .zero
    /// Set when the live (.changed) path already fired an action
    /// for the current swipe, so the .ended classifier does not
    /// fire a second one. One swipe = one action.
    private var liveFired = false

    /// The hosted-content touch the sendEvent funnel is currently
    /// following (v15, Problem 1). The funnel only tracks ONE touch
    /// at a time, mirroring the window recognizer's
    /// maximumNumberOfTouches = 1 — a second finger (e.g. a pinch
    /// inside the app) must not reset the swipe being judged.
    private var funnelTouch: UITouch?

    /// UUID of the window the last switch landed on, persisted so the
    /// fallback order survives a relaunch.
    private var lastTouchedUUID: String?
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

    /// Show-Desktop toggle state (v14, in-memory only — it describes
    /// the live window layout, so a stale value after a relaunch
    /// would be wrong). allWindowsMinimized: the last toggle swipe
    /// minimized every window; lastActiveWindowUUID: the frontmost
    /// window at that moment, restored by the next swipe.
    private var allWindowsMinimized = false
    private var lastActiveWindowUUID: String?
    private var savedDesktopFrame: CGRect?
    private var savedDesktopFrames: [String: CGRect] = [:]

    private override init() {
        super.init()
        // v41: a stage session killed mid-flight (crash / update
        // install) leaves LCStageActive set, which suppresses the
        // guest edge funnel forever — gestures dead on next launch.
        // Stage is never active at process start, so clear it.
        LCUtils.appGroupUserDefault.set(false, forKey: "LCStageActive")
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: UIWindow.didBecomeKeyNotification,
            object: nil)
        // A newly appearing window (e.g. a guest app's own window)
        // also needs a recognizer — same re-install path.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: UIWindow.didBecomeVisibleNotification,
            object: nil)
        // v19: subscribe to the guest-process funnel's Darwin
        // notifications (posted from TweakLoader in the guest
        // process when an edge swipe / tap lands inside a guest
        // app). The callback runs on a background thread and
        // dispatches to main. The manager is a singleton living
        // for the app's lifetime, so the observer is never removed.
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(center, nil, Self.guestNotificationCallback,
                                        Self.guestToggleDockNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, nil, Self.guestNotificationCallback,
                                        Self.guestToggleDesktopNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(center, nil, Self.guestNotificationCallback,
                                        Self.guestDismissDockNotification as CFString, nil, .deliverImmediately)
        // v19: mirror the gesture settings into the App Group
        // whenever the standard suite changes, so the guest funnel
        // reads the same values (it cannot see the host's standard
        // defaults). Also synced on install (below).
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(syncGestureSettingsToAppGroup),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard)
    }

    /// Darwin-notification callback (v19, guest funnel). Runs on a
    /// background thread — dispatch to main before touching UI.
    /// toggleDock / toggleDesktop carry the shared 0.35 s lock, so
    /// a guest swipe can never double-fire with a host swipe (and
    /// the two paths never see the same touch anyway: guest touches
    /// never reach the host UIPan, host touches never reach the
    /// guest funnel).
    private static let guestNotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
        guard let name = name else { return }
        let nameString = name.rawValue as String
        DispatchQueue.main.async {
            switch nameString {
            case LCEdgeGestureManager.guestToggleDockNotification:
                LCEdgeGestureManager.shared.toggleDock()
            case LCEdgeGestureManager.guestToggleDesktopNotification:
                LCEdgeGestureManager.shared.toggleDesktop()
            case LCEdgeGestureManager.guestDismissDockNotification:
                LCEdgeGestureManager.shared.dismissDockFromGuest()
            default:
                break
            }
        }
    }

    // MARK: - Install

    private var keyWindow: UIWindow? {
        // The real key window, not windows.first: the first window
        // is not always the one receiving touches, so the recognizer
        // must follow the key window.
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    private var isVirtualWindowMode: Bool {
        let mode = MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        return mode == .virtualWindow
    }

    /// Installs one pan recognizer on every normal-level window.
    /// Idempotent; safe to call repeatedly and from any thread.
    /// Called from MultitaskDockManager.init (the same timing the
    /// Dock itself appears), again whenever the key window changes,
    /// and whenever a window becomes visible. Windows that left
    /// every scene are pruned. Virtual-window mode only;
    /// native-window scene switching is a later step.
    @objc func installIfNeeded() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.installIfNeeded() }
            return
        }
        // v19: mirror the gesture settings into the App Group on
        // every install (covers relaunch / first install). The
        // guest funnel reads them from there — it cannot see the
        // host's standard defaults.
        syncGestureSettingsToAppGroup()
        // v13 master switch: when the built-in gestures are off
        // (bead plugin installed), uninstall every recognizer so
        // the edge belongs entirely to the bead. Turning the switch
        // back on re-installs them on the next call.
        guard edgeGesturesEnabled else { uninstall(); return }
        guard isVirtualWindowMode else { return }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .filter { $0.windowLevel == .normal }
        // Prune recognizers for windows that are gone (collect the
        // keys first: removing from a dictionary while iterating it
        // is a runtime trap).
        var newlyInstalled: [UIWindow] = []
        for window in installedRecognizers.keys.filter({ !windows.contains($0) }) {
            if let recognizer = installedRecognizers.removeValue(forKey: window) {
                window.removeGestureRecognizer(recognizer)
            }
        }
        for window in windows where installedRecognizers[window] == nil {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = false
            // One finger only: a three-finger drag belongs to the future
            // minimize gesture, not to app switching.
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            window.addGestureRecognizer(pan)
            installedRecognizers[window] = pan
            newlyInstalled.append(window)
        }
        // v15: record which windows carry a recognizer (class + level),
        // so the next diagnostic log can prove the recognizer is on the
        // app's window. Logged only when something was actually added,
        // so repeated installIfNeeded calls do not spam the log.
        if !newlyInstalled.isEmpty {
            let desc = installedRecognizers.keys
                .map { "\(type(of: $0)) level=\($0.windowLevel.rawValue)" }
                .sorted()
                .joined(separator: ", ")
            log("installed recognizers on: \(desc)")
        }
    }

    private func uninstall() {
        for (window, recognizer) in installedRecognizers {
            window.removeGestureRecognizer(recognizer)
        }
        installedRecognizers.removeAll()
    }

    @objc private func windowDidBecomeKey(_ note: Notification) {
        installIfNeeded()
    }

    // MARK: - Settings (read live; @AppStorage defaults re-applied)

    /// Master switch (v13, bead-plugin conflict): when OFF, every
    /// built-in edge gesture is disabled — installIfNeeded uninstalls
    /// all recognizers, so the edge belongs entirely to the bead
    /// plugin (LCFloatingMenu). Default ON. The three per-gesture
    /// switches stay as finer controls while this is ON.
    private var edgeGesturesEnabled: Bool {
        UserDefaults.standard.object(forKey: Self.masterEnabledKey) == nil
            ? true : UserDefaults.standard.bool(forKey: Self.masterEnabledKey)
    }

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
        return value > 0 ? CGFloat(value) : 40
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
    /// user never touched it is 40 = high, matching Zoe's settings.
    private var switchSensitivityScale: CGFloat {
        let threshold = switchThreshold
        let level = threshold >= 80 ? "low" : (threshold <= 40 ? "high" : "medium")
        return Self.sensitivityScale(for: level)
    }

    /// Vertical trigger band: "full" | "middle" | "lower" (default).
    private var verticalZone: String {
        UserDefaults.standard.string(forKey: Self.verticalZoneKey) ?? "lower"
    }

    /// Dock-edge style (v28): "cards" (default), "stage" grid, or
    /// "taskbar" for the original Dock.
    private var dockGestureStyle: String {
        let value = UserDefaults.standard.string(forKey: Self.dockGestureStyleKey) ?? "stage"
        return (value == "taskbar" || value == "cards") ? value : "stage"
    }

    // MARK: - Diagnostics (v12)

    /// Log file for edge-gesture judgments (Documents/LCEdgeGesture.log).
    /// Only edge-zone touches and gesture judgments are logged, never
    /// every touch — read it after a failed swipe to see which step
    /// rejected it (shouldReceive reason, band, switch no-op, ...).
    private static let logFileName = "LCEdgeGesture.log"
    /// Past this size the log is wiped and restarted, so it cannot
    /// grow without bound.
    private static let logMaxBytes: UInt64 = 100 * 1024

    private static let logDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    /// Lazily-held write handle for the log (v13 smoothness), so
    /// each call no longer opens/seeks/closes the file. Closed and
    /// reopened when the log is rotated. Main thread only, like
    /// log(_:); the manager is a singleton, so the handle lives
    /// for the app's lifetime.
    private var logHandle: FileHandle?
    /// Bytes written through logHandle since it was opened; the
    /// rotation check uses this instead of stat-ing the file on
    /// every call.
    private var logBytesWritten: UInt64 = 0

    /// Opens the log file for appending and returns the handle, or
    /// nil when the file cannot be created/opened. The handle starts
    /// at the end of the existing file; logBytesWritten is seeded
    /// from the file size so rotation still works after a relaunch.
    private func openLogHandle(at url: URL) -> FileHandle? {
        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: url.path) {
            fileManager.createFile(atPath: url.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        logBytesWritten = (try? fileManager.attributesOfItem(atPath: url.path))
            .flatMap { ($0[.size] as? NSNumber)?.uint64Value } ?? 0
        return handle
    }

    /// Appends one timestamped line to the log. Main thread only —
    /// all gesture callbacks run there, and DateFormatter is not
    /// thread-safe. Cheap and few: called only for edge-zone
    /// rejections, gesture judgments, and switch no-ops.
    private func log(_ message: String) {
        guard Thread.isMainThread else { return }
        let fileManager = FileManager.default
        guard let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = documents.appendingPathComponent(Self.logFileName)
        if logHandle == nil {
            logHandle = openLogHandle(at: url)
        }
        // Rotate: close, wipe, reopen on a fresh file.
        if logBytesWritten > Self.logMaxBytes {
            try? logHandle?.close()
            logHandle = nil
            try? fileManager.removeItem(at: url)
            logBytesWritten = 0
            logHandle = openLogHandle(at: url)
        }
        guard let handle = logHandle else { return }
        let line = "[\(Self.logDateFormatter.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        try? handle.write(contentsOf: data)
        logBytesWritten += UInt64(data.count)
    }

    /// Short "(x,y)" point for log lines.
    private func pointString(_ point: CGPoint) -> String {
        "(\(Int(point.x)),\(Int(point.y)))"
    }

    // MARK: - Gesture judging

    /// The gesture the swipe resolved to, if any.
    /// v14: switchPrevious / switchNext are gone — the switch edge
    /// is now the Show-Desktop toggle (one swipe minimizes all,
    /// the next restores the last window). toggleSourcesPanel is
    /// gone too — the Sources-panel gesture was removed in v14.
    private enum GestureAction {
        case toggleDesktop
        /// Toggle the Dock (v18): expand if collapsed/hidden,
        /// collapse if expanded. Driven by this UIPan — the Dock's
        /// own UIScreenEdgePanGestureRecognizer never fired inside
        /// fullscreen guest apps, but this recognizer does receive
        /// those touches.
        case toggleDock
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        // The window is the recognizer's own window — with one
        // recognizer per window there is no single installedWindow.
        guard let window = recognizer.view as? UIWindow else { return }
        switch recognizer.state {
        case .began:
            gestureStartPoint = recognizer.location(in: window)
            liveFired = false
            log("began start=\(pointString(gestureStartPoint)) zone=\(verticalZone) leftHanded=\(leftHanded) switch=\(switchAppEnabled)")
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
    /// Thin wrapper now — the judging lives in judgeLive, shared
    /// with the sendEvent funnel (v15).
    private func handlePanLive(_ recognizer: UIPanGestureRecognizer, in window: UIWindow) {
        judgeLive(start: gestureStartPoint,
                  current: recognizer.location(in: window),
                  width: window.bounds.width,
                  height: window.bounds.height,
                  velocity: recognizer.velocity(in: window))
    }

    /// End path (state .ended): if the live path did not fire, run
    /// the larger, more conservative end classifier once.
    /// Thin wrapper now — the judging lives in judgeEnded, shared
    /// with the sendEvent funnel (v15).
    private func handlePanEnded(_ recognizer: UIPanGestureRecognizer, in window: UIWindow) {
        judgeEnded(start: gestureStartPoint,
                   end: recognizer.location(in: window),
                   width: window.bounds.width,
                   height: window.bounds.height,
                   velocity: recognizer.velocity(in: window))
    }

    /// Shared live classifier: fire as soon as the swipe crosses the
    /// small live thresholds. Sets liveFired so the end classifier
    /// does not fire again. One swipe = one action. Used by BOTH the
    /// window pan recognizer (handlePanLive) and the sendEvent funnel
    /// (funnelTouchMoved) — one judging path, two touch sources, so
    /// the two paths can never drift apart. Thresholds, vertical
    /// band, sensitivity and left/right mirroring are all unchanged
    /// (they live in evaluateGesture).
    private func judgeLive(start: CGPoint, current: CGPoint, width: CGFloat, height: CGFloat,
                           velocity: CGPoint = .zero) {
        guard isVirtualWindowMode else { return }
        guard !liveFired else { return }
        // Must start inside the vertical trigger band, or the swipe
        // is ignored entirely (also checked in shouldReceive:;
        // kept here as a safety net). v23: a Dock-edge swipe fires
        // only below the screen midline (lower half); the switch
        // edge keeps the band check.
        let dockEdgeIsLeft = !leftHanded
        let onDockEdge = dockEdgeIsLeft
            ? start.x <= Self.edgeZone
            : start.x >= width - Self.edgeZone
        if onDockEdge {
            guard isBelowMidline(y: start.y, width: width, height: height) else { return }
        } else {
            guard isInsideVerticalBand(y: start.y, width: width, height: height) else { return }
        }
        let dx = current.x - start.x
        let dy = current.y - start.y
        guard let action = evaluateGesture(start: start, end: current, dx: dx, dy: dy,
                                           velocity: velocity, width: width, live: true) else { return }
        liveFired = true
        log("live action=\(action) dx=\(Int(dx)) dy=\(Int(dy))")
        perform(action)
    }

    /// Shared end classifier: if the live path did not fire, run the
    /// larger, more conservative end classifier once. Used by BOTH
    /// the window pan recognizer (handlePanEnded) and the sendEvent
    /// funnel (funnelTouchEnded).
    private func judgeEnded(start: CGPoint, end: CGPoint, width: CGFloat, height: CGFloat,
                            velocity: CGPoint = .zero) {
        guard isVirtualWindowMode else { return }
        // Already fired live: one swipe = one action.
        guard !liveFired else { return }
        // v23: a Dock-edge swipe fires only below the screen
        // midline (same rule as judgeLive); the switch edge keeps
        // the band check.
        let dockEdgeIsLeft = !leftHanded
        let onDockEdge = dockEdgeIsLeft
            ? start.x <= Self.edgeZone
            : start.x >= width - Self.edgeZone
        if onDockEdge {
            guard isBelowMidline(y: start.y, width: width, height: height) else {
                log("ended dock-above-midline start=\(pointString(start))")
                return
            }
        } else {
            guard isInsideVerticalBand(y: start.y, width: width, height: height) else {
                log("ended outside-band start=\(pointString(start)) zone=\(verticalZone)")
                return
            }
        }
        let dx = end.x - start.x
        let dy = end.y - start.y
        if let action = evaluateGesture(start: start, end: end, dx: dx, dy: dy,
                                        velocity: velocity, width: width, live: false) {
            log("ended action=\(action) dx=\(Int(dx)) dy=\(Int(dy))")
            perform(action)
            return
        }
        log("ended action=nil start=\(pointString(start)) end=\(pointString(end)) dx=\(Int(dx)) dy=\(Int(dy))")
        // No gesture matched: nothing else to do. (v14: the old
        // Dock slide-back fallback is gone — no swipe reveals a
        // hidden Dock any more; only the 隐藏快捷栏 switch does.)
    }

    // MARK: - sendEvent funnel (v15, Problem 1 fallback)

    /// ObjC entry point for the sendEvent funnel (UIKitHooks.m).
    /// Called from the swizzled -[UIApplication sendEvent:] before
    /// the original delivers the touch.
    @objc static func funnelEvent(_ event: UIEvent) {
        shared.funnelTouchEvent(event)
    }

    /// The sendEvent funnel. Why it exists: the window recognizer
    /// is installed correctly (v15 verified: exactly one window in
    /// the whole app, the recognizer is on it, nothing removes it,
    /// installIfNeeded runs at init / key-window / visible /
    /// master-switch — the same approach as the enhanced build,
    /// REA §2.2 line 130 and line 368), yet the v14 log proves its
    /// shouldReceive is NEVER called for touches inside a guest app
    /// (zero entries in the whole app periods, not even a REJECT).
    /// Touches landing on the hosted FBScene view
    /// (_UISceneHostingView, rendered by the LiveProcess extension)
    /// are forwarded to the guest scene before the host window's
    /// gesture recognizers ever see them — so a recognizer alone
    /// cannot receive app touches, and the funnel is needed. The
    /// enhanced build has the same mechanism (CZFDockGestureFunnel
    /// + czf_sendEvent:, REA §8 item 5 — its exact implementation
    /// was not located by REA, so this is our own funnel built on
    /// the same idea, not a copy).
    ///
    /// This only OBSERVES: the original sendEvent still delivers
    /// the touch to the guest app normally. The funnel only judges
    /// touches that land on hosted guest content — grid / Dock /
    /// panel touches are left to the window recognizer, so the two
    /// paths never double-fire (and the 0.35 s lock in perform /
    /// toggleDesktop would swallow a double fire anyway).
    func funnelTouchEvent(_ event: UIEvent) {
        guard isVirtualWindowMode else { return }
        guard edgeGesturesEnabled else { return }
        guard let touches = event.allTouches, !touches.isEmpty else { return }
        for touch in touches {
            switch touch.phase {
            case .began:
                funnelTouchBegan(touch, event: event)
            case .moved:
                if touch === funnelTouch { funnelTouchMoved(touch) }
            case .ended:
                if touch === funnelTouch {
                    funnelTouchEnded(touch)
                    funnelTouch = nil
                }
            case .cancelled:
                if touch === funnelTouch {
                    funnelTouch = nil
                    gestureStartPoint = .zero
                    liveFired = false
                }
            default:
                break
            }
        }
    }

    /// Funnel .began: only start tracking a touch that (a) starts in
    /// the 44 pt edge zone AND inside the vertical trigger band
    /// (cheap arithmetic — no hit test for the vast majority of
    /// touches, which start mid-screen) — v23: a Dock-edge touch
    /// fires only below the screen midline (lower half), the switch
    /// edge keeps the band — and (b) lands on hosted guest content.
    /// Anything else belongs to the window recognizer (grid / Dock)
    /// and is ignored here.
    private func funnelTouchBegan(_ touch: UITouch, event: UIEvent) {
        // Only follow one hosted touch at a time.
        guard funnelTouch == nil else { return }
        guard let window = touch.window ?? keyWindow else { return }
        let location = touch.location(in: window)
        if #available(iOS 16.0, *) {
            for view in MultitaskDockManager.shared.windowHostingView.subviews.reversed() where !view.isHidden && view.frame.contains(location) {
                if let uuid = MultitaskDockManager.shared.apps.first(where: { $0.view === view })?.appUUID {
                    lastTouchedUUID = uuid
                    break
                }
            }
        }
        let width = window.bounds.width
        let height = window.bounds.height
        let inEdgeZone = location.x <= Self.edgeZone || location.x >= width - Self.edgeZone
        // v23: Dock edge = below the midline; switch edge = the band.
        // The funnel and the window recognizer share one judging path
        // (judgeLive/judgeEnded), so they must agree on what starts
        // a gesture.
        let dockEdgeIsLeft = !leftHanded
        let onDockEdge = dockEdgeIsLeft
            ? location.x <= Self.edgeZone
            : location.x >= width - Self.edgeZone
        let dockStartOK = onDockEdge && isBelowMidline(y: location.y, width: width, height: height)
        let switchStartOK = !onDockEdge && isInsideVerticalBand(y: location.y, width: width, height: height)
        guard inEdgeZone, dockStartOK || switchStartOK else { return }
        // The touch's own .view is not set yet at sendEvent time
        // (hit-testing happens inside UIWindow.sendEvent:, which runs
        // after this hook), so ask the window directly. hitTest is a
        // pure hierarchy query — it does not deliver anything.
        let hitView = touch.view ?? window.hitTest(location, with: event)
        guard let hitView, isHostedContent(view: hitView) else { return }
        funnelTouch = touch
        gestureStartPoint = location
        liveFired = false
        log("funnel began start=\(pointString(location)) zone=\(verticalZone) leftHanded=\(leftHanded)")
    }

    /// Funnel .moved: same live classifier as the recognizer path.
    private func funnelTouchMoved(_ touch: UITouch) {
        guard let window = touch.window ?? keyWindow else { return }
        judgeLive(start: gestureStartPoint,
                  current: touch.location(in: window),
                  width: window.bounds.width,
                  height: window.bounds.height)
    }

    /// Funnel .ended: same end classifier as the recognizer path.
    /// (velocity is .zero here — evaluateGesture's velocity is
    /// unused since v14 deleted the Sources flick trigger.)
    private func funnelTouchEnded(_ touch: UITouch) {
        guard let window = touch.window ?? keyWindow else { return }
        judgeEnded(start: gestureStartPoint,
                   end: touch.location(in: window),
                   width: window.bounds.width,
                   height: window.bounds.height)
        gestureStartPoint = .zero
        liveFired = false
    }

    /// True when the view is inside a guest app's hosted scene
    /// content (the _UISceneHostingView subtree), i.e. the touch
    /// belongs to an open app rather than to LiveContainer's own
    /// grid / Dock / panel. Reached via DockAppModel.view's
    /// _viewDelegate() (the same mapping VirtualWindowsHostView's
    /// status-bar tap uses) -> DecoratedAppSceneViewController ->
    /// appSceneVC's contentView / view.
    private func isHostedContent(view: UIView) -> Bool {
        guard #available(iOS 16.0, *) else { return false }
        for app in MultitaskDockManager.shared.apps {
            guard let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController else { continue }
            if let contentView = vc.appSceneVC?.contentView, view.isDescendant(of: contentView) { return true }
            if let appView = vc.appSceneVC?.view, view.isDescendant(of: appView) { return true }
        }
        return false
    }

    /// The single judging function, used by both the live path and
    /// the end classifier — only the thresholds differ. Directions
    /// are written right-handed; left/right mirror through
    /// `leftHanded`, which is read live on EVERY call (a computed
    /// property over UserDefaults — never cached at install time),
    /// so flipping the left-handed switch in Settings swaps the
    /// switch edge on the very next swipe, with no relaunch and
    /// no recognizer re-install (the recognizer is a
    /// direction-agnostic pan).
    ///
    /// v16: this manager owned ONLY the Show-Desktop toggle
    /// (switch edge); the Dock gesture lived in the Dock itself
    /// (the original Dock's UIScreenEdgePanGestureRecognizer,
    /// restored in MultitaskDockView.setupEdgeGestureRecognizers).
    /// That recognizer never fired inside fullscreen guest apps,
    /// so v18 deleted it and this manager drives the Dock
    /// directly (Dock branch below). The Dock rules are unchanged:
    /// no sensitivity — just the Dock edge + 30 pt of horizontal
    /// travel. v23: the Dock edge only fires below the screen
    /// midline (lower half).
    ///
    /// v17: NO Dock guard. The Show-Desktop toggle is never
    /// blocked by the Dock being expanded — the Dock is often
    /// invisible while expanded (behind a fullscreen app), so a
    /// guard the user cannot see would trap them with no way out
    /// (v16 video 1: left edge swiped 144 pt, action nil, only
    /// force-quit worked).
    ///
    /// v18: the Dock toggle lives here again — but NOT as a
    /// separate edge recognizer. The Dock's own
    /// UIScreenEdgePanGestureRecognizer never fired inside
    /// fullscreen guest apps, while this UIPan does receive those
    /// touches, so this recognizer drives the Dock directly
    /// (evaluateGesture's Dock branch, perform -> toggleDock).
    /// Dock-edge swipes fire only below the screen midline (v23,
    /// lower half) and use the original Dock's 30 pt travel
    /// threshold, no sensitivity, no velocity.
    /// The switch edge is untouched by this change.
    private func evaluateGesture(start: CGPoint, end: CGPoint, dx: CGFloat, dy: CGFloat,
                                 velocity: CGPoint, width: CGFloat, live: Bool) -> GestureAction? {
        let switchEdgeIsLeft = leftHanded

        // MARK: Switch edge — Show-Desktop toggle (v14)
        // The old previous/next cycle is gone. One swipe from the
        // switch edge toggles: minimize every open window (back to
        // the grid home) or restore the last active window. Either
        // direction triggers it — a toggle has no direction — and
        // each direction keeps its own existing thresholds
        // (inward: live 24 / end 44 pt; outward: live 6 / end 8 pt,
        // scaled by the switch sensitivity) and dominance (inward
        // live 0.9 / end 0.8; outward live 1.5 / end 0.4 — outward
        // stays stricter so a stray outward flick cannot minimise
        // everything). The old "drag from anywhere to the switch
        // edge = next window" rule is gone with the cycle.
        if switchAppEnabled {
            let fromSwitchEdge = switchEdgeIsLeft
                ? start.x <= Self.edgeZone
                : start.x >= width - Self.edgeZone
            if fromSwitchEdge {
                let movingInward = switchEdgeIsLeft ? dx > 0 : dx < 0
                let dominant = movingInward
                    ? (live ? abs(dx) >= 0.9 * abs(dy) : abs(dx) > 0.8 * abs(dy))
                    : (live ? abs(dx) >= 1.5 * abs(dy) : abs(dx) > 0.4 * abs(dy))
                let threshold = movingInward
                    ? (live ? Self.liveSwitchInward : Self.endSwitchInward)
                    : (live ? Self.liveSwitchOutward : Self.endSwitchOutward)
                if dominant, abs(dx) > threshold * switchSensitivityScale {
                    return .toggleDesktop
                }
            }
        }
        // MARK: Dock edge — toggle the Dock (v18)
        // The Dock's own UIScreenEdgePanGestureRecognizer never
        // fired inside fullscreen guest apps (v17), but this UIPan
        // does receive those touches — so this recognizer drives
        // the Dock directly. The Dock edge is the other edge
        // (left-handed = right edge). v23: lower half only (the
        // midline rule is enforced in shouldReceive/judgeLive/
        // judgeEnded/funnelTouchBegan); no sensitivity scaling, no
        // velocity — the original Dock only asked how far the swipe
        // travelled: 30 pt, horizontal-dominant (the dominance
        // guard replaces the inward-only enforcement that
        // UIScreenEdgePan had for free, so a vertical scroll
        // starting at the edge cannot pop the Dock out). Either
        // direction toggles — a toggle has no direction.
        do {
            let dockEdgeIsLeft = !leftHanded
            let fromDockEdge = dockEdgeIsLeft
                ? start.x <= Self.edgeZone
                : start.x >= width - Self.edgeZone
            if fromDockEdge {
                let dockDominant = live
                    ? abs(dx) >= 0.9 * abs(dy)
                    : abs(dx) > 0.8 * abs(dy)
                if dockDominant, abs(dx) > Self.dockToggleDistance {
                    return .toggleDock
                }
            }
        }
        return nil
    }

    /// Performs a judged gesture action. The desktop toggle has
    /// the 0.35 s lock, so one swipe can never fire twice.
    private func perform(_ action: GestureAction) {
        switch action {
        case .toggleDesktop:
            toggleDesktop()
        case .toggleDock:
            toggleDock()
        }
    }

    /// v19: mirror the gesture settings (standard suite) into the
    /// App Group suite, so the guest-process funnel reads the same
    /// values — the guest process cannot see the host's standard
    /// defaults, and the keys (LCEdgeGesturesEnabled,
    /// LCEdgeSwipeEnabled, LCEdgeSwipeLeftHanded,
    /// LCEdgeSwipeThreshold, LCEdgeSwipeVerticalZone) all live in
    /// the standard suite (LCSettingsBackup). Only writes keys
    /// that actually changed. Called on install and whenever the
    /// standard suite changes (observer in init); the guest reads
    /// them live on every edge touch, so a flip in Settings takes
    /// effect on the next swipe inside an app. Deliberately NOT a
    /// backup key: these are mirrors of live settings, not user
    /// data to back up.
    @objc private func syncGestureSettingsToAppGroup() {
        let shared = LCUtils.appGroupUserDefault
        let bools: [(String, Bool)] = [
            (Self.masterEnabledKey, edgeGesturesEnabled),
            (Self.switchEnabledKey, switchAppEnabled),
            (Self.leftHandedKey, leftHanded),
        ]
        for (key, value) in bools {
            if shared.object(forKey: key) == nil || shared.bool(forKey: key) != value {
                shared.set(value, forKey: key)
            }
        }
        let threshold = Double(switchThreshold)
        if shared.object(forKey: Self.switchThresholdKey) == nil
            || shared.double(forKey: Self.switchThresholdKey) != threshold {
            shared.set(threshold, forKey: Self.switchThresholdKey)
        }
        let zone = verticalZone
        if shared.string(forKey: Self.verticalZoneKey) != zone {
            shared.set(zone, forKey: Self.verticalZoneKey)
        }
        // v28: the guest funnel must know whether the Dock edge
        // opens cards (allowed even when the taskbar is hidden by
        // setting) or the original taskbar (hidden means hidden).
        let style = dockGestureStyle
        if shared.string(forKey: Self.dockGestureStyleKey) != style {
            shared.set(style, forKey: Self.dockGestureStyleKey)
        }
    }

    /// v23: the Dock edge only fires in the lower half of the
    /// screen (start below the screen midline), to stop accidental
    /// triggers. Independent of the trigger-zone setting, which
    /// governs only the Show-Desktop toggle.
    private func isBelowMidline(y: CGFloat, width: CGFloat, height: CGFloat) -> Bool {
        y >= height * (verticalZone == "quarter" ? 0.75 : (2.0 / 3.0))
    }

    /// Vertical trigger band check for the gesture's start point.
    /// "full" = whole edge height; "middle" = y 55%-93% (default —
    /// the enhanced build's hardcoded wide band); "lower" = y
    /// 70%-90% (narrow band). This setting is OUR OWN — the
    /// enhanced build has no trigger-zone setting. In v16 this
    /// setting governs the Show-Desktop toggle; the Dock gesture
    /// uses its own rule instead (v23: below the screen midline),
    /// not this band.
    private func isInsideVerticalBand(y: CGFloat, width: CGFloat, height: CGFloat) -> Bool {
        switch verticalZone {
        case "full":
            return true
        case "lower":
            return y >= height * (2.0 / 3.0)
        case "quarter":
            return y >= height * 0.75
        default: // "middle" and any unknown value
            return y >= height * 0.55 && y <= height * 0.93
        }
    }

    // MARK: - Show-Desktop toggle (v14) + window lookup (D)

    /// UUID of the frontmost visible window, or nil when the app list
    /// is showing (no window frontmost).
    ///
    /// v14 (D — the v13 log root cause): the old implementation
    /// matched the hierarchy view against the model's stored view
    /// by identity (`$0.view === view`). That fails whenever the
    /// model holds a stale or nil view — e.g. the native-window
    /// path registers view=nil first, or a re-created window brings
    /// a new view object while the model keeps the old one — and
    /// then currentUUID is nil inside a guest app even though a
    /// window is frontmost. The new implementation reads the UUID
    /// from the LIVE hierarchy instead: the frontmost visible
    /// subview's own view-controller carries its dataUUID (the same
    /// mapping VirtualWindowsHostView uses for status-bar taps:
    /// frontmost view -> _viewDelegate -> DecoratedAppSceneViewController).
    /// The identity match stays as a fallback, then the persisted
    /// last-switched UUID.
    private func currentWindowUUID() -> String? {
        // MultitaskDockManager is iOS 16+ only; on iOS 15 there is no
        // frontmost window to report.
        guard #available(iOS 16.0, *) else { return nil }
        let dock = MultitaskDockManager.shared
        for view in dock.windowHostingView.subviews.reversed() where !view.isHidden {
            if let vc = view._viewDelegate() as? DecoratedAppSceneViewController,
               let uuid = vc.dataUUID, !uuid.isEmpty {
                return uuid
            }
            if let uuid = dock.apps.first(where: { $0.view === view })?.appUUID {
                return uuid
            }
        }
        return nil
    }

    /// Show-Desktop toggle (v14): one swipe from the switch edge
    /// minimizes every open window (back to the grid home) and
    /// remembers the frontmost window; the next swipe restores just
    /// that one window — like Windows "Show Desktop". Both
    /// directions fire a medium haptic, and the 0.35 s lock gates
    /// the toggle so one swipe can never fire twice.
    private func toggleDesktop() { if #available(iOS 16.0, *) { LCStageManager.layoutLog("toggleDesktop minimized=\(allWindowsMinimized)") }
        // MultitaskDockManager is iOS 16+ only; on iOS 15 there are
        // no multitask windows to toggle.
        guard #available(iOS 16.0, *) else { return }
        // v28: a desktop swipe while the card switcher is open first
        // takes the overlay away, then applies the normal toggle to
        // the windows underneath it.
        if LCAppSwitcherManager.shared.isVisible {
            LCAppSwitcherManager.shared.dismiss(animated: false)
        }
        // v35: on stage, the same swipe that opened it goes
        // straight to the desktop (native toggle logic, Zoe).
        // Blank tap / maximise button still restore fullscreen.
        if LCStageManager.shared.isActive {
            guard Date() >= lockedUntil else { return }
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            log("stage show-desktop via desktop-edge")
            let selected = LCStageManager.shared.selectedUUID
            LCStageManager.shared.exit(restore: true, preserveDesktop: true)
            showDesktopFromSwitcher(currentUUID: selected)
            return
        }
        // One swipe = one toggle (0.35 s lock).
        guard Date() >= lockedUntil else {
            log("desktop-toggle NO-OP locked")
            return
        }
        let dock = MultitaskDockManager.shared
        let apps = dock.apps
        // No window at all: nothing to do.
        guard !apps.isEmpty else {
            log("desktop-toggle NO-OP no-apps")
            return
        }
        // Self-heal: if a window is frontmost (opened or brought
        // forward by another path after a minimize-all), the stored
        // state is stale — a frontmost window means we are NOT in
        // the minimized state, so this swipe must minimize.
        if allWindowsMinimized, currentWindowUUID() != nil {
            allWindowsMinimized = false
        }
        lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !allWindowsMinimized {
            // Minimize all: remember the frontmost window first so
            // the next swipe can restore exactly it (not all windows).
            lastActiveWindowUUID = currentWindowUUID() ?? lastSwitchedUUID ?? apps.last?.appUUID
            // v78: remember every visible window frame (split
            // pair included), not just the frontmost (Zoe).
            savedDesktopFrames = [:]
            for app in apps {
                if let view = app.view, !view.isHidden {
                    savedDesktopFrames[app.appUUID] = view.frame
                }
            }
            if let uuid = lastActiveWindowUUID {
                savedDesktopFrame = savedDesktopFrames[uuid]
            }
            log("desktop-toggle minimize-all count=\(apps.count) lastActive=\(lastActiveWindowUUID ?? "nil")")
            for app in apps {
                minimizeWindow(uuid: app.appUUID)
            }
            allWindowsMinimized = true
        } else {
            // Restore: only the last active window, not all of them.
            // If it is gone (auto-closed while minimized), fall back
            // to the most recently opened window.
            let uuid = lastActiveWindowUUID ?? apps.last?.appUUID
            log("desktop-toggle restore uuid=\(uuid ?? "nil")")
            let frames = savedDesktopFrames
            for (frameUUID, frame) in frames {
                if let app = dock.apps.first(where: { $0.appUUID == frameUUID }) {
                    app.view?.frame = frame
                }
            }
            if let uuid, dock.bringMultitaskViewToFront(uuid: uuid) {
                for (frameUUID, frame) in frames {
                    if let app = dock.apps.first(where: { $0.appUUID == frameUUID }) {
                        app.view?.frame = frame
                        app.view?.isHidden = false
                        app.view?.alpha = 1
                    }
                }
                NotificationCenter.default.post(
                    name: Notification.Name("LCSplitChanged"), object: nil)
                log("desktop-toggle restore ok uuid=\(uuid)")
            } else if let fallback = apps.last?.appUUID, fallback != uuid {
                log("desktop-toggle restore fallback uuid=\(fallback)")
                _ = dock.bringMultitaskViewToFront(uuid: fallback)
            } else {
                log("desktop-toggle restore FAILED uuid=\(uuid ?? "nil")")
            }
            allWindowsMinimized = false
        }
    }

    // MARK: - Card switcher callbacks (v28)

    /// Blank-space tap in the card switcher: like tapping the
    /// background of the iOS app switcher, everything minimises
    /// and the LiveContainer home shows. The frontmost app is
    /// remembered so the desktop-edge swipe restores it.
    func showDesktopFromSwitcher(currentUUID: String?) { if #available(iOS 16.0, *) { LCStageManager.layoutLog("showDesktop") }
        guard #available(iOS 16.0, *) else { return }
        let dock = MultitaskDockManager.shared
        guard !dock.apps.isEmpty else {
            allWindowsMinimized = false
            return
        }
        lastActiveWindowUUID = currentUUID ?? currentWindowUUID()
            ?? lastSwitchedUUID ?? dock.apps.last?.appUUID
        savedDesktopFrames = [:]
        for app in dock.apps {
            if let view = app.view, !view.isHidden {
                savedDesktopFrames[app.appUUID] = view.frame
            }
        }
        if let uuid = lastActiveWindowUUID {
            savedDesktopFrame = savedDesktopFrames[uuid]
        }
        log("switcher show-desktop count=\(dock.apps.count) lastActive=\(lastActiveWindowUUID ?? "nil")")
        for app in dock.apps {
            minimizeWindow(uuid: app.appUUID)
        }
        allWindowsMinimized = true
        NotificationCenter.default.post(name: Notification.Name("LCSplitChanged"), object: nil)
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// A card was tapped and its window brought forward.
    func noteSwitcherSelected(uuid: String) {
        allWindowsMinimized = false
        lastActiveWindowUUID = uuid
        lastSwitchedUUID = uuid
    }

    /// A card was swiped up and its window closed.
    func noteSwitcherClosed(uuid: String) {
        if lastActiveWindowUUID == uuid {
            lastActiveWindowUUID = nil
        }
        if lastSwitchedUUID == uuid {
            lastSwitchedUUID = nil
        }
        if #available(iOS 16.0, *), MultitaskDockManager.shared.apps.count <= 1 {
            allWindowsMinimized = false
        }
    }

    /// Toggle the Dock (v18): expand if collapsed/hidden, collapse
    /// if expanded. Driven by this UIPan — the Dock's own edge
    /// recognizer is gone. Uses the same 0.35 s lock as the desktop
    /// toggle (shared lockedUntil), so one swipe can never fire
    /// twice and a Dock toggle + desktop toggle cannot fire within
    /// 0.35 s of each other. Haptics follow the original Dock:
    /// medium on hide, light on show.
    private func toggleDock() {
        guard #available(iOS 16.0, *) else { return }
        // One swipe = one toggle (0.35 s lock, shared with the
        // desktop toggle).
        guard Date() >= lockedUntil else {
            log("dock-toggle NO-OP locked")
            return
        }
        let dock = MultitaskDockManager.shared
        // No apps, no Dock to toggle (same guard the Dock's own
        // edge recognizer had).
        guard !dock.apps.isEmpty else {
            log("dock-toggle NO-OP no-apps")
            return
        }
        // v28: the Dock edge has two presentations. Cards are the
        // default; the original taskbar stays one setting away.
        // A second Dock-edge swipe while cards are open dismisses
        // them back to the current app.
        if LCAppSwitcherManager.shared.isVisible {
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            log("switcher dismiss via dock-edge")
            LCAppSwitcherManager.shared.dismiss()
            return
        }
        // v35: Stage Manager toggles like native: swipe opens
        // it, the same swipe again goes to the desktop. Checked
        // before the style so changing the setting mid-stage
        // still exits cleanly.
        if LCStageManager.shared.isActive {
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            log("stage show-desktop via dock-edge")
            let selected = LCStageManager.shared.selectedUUID
            LCStageManager.shared.exit(restore: true, preserveDesktop: true)
            showDesktopFromSwitcher(currentUUID: selected)
            return
        }
        if dockGestureStyle == "stage" {
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            log("stage present current=\(currentWindowUUID() ?? "nil")")
            if dock.isTaskbarOut {
                dock.hideDockToSide()
            }
            _ = LCStageManager.shared.present(currentUUID: LCUtils.appGroupUserDefault.string(forKey: "LCStageCurrentUUID") ?? lastTouchedUUID ?? currentWindowUUID())
            return
        }
        if dockGestureStyle == "cards" {
            lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            log("switcher present style=cards current=\(currentWindowUUID() ?? "nil")")
            if dock.isTaskbarOut {
                dock.hideDockToSide()
            }
            _ = LCAppSwitcherManager.shared.present(
                currentUUID: currentWindowUUID(), style: .cards)
            return
        }
        // The 隐藏快捷栏 switch is authoritative (v18): when the
        // user hid the Dock via the switch, an edge swipe must NOT
        // bring it back. showDockFromHidden refuses too (defense in
        // depth), but checking here keeps the haptic and the log
        // honest.
        guard !dock.isDockHiddenBySetting else {
            log("dock-toggle NO-OP hidden-by-switch")
            return
        }
        lockedUntil = Date().addingTimeInterval(Self.switchLockInterval)
        if dock.isTaskbarOut {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            log("dock-toggle collapse")
            dock.hideDockToSide()
        } else {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            log("dock-toggle expand")
            dock.showDockFromHidden()
        }
    }

    /// Dismiss the Dock from a guest-process tap (v19): the guest
    /// funnel posts when the user taps inside a guest app while
    /// the Dock is expanded. Hide-only — no haptic, same as the
    /// tap-anywhere overlay on the grid. The guest only posts when
    /// the host's mirrored LCDockIsTaskbarOut is true, so this
    /// guard is a second layer.
    private func dismissDockFromGuest() {
        guard #available(iOS 16.0, *) else { return }
        // v28: taps are owned by the card overlay while it is open;
        // a stale guest tap must not collapse anything underneath.
        guard !LCAppSwitcherManager.shared.isVisible, !LCStageManager.shared.isActive else { return }
        let dock = MultitaskDockManager.shared
        guard dock.isTaskbarOut else { return }
        log("dock-dismiss from guest")
        dock.hideDockToSide()
    }

    /// Minimizes one running window through its view delegate —
    /// the same path MultitaskDockManager.minimizeAllWindows uses
    /// (DecoratedAppSceneViewController.minimizeWindow).
    ///
    /// v14 (D): the delegate path used to fail SILENTLY when the
    /// model view was stale or nil (the v13 log symptom: the
    /// minimize ran over and over with no visible effect). It now
    /// falls back to hiding the view directly and recording the
    /// same minimized bookkeeping minimizeWindow records, so
    /// power-saving / auto-close stay consistent.
    private func minimizeWindow(uuid: String) {
        guard #available(iOS 16.0, *) else { return }
        let dock = MultitaskDockManager.shared
        guard let app = dock.apps.first(where: { $0.appUUID == uuid }) else {
            log("minimize FAILED no-app uuid=\(uuid)")
            return
        }
        if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController {
            log("minimize called uuid=\(uuid)")
            // v66: stage centre must not fire stage exit handler
            // (it brought next app over desktop, Zoe).
            if vc.isOnStage { vc.clearStageState() }
            app.view?.isHidden = true
            vc.minimizeWindow()
            return
        }
        guard let view = app.view else {
            log("minimize FAILED no-view uuid=\(uuid)")
            return
        }
        log("minimize fallback hide-view uuid=\(uuid)")
        view.layer.removeAllAnimations()
        view.alpha = 0
        view.isHidden = true
        view.transform = .identity
        if let superview = view.superview {
            superview.sendSubviewToBack(view)
        }
        recordMinimized(bundleId: app.appInfo?.bundleIdentifier())
    }

    /// Records a minimized window the same way
    /// DecoratedAppSceneViewController.minimizeWindow does, so the
    /// keep-alive power-saving skip and the auto-close timer see it.
    private func recordMinimized(bundleId: String?) {
        guard let bundleId = bundleId, !bundleId.isEmpty else { return }
        let defaults = LCUtils.appGroupUserDefault
        var minimised = defaults.array(forKey: "LCMinimizedAppBundlePaths") as? [String] ?? []
        if !minimised.contains(bundleId) {
            minimised.append(bundleId)
            defaults.set(minimised, forKey: "LCMinimizedAppBundlePaths")
        }
        var minimisedAt = defaults.dictionary(forKey: "LCMinimizedAtTimestamps") ?? [:]
        minimisedAt[bundleId] = Date().timeIntervalSince1970
        defaults.set(minimisedAt, forKey: "LCMinimizedAtTimestamps")
    }

    // MARK: - UIGestureRecognizerDelegate

    /// Touch filtering, copied from the enhanced build's
    /// `gestureRecognizer:shouldReceive:` (rea report §2.2).
    /// Decides whether this recognizer should even track a touch:
    /// 0. Dock edge (v18): a touch starting on the Dock edge is
    ///    tracked by THIS recognizer — it drives the Dock directly
    ///    now (the Dock's own edge recognizer never fired inside
    ///    fullscreen guest apps). v23: a Dock-edge touch fires only
    ///    below the screen midline (check 2). The switch edge is
    ///    left when left-handed, right when right-handed.
    /// 1. The recognizer must sit on a UIWindow (ours always does;
    ///    the check is defensive). One recognizer per normal-level
    ///    window covers both the app-list layer and the guest-app
    ///    layer (v12: the key window alone missed touches inside
    ///    guest apps, which live in their own window layer).
    /// 2. Vertical trigger band: a touch starting outside the band
    ///    is ignored entirely (same check as the judging path).
    ///    Pure arithmetic, so it runs first (v13 smoothness) and
    ///    short-circuits most touches before any hierarchy walk.
    ///    (v23: the Dock edge uses the midline rule here instead
    ///    of this band; the switch edge uses this band.)
    /// 3. UIControl protection: a touch on a button/control in the
    ///    middle of the screen (44 pt from either edge) belongs to
    ///    the control, not to the edge gesture; only touches on
    ///    controls hugging the edge are allowed through.
    /// 4. Slider / progress protection: a touch on (or inside) a
    ///    slider, scrubber, seek bar or progress view never starts
    ///    an edge gesture — dragging a video progress bar is safe.
    ///    Checks 3 and 4 share one hierarchy walk (v13).
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        guard let window = gestureRecognizer.view as? UIWindow else {
            // v12 diagnostics: no location to check the edge zone
            // against, and this should never happen — log it always.
            let viewName = gestureRecognizer.view.map { String(describing: type(of: $0)) } ?? "nil"
            log("shouldReceive REJECT not-a-window view=\(viewName)")
            return false
        }
        let location = touch.location(in: window)
        if #available(iOS 16.0, *) {
            for view in MultitaskDockManager.shared.windowHostingView.subviews.reversed() where !view.isHidden && view.frame.contains(location) {
                if let uuid = MultitaskDockManager.shared.apps.first(where: { $0.view === view })?.appUUID {
                    lastTouchedUUID = uuid
                    break
                }
            }
        }
        let width = window.bounds.width
        // Only edge-zone touches are logged: a mid-screen tap being
        // rejected is normal and would flood the log.
        let inEdgeZone = location.x <= Self.edgeZone || location.x >= width - Self.edgeZone
        // v18: the Dock edge belongs to THIS recognizer now. The
        // Dock's own UIScreenEdgePanGestureRecognizer
        // (MultitaskDockView) never fired inside fullscreen guest
        // apps, but this recognizer does receive those touches
        // (v17 log: 232 REJECT dock-edge), so it drives the Dock
        // directly. The switch edge is left when left-handed, right
        // when right-handed; the Dock edge is the other one. v23:
        // a Dock-edge touch fires only below the screen midline
        // (lower half), to stop accidental triggers. The
        // control/slider checks below still apply.
        let dockEdgeIsLeft = !leftHanded
        let onDockEdge = dockEdgeIsLeft
            ? location.x <= Self.edgeZone
            : location.x >= width - Self.edgeZone
        let viewName = touch.view.map { String(describing: type(of: $0)) } ?? "nil"
        // v13 smoothness: the vertical-band check is pure arithmetic,
        // so it runs first — most touches are rejected here before
        // any hierarchy walk. (A drag-to-edge gesture also starts
        // inside the band, so moving the check up is safe.)
        // v23: Dock-edge touches fire only below the screen midline
        // (lower half); the switch edge keeps the band check.
        if onDockEdge {
            if !isBelowMidline(y: location.y, width: window.bounds.width, height: window.bounds.height) {
                if inEdgeZone {
                    log("shouldReceive REJECT dock-above-midline at=\(pointString(location)) view=\(viewName)")
                }
                return false
            }
        } else if !isInsideVerticalBand(y: location.y, width: window.bounds.width, height: window.bounds.height) {
            if inEdgeZone {
                log("shouldReceive REJECT outside-band at=\(pointString(location)) zone=\(verticalZone) view=\(viewName)")
            }
            return false
        }
        // One hierarchy walk (v13): the UIControl rule and the
        // slider/progress rule are checked in the same pass.
        switch touchBlocker(touch.view) {
        case .sliderOrProgress:
            if inEdgeZone {
                log("shouldReceive REJECT slider-or-progress at=\(pointString(location)) view=\(viewName)")
            }
            return false
        case .control where location.x >= Self.edgeZone && location.x <= width - Self.edgeZone:
            // Control-in-middle can never reject an edge-zone touch
            // (x is in the middle by definition), so it is not
            // logged — the log only covers edge-zone rejections,
            // and this branch cannot fire for them.
            return false
        case .control, .none:
            break
        }
        return true
    }

    /// What one hierarchy walk found: a UIControl ancestor, a
    /// slider / scrubber / seek bar / progress-view ancestor, or
    /// neither.
    private enum TouchBlocker {
        case none
        case control
        case sliderOrProgress
    }

    /// One walk up the view chain (v13 — replaces the two separate
    /// touchesControl / touchesSliderOrProgress walks): reports
    /// whether the touched view (or an ancestor) is a UIControl or
    /// a slider / scrubber / seek bar / progress view. The slider
    /// rule wins over the control rule: a slider IS a control, but
    /// dragging a video progress bar must be rejected even at the
    /// edge, while a plain edge control may still start a gesture.
    private func touchBlocker(_ view: UIView?) -> TouchBlocker {
        var current = view
        var foundControl = false
        while let view = current {
            if view is UISlider { return .sliderOrProgress }
            let name = String(describing: type(of: view)).lowercased()
            if name.contains("slider") || name.contains("scrub")
                || name.contains("seek") || name.contains("progress") {
                return .sliderOrProgress
            }
            if view is UIControl { foundControl = true }
            current = view.superview
        }
        return foundControl ? .control : .none
    }

    /// Let scroll views and other recognizers work at the same time;
    /// this manager only judges the gesture when it ends, and it
    /// never cancels touches in the view.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}
