//
//  LCStageManager.swift
//  LiveContainerSwiftUI
//
//  iPad Stage Manager, adapted to iPhone portrait (v31).
//
//  Unlike the system-card switcher (snapshots in an overlay), the
//  centre window here is the real guest window, shrunk to the
//  stage rect and fully operable (v33: the window bar stays on
//  the centre window — top or bottom per the 底部窗口栏 setting
//  — so minimise / maximise / close are one tap away and exit
//  never fights the guest app for swipes).
//  Recent apps stack down a rail on the left as snapshot
//  thumbnails; tapping one swaps it into the centre live.
//  Tapping the blank background, or the Dock-edge swipe again,
//  leaves stage and restores the centre window (fullscreen if it
//  was maximised before, otherwise its old windowed frame).
//  Maximising / minimising / closing the centre window from its
//  title bar also leaves stage (DecoratedAppSceneViewController
//  reports it through stageExitHandler).
//

import UIKit

@available(iOS 16.0, *)
final class LCStageManager: NSObject, UIScrollViewDelegate {
    static let shared = LCStageManager()

    private(set) var isActive = false
    private(set) var selectedUUID: String?

    private var background: UIView?
    private var rail: UIView?
    private var railScroll: UIScrollView?
    private var thumbs: [(app: DockAppModel, container: UIView, image: UIImageView)] = []
    /// Windows this manager minimised itself; restoring those
    /// directly is safe (they were on stage seconds ago), while
    /// windows minimised long ago go through bringMultitaskViewToFront
    /// so the auto-close check still applies.
    private var stageMinimized = Set<String>()
    private var requestGeneration = 0
    private var lastSwapAt = Date.distantPast
    /// v57: per-app stage frame remembered until the app closes (Zoe).
    private var savedFrames: [String: CGRect] = [:]
    /// v77: desktop frames captured on entering stage; stage
    /// default size must not overwrite them unless the user
    /// resizes on stage (Zoe).
    private var desktopFrames: [String: CGRect] = [:]
    private var stageAdjusted = false
    private var splitDivider: UIView?
    private var splitTopUUID: String?
    private var splitBottomUUID: String?

    private static let snapshotRequestNotification =
        "com.kdt.livecontainer.switcher.snapshot.request"
    private static let snapshotDoneNotification =
        "com.kdt.livecontainer.switcher.snapshot.done"

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshSplitDivider),
            name: Notification.Name("LCSplitChanged"), object: nil)
        // v80: lock/unlock re-layouts windows and breaks split;
        // reapply recorded split frames on becoming active (Zoe).
        NotificationCenter.default.addObserver(
            self, selector: #selector(reapplySplitOnForeground),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(reapplySplitOnForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let manager = Unmanaged<LCStageManager>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { manager.bringFrontFromGuest() }
            },
            "com.kdt.livecontainer.window.bringfront" as CFString,
            nil, .deliverImmediately)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let manager = Unmanaged<LCStageManager>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { manager.applyTwoFingerTransform() }
            },
            "com.kdt.livecontainer.stage.transform" as CFString,
            nil, .deliverImmediately)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let manager = Unmanaged<LCStageManager>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { manager.resetCentreFrame() }
            },
            "com.kdt.livecontainer.stage.reset" as CFString,
            nil, .deliverImmediately)
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let manager = Unmanaged<LCStageManager>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { manager.reloadThumbnails() }
            },
            Self.snapshotDoneNotification as CFString,
            nil,
            .deliverImmediately)
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow && $0.windowLevel == .normal }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first { $0.windowLevel == .normal }
    }

    private func decoratedVC(for app: DockAppModel) -> DecoratedAppSceneViewController? {
        app.view?._viewDelegate() as? DecoratedAppSceneViewController
    }

    /// Recent-first order, current app first.
    private func orderedApps(currentUUID: String?) -> [DockAppModel] {
        let dock = MultitaskDockManager.shared
        var recentFirst: [DockAppModel] = []
        var seen = Set<String>()
        for view in dock.windowHostingView.subviews.reversed()
        where !view.isHidden && view.alpha > 0.05 {
            let uuid = (view._viewDelegate() as? DecoratedAppSceneViewController)?.dataUUID
                ?? dock.apps.first(where: { $0.view === view })?.appUUID
            guard let uuid, !seen.contains(uuid),
                  let app = dock.apps.first(where: { $0.appUUID == uuid }) else { continue }
            seen.insert(uuid)
            recentFirst.append(app)
        }
        for app in dock.apps.reversed() where !seen.contains(app.appUUID) {
            seen.insert(app.appUUID)
            recentFirst.append(app)
        }
        if let currentUUID,
           let index = recentFirst.firstIndex(where: { $0.appUUID == currentUUID }),
           index != 0 {
            let current = recentFirst.remove(at: index)
            recentFirst.insert(current, at: 0)
        }
        return recentFirst
    }

    private func centreFrame(in window: UIWindow) -> CGRect {
        let bounds = window.bounds
        let width = max(220, bounds.width - 84)
        let aspect = bounds.width / max(1, bounds.height)
        let height = width / aspect
        return CGRect(x: 72, y: max(window.safeAreaInsets.top + 8, (bounds.height - height) / 2),
                      width: width, height: height)
    }

    // MARK: - Enter / exit

    @discardableResult
    func present(currentUUID: String?) -> Bool {
        guard !isActive else { return true }
        let dock = MultitaskDockManager.shared
        let ordered = orderedApps(currentUUID: currentUUID)
        guard let selected = ordered.first, let window = keyWindow() else { return false }

        // Capture desktop layout before stage default size
        // replaces it; only a resize on stage overwrites (Zoe v77).
        desktopFrames = [:]
        stageAdjusted = false
        for app in ordered {
            if let view = app.view, !view.isHidden {
                desktopFrames[app.appUUID] = view.frame
                savedFrames[app.appUUID] = view.frame
            }
        }
        splitDivider?.removeFromSuperview(); splitDivider = nil
        isActive = true
        LCUtils.appGroupUserDefault.set(true, forKey: "LCStageActive")
        selectedUUID = selected.appUUID
        stageMinimized = []

        installBackground(in: window)
        installRail(in: window)
        rebuildThumbnails()
        requestFreshSnapshots()

        // Everyone else goes to the rail (minimised); the selected
        // window becomes the live centre.
        for app in ordered where app.appUUID != selected.appUUID {
            if let vc = decoratedVC(for: app), !(app.view?.isHidden ?? true) {
                vc.clearStageState()
                stageMinimized.insert(app.appUUID)
                vc.minimizeWindow()
            }
        }
        bringToCentre(selected, in: window)
        return true
    }

    /// Leaves stage. With restore, the centre window goes back to
    /// how it was before stage; without, its frame is left as the
    /// caller (title-bar maximise/minimise/close, desktop toggle)
    /// is already handling it.
    func exit(restore: Bool, preserveDesktop: Bool = false, forceFullscreen: Bool = false) {
        guard isActive else { return }
        if forceFullscreen { clearSplitRecord() }
        isActive = false
        LCUtils.appGroupUserDefault.set(false, forKey: "LCStageActive")
        let selected = selectedUUID.flatMap { uuid in
            MultitaskDockManager.shared.apps.first { $0.appUUID == uuid }
        }
        selectedUUID = nil
        stageMinimized = []
        thumbs = []

        let background = self.background
        let rail = self.rail
        self.background = nil
        self.rail = nil
        self.railScroll = nil
        UIView.animate(withDuration: 0.25, animations: {
            background?.alpha = 0
            rail?.alpha = 0
            rail?.transform = CGAffineTransform(translationX: -24, y: 0)
        }, completion: { _ in
            background?.removeFromSuperview()
            rail?.removeFromSuperview()
        })

        if let selected, let vc = decoratedVC(for: selected) {
            if (restore || preserveDesktop) && !forceFullscreen && !stageAdjusted && !desktopFrames.isEmpty {
                // Back to the exact desktop layout (incl. split
                // ratio); stage default never overwrote it.
                vc.clearStageState()
                for (uuid, frame) in desktopFrames {
                    if let app = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == uuid }),
                       let view = app.view {
                        view.isHidden = false; view.alpha = 1; view.frame = frame
                        decoratedVC(for: app)?.updateOriginalFrame()
                        decoratedVC(for: app)?.applyScalePolicyForCurrentFrame()
                    }
                }
                refreshSplitDivider()
            } else if restore {
                // v82: fullscreen means clean screen — collapse
                // taskbar so window bar hides too (Zoe).
                MultitaskDockManager.shared.hideDockToSide()
                // v85: fullscreen clean — other windows hidden,
                // their bars must not peek at bottom (Zoe).
                if forceFullscreen || desktopFrames.isEmpty {
                    for app in MultitaskDockManager.shared.apps where app.appUUID != selected.appUUID {
                        app.view?.isHidden = true
                    }
                }
                vc.exitStageRestore()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    MultitaskDockManager.shared.refreshWindowTitleBars()
                }
            } else {
                vc.clearStageState()
            }
            LCEdgeGestureManager.shared.noteSwitcherSelected(uuid: selected.appUUID)
        }
    }

    /// v63: two-finger pinch resizes, two-finger drag moves (Zoe).
    private func applyTwoFingerTransform() {
        // v69: adjusting leaves stage into desktop window mode;
        // latest adjustment overwrites previous memory (Zoe).
        if isActive, let uuid = selectedUUID,
           let app = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == uuid }),
           let view = app.view {
            let keep = view.frame
            exit(restore: false)
            view.frame = keep
            view.isHidden = false
            view.alpha = 1
            savedFrames[uuid] = keep
        }
        guard let uuid = selectedUUID ?? MultitaskDockManager.shared.apps.last?.appUUID,
              let app = MultitaskDockManager.shared.apps
                .first(where: { $0.appUUID == uuid }),
              let view = app.view, let window = keyWindow() else { return }
        let d = LCUtils.appGroupUserDefault
        let scale = d.double(forKey: "LCStagePinchScale")
        let dx = d.double(forKey: "LCStageMoveX")
        let dy = d.double(forKey: "LCStageMoveY")
        guard scale > 0.9, scale < 1.1 else { return }
        let dampScale = 1 + (scale - 1) * 0.5
        var frame = view.frame
        let ratio = frame.size.width / window.bounds.width
        let centre = CGPoint(x: frame.midX + dx * ratio, y: frame.midY + dy * ratio)
        let scaleX = d.double(forKey: "LCStagePinchScaleX")
        let scaleY = d.double(forKey: "LCStagePinchScaleY")
        frame.size.width = min(window.bounds.width,
                               max(160, frame.size.width * (scaleX > 0.9 && scaleX < 1.1 ? 1 + (scaleX - 1) * 0.5 : dampScale)))
        frame.size.height = min(window.bounds.height,
                                max(160, frame.size.height * (scaleY > 0.9 && scaleY < 1.1 ? 1 + (scaleY - 1) * 0.5 : dampScale)))
        frame.origin.x = centre.x - frame.size.width / 2
        frame.origin.y = centre.y - frame.size.height / 2
        view.frame = frame
        savedFrames[uuid] = frame
    }

    /// v77: draggable centre line between two stacked split
    /// windows adjusts the ratio (Zoe, zContainer reference).
    private func persistSplitFrames() {
        var dict: [String: [Double]] = [:]
        for (uuid, frame) in savedFrames {
            dict[uuid] = [frame.origin.x, frame.origin.y, frame.width, frame.height]
        }
        LCUtils.appGroupUserDefault.set(dict, forKey: "LCSplitFrames")
        LCUtils.appGroupUserDefault.set(true, forKey: "LCSplitActive")
    }

    private func clearSplitRecord() {
        // v82: manual fullscreen exits split; foreground must
        // not force it back (Zoe).
        LCUtils.appGroupUserDefault.set(false, forKey: "LCSplitActive")
        LCUtils.appGroupUserDefault.removeObject(forKey: "LCSplitFrames")
        splitDivider?.removeFromSuperview(); splitDivider = nil
    }

    @objc private func captureSplitOnBackground() {
        // Keep last-action layout: if split pair visible now,
        // persist exact frames/ratio; otherwise clear so return
        // never forces split.
        let visible = MultitaskDockManager.shared.apps.filter { app in
            guard let v = app.view else { return false }
            return !v.isHidden && v.alpha > 0.1
        }
        if visible.count >= 2 {
            var dict: [String: [Double]] = [:]
            for app in visible.prefix(2) {
                let f = app.view!.frame
                dict[app.appUUID] = [f.origin.x, f.origin.y, f.size.width, f.size.height]
            }
            // only treat as split if stacked full-width
            let fs = visible.prefix(2).map { $0.view!.frame }
            // v84: true split only — full width, no overlap,
            // heights fill screen. A centred small window over
            // another app is NOT split (Zoe).
            let screenH = visible[0].view!.window?.bounds.height ?? 852
            let screenW = visible[0].view!.window?.bounds.width ?? 393
            let stacked = (abs(fs[0].minY - fs[1].maxY) < 8 || abs(fs[1].minY - fs[0].maxY) < 8)
                && fs.allSatisfy { $0.width > screenW * 0.95 }
                && abs(fs[0].height + fs[1].height - screenH) < 12
                && !fs[0].intersects(fs[1])
            if stacked {
                LCUtils.appGroupUserDefault.set(dict, forKey: "LCSplitFrames")
                LCUtils.appGroupUserDefault.set(true, forKey: "LCSplitActive")
                return
            }
        }
        clearSplitRecord()
    }

    @objc private func reapplySplitOnForeground() {
        guard LCUtils.appGroupUserDefault.bool(forKey: "LCSplitActive") else { return }
        // v81: home-indicator swipe / lock re-layouts windows;
        // force recorded split back, repeatedly while settling.
        if let dict = LCUtils.appGroupUserDefault.dictionary(forKey: "LCSplitFrames") {
            for (uuid, value) in dict {
                if let arr = value as? [Double], arr.count == 4 {
                    savedFrames[uuid] = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
                }
            }
        }
        for delay in [0.1, 0.5, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.isActive else { return }
                for (uuid, frame) in self.savedFrames {
                    if let app = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == uuid }),
                       let view = app.view {
                        view.isHidden = false
                        view.alpha = 1
                        view.frame = frame
                        self.decoratedVC(for: app)?.applyScalePolicyForCurrentFrame()
                    }
                }
                self.refreshSplitDivider()
            }
        }
    }

    @objc func refreshSplitDivider() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isActive, let window = self.keyWindow() else {
                self?.splitDivider?.removeFromSuperview(); self?.splitDivider = nil; return
            }
            let visible = MultitaskDockManager.shared.apps.compactMap { app -> (String, UIView)? in
                guard let v = app.view, !v.isHidden, v.alpha > 0.05,
                      v.frame.width > window.bounds.width * 0.9 else { return nil }
                return (app.appUUID, v)
            }.sorted { $0.1.frame.minY < $1.1.frame.minY }
            guard visible.count >= 2 else {
                self.splitDivider?.removeFromSuperview(); self.splitDivider = nil; return
            }
            let top = visible[0], bottom = visible[1]
            // v78: split pair moved into overlap -> snap back to
            // recorded split frames instead of losing split (Zoe).
            if top.1.frame.intersects(bottom.1.frame),
               let topFrame = self.savedFrames[top.0],
               let bottomFrame = self.savedFrames[bottom.0],
               abs(topFrame.maxY - bottomFrame.minY) < 60 {
                // Small overlap snaps back; dragging far (>120pt
                // from recorded place) exits split on purpose.
                let topMoved = abs(top.1.frame.minY - topFrame.minY)
                    + abs(top.1.frame.minX - topFrame.minX)
                let bottomMoved = abs(bottom.1.frame.minY - bottomFrame.minY)
                    + abs(bottom.1.frame.minX - bottomFrame.minX)
                if topMoved <= 120 && bottomMoved <= 120 {
                    top.1.frame = topFrame
                    bottom.1.frame = bottomFrame
                } else {
                    self.savedFrames.removeValue(forKey: top.0)
                    self.savedFrames.removeValue(forKey: bottom.0)
                    self.splitDivider?.removeFromSuperview()
                    self.splitDivider = nil
                    return
                }
            }
            guard abs(top.1.frame.maxY - bottom.1.frame.minY) < 60,
                  top.1.frame.minY < 80,
                  bottom.1.frame.maxY > window.bounds.height - 80 else {
                self.splitDivider?.removeFromSuperview(); self.splitDivider = nil; return
            }
            self.splitTopUUID = top.0; self.splitBottomUUID = bottom.0
            self.savedFrames[top.0] = top.1.frame
            self.savedFrames[bottom.0] = bottom.1.frame
            self.persistSplitFrames()
            let y = top.1.frame.maxY
            let divider = self.splitDivider ?? UIView()
            divider.frame = CGRect(x: 0, y: y - 16, width: window.bounds.width, height: 32)
            divider.backgroundColor = .clear
            if divider.superview == nil {
                let pill = UIView(frame: CGRect(x: (window.bounds.width - 56) / 2, y: 13, width: 56, height: 6))
                pill.backgroundColor = UIColor.label.withAlphaComponent(0.45)
                pill.layer.cornerRadius = 3
                pill.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin]
                divider.addSubview(pill)
                divider.addGestureRecognizer(UIPanGestureRecognizer(
                    target: self, action: #selector(self.splitDividerPanned(_:))))
                window.addSubview(divider)
            }
            window.bringSubviewToFront(divider)
            self.splitDivider = divider
        }
    }

    @objc private func splitDividerPanned(_ gesture: UIPanGestureRecognizer) {
        guard let window = keyWindow(),
              let topUUID = splitTopUUID, let bottomUUID = splitBottomUUID,
              let top = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == topUUID })?.view,
              let bottom = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == bottomUUID })?.view
        else { return }
        let y = min(window.bounds.height * 0.75,
                    max(window.bounds.height * 0.25, gesture.location(in: window).y))
        top.frame = CGRect(x: 0, y: 0, width: window.bounds.width, height: y)
        bottom.frame = CGRect(x: 0, y: y, width: window.bounds.width,
                              height: window.bounds.height - y)
        splitDivider?.frame.origin.y = y - 16
        if gesture.state == .ended || gesture.state == .cancelled {
            savedFrames[topUUID] = top.frame
            savedFrames[bottomUUID] = bottom.frame
            persistSplitFrames()
            desktopFrames[topUUID] = top.frame
            desktopFrames[bottomUUID] = bottom.frame
            for uuid in [topUUID, bottomUUID] {
                if let app = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == uuid }) {
                    decoratedVC(for: app)?.updateOriginalFrame()
                    decoratedVC(for: app)?.applyScalePolicyForCurrentFrame()
                }
            }
        }
    }

    private func bringFrontFromGuest() {
        guard !isActive,
              let uuid = LCUtils.appGroupUserDefault.string(forKey: "LCBringFrontUUID"),
              let app = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == uuid }),
              let view = app.view, !view.isHidden else { return }
        view.superview?.bringSubviewToFront(view)
    }

    private func resetCentreFrame() {
        guard isActive, let uuid = selectedUUID,
              let app = MultitaskDockManager.shared.apps
                .first(where: { $0.appUUID == uuid }),
              let view = app.view, let window = keyWindow() else { return }
        savedFrames.removeValue(forKey: uuid)
        UIView.animate(withDuration: 0.3) { view.frame = self.centreFrame(in: window) }
    }

    private func bringToCentre(_ app: DockAppModel, in window: UIWindow) {
        guard let vc = decoratedVC(for: app) else { return }
        selectedUUID = app.appUUID
        vc.stageExitHandler = { [weak self] reason in
            guard let self, self.isActive else { return }
            // Maximise leaves stage (window expands itself).
            // Minimise/close: bring the next rail app to centre;
            // only leave stage when nothing is left.
            if reason == 3 { self.stageAdjusted = true }
            if reason == 0 || reason == 3 {
                let centreUUID = self.selectedUUID
                // 3 = resized on stage, now desktop window mode.
                let keep = self.selectedUUID.flatMap { uuid in
                    MultitaskDockManager.shared.apps.first { $0.appUUID == uuid }
                }?.view?.frame
                let others = self.stageMinimized
                self.exit(restore: false)
                // v74: desktop window mode shows other windows too.
                for otherUUID in others {
                    if let other = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == otherUUID }) {
                        other.view?.isHidden = false
                        other.view?.alpha = 1
                        if let f = self.savedFrames[otherUUID] { other.view?.frame = f }
                    }
                }
                if let keep, let uuid = centreUUID,
                   let app = MultitaskDockManager.shared.apps.first(where: { $0.appUUID == uuid }) {
                    app.view?.frame = keep
                    self.savedFrames[uuid] = keep
                }
                self.refreshSplitDivider()
                return
            }
            let leavingUUID = self.selectedUUID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.isActive,
                      let window = self.keyWindow() else { return }
                let next = self.orderedApps(currentUUID: nil)
                    .first { $0.appUUID != leavingUUID }
                if let next {
                    self.bringToCentre(next, in: window)
                    self.rebuildThumbnails()
                    self.requestFreshSnapshots()
                } else {
                    self.exit(restore: false)
                }
            }
        }
        let frame = centreFrame(in: window) // v69 stage always default (Zoe)
        let wasHidden = app.view?.isHidden ?? false
        // No fullscreen ghost on swap (Zoe, v34): a hidden window
        // is placed at the centre frame before it becomes visible
        // and only fades in — it never flashes fullscreen and
        // shrinks, which is what quick switching used to show.
        if wasHidden && !stageMinimized.contains(app.appUUID) {
            // Minimised long ago: go through the normal restore so
            // the auto-close check applies, kept invisible, then
            // placed at centre and faded in.
            app.view?.alpha = 0
            app.view?.frame = frame
            _ = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: app.appUUID)
            app.view?.frame = frame
            // v38: was 0.36 s of empty stage then a pop (Zoe flash).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                guard let self, self.isActive, self.selectedUUID == app.appUUID else { return }
                app.view?.frame = frame
                vc.enterStage(withFrame: frame)
                UIView.animate(withDuration: 0.22) { app.view?.alpha = 1 }
            }
        } else {
            stageMinimized.remove(app.appUUID)
            if let view = app.view {
                if wasHidden { view.frame = frame }
                view.isHidden = false
                view.alpha = 1
                view.transform = .identity
                view.superview?.bringSubviewToFront(view)
            }
            clearMinimizedRecord(for: vc)
            vc.enterStage(withFrame: frame)

        }
        MultitaskDockManager.shared.bringDockToFront()
        if let rail { window.bringSubviewToFront(rail) }
    }

    private func clearMinimizedRecord(for vc: DecoratedAppSceneViewController) {
        guard let bundleId = vc.appSceneVC.bundleId, !bundleId.isEmpty,
              let defaults = UserDefaults.lcShared() else { return }
        var minimised = defaults.array(forKey: "LCMinimizedAppBundlePaths") as? [String] ?? []
        minimised.removeAll { $0 == bundleId }
        defaults.set(minimised, forKey: "LCMinimizedAppBundlePaths")
        var stamps = defaults.dictionary(forKey: "LCMinimizedAtTimestamps") ?? [:]
        stamps.removeValue(forKey: bundleId)
        defaults.set(stamps, forKey: "LCMinimizedAtTimestamps")
    }

    // MARK: - Background and rail

    private func installBackground(in window: UIWindow) {
        let dock = MultitaskDockManager.shared
        let host = dock.windowHostingView
        guard let superview = host.superview else { return }
        let background = UIView(frame: superview.bounds)
        background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let blur = UIVisualEffectView(
            effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.frame = background.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        background.addSubview(blur)
        let dim = UIView(frame: background.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        background.addSubview(dim)
        // Below the guest windows (so the centre window stays live
        // and visible) but above the home grid; blank taps land
        // here and leave stage.
        superview.insertSubview(background, belowSubview: host)
        let tap = UITapGestureRecognizer(
            target: self, action: #selector(backgroundTapped))
        background.addGestureRecognizer(tap)
        background.addGestureRecognizer(UIPanGestureRecognizer(
            target: self, action: #selector(stagePanned(_:))))
        background.alpha = 0
        UIView.animate(withDuration: 0.3) { background.alpha = 1 }
        self.background = background
    }

    /// v36: swipe on the rail or blank background (never the
    /// centre window) shows the desktop — same direction that
    /// opened stage. Centre-window swipes belong to the app.
    @objc private func stagePanned(_ gesture: UIPanGestureRecognizer) {
        guard isActive else { return }
        let t = gesture.translation(in: gesture.view)
        // v39 follow-finger close (native, restrained): centre
        // window tracks the finger up from the blank below it;
        // release past threshold closes, else springs back.
        if let window = keyWindow(),
           let uuid = selectedUUID,
           let app = MultitaskDockManager.shared.apps
               .first(where: { $0.appUUID == uuid }),
           let view = app.view {
            let startY = gesture.location(in: nil).y - t.y
            if startY > centreFrame(in: window).maxY {
                switch gesture.state {
                case .changed:
                    let dy = min(0, t.y)
                    let scale = max(0.96, 1 + dy / 3000)
                    view.transform = CGAffineTransform(translationX: 0, y: dy)
                        .scaledBy(x: scale, y: scale)
                    return
                case .ended, .cancelled:
                    let velocity = gesture.velocity(in: gesture.view).y
                    if t.y < -70 || velocity < -600 {
                        view.transform = .identity
                        closeCentre()
                    } else {
                        UIView.animate(withDuration: 0.42, delay: 0,
                                       usingSpringWithDamping: 0.82,
                                       initialSpringVelocity: 0.4,
                                       options: [.curveEaseOut]) {
                            view.transform = .identity
                        }
                    }
                    return
                default:
                    return
                }
            }
        }
        guard gesture.state == .changed else { return }
        // Only a swipe starting at the physical screen edge
        // counts (Zoe, v36) — the centre window's own edge is
        // the guest app's back gesture, never ours.
        let start = CGPoint(x: gesture.location(in: nil).x - t.x,
                            y: gesture.location(in: nil).y - t.y)
        // Swipe up from the blank below the centre window closes
        // the centre app (Zoe, v36); next rail app takes centre,
        // or stage exits when nothing is left.
        guard start.x <= 44 else { return }
        guard t.x > 40, abs(t.x) > abs(t.y) * 1.5 else { return }
        gesture.state = .cancelled
        let selected = selectedUUID
        exit(restore: false)
        LCEdgeGestureManager.shared.showDesktopFromSwitcher(currentUUID: selected)
    }

    private func closeCentre() {
        guard let uuid = selectedUUID,
              let app = MultitaskDockManager.shared.apps
                .first(where: { $0.appUUID == uuid }) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        // v39: close with a clean slide-up ghost instead of the
        // guest window's own termination curl (Zoe video).
        if let window = keyWindow(),
           let url = snapshotURL(for: uuid),
           let image = UIImage(contentsOfFile: url.path) {
            let ghost = UIImageView(frame: centreFrame(in: window))
            ghost.image = image
            ghost.contentMode = .scaleAspectFit
            ghost.clipsToBounds = true
            ghost.layer.cornerRadius = 24
            window.addSubview(ghost)
            app.view?.alpha = 0
            UIView.animate(withDuration: 0.3, delay: 0,
                           options: [.curveEaseIn]) {
                ghost.transform = CGAffineTransform(translationX: 0, y: -140)
                    .scaledBy(x: 0.92, y: 0.92)
                ghost.alpha = 0
            } completion: { _ in ghost.removeFromSuperview() }
        }
        stageMinimized.remove(uuid)
        app.view?.isHidden = true
        MultitaskDockManager.shared.closeWindow(app: app)
        savedFrames.removeValue(forKey: uuid)
        deleteSnapshot(for: uuid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.isActive, let window = self.keyWindow() else { return }
            if let next = self.orderedApps(currentUUID: nil)
                .first(where: { $0.appUUID != uuid }) {
                self.bringToCentre(next, in: window)
                self.rebuildThumbnails()
                self.requestFreshSnapshots()
            } else {
                self.exit(restore: false)
            }
        }
    }

    @objc private func backgroundTapped() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        exit(restore: true)
    }

    private func installRail(in window: UIWindow) {
        let rail = UIView(frame: CGRect(x: 0, y: 0, width: 68,
                                        height: window.bounds.height))
        rail.autoresizingMask = [.flexibleHeight]
        rail.backgroundColor = .clear
        let scroll = UIScrollView(frame: rail.bounds)
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.delegate = self
        rail.addSubview(scroll)
        rail.addGestureRecognizer(UIPanGestureRecognizer(
            target: self, action: #selector(stagePanned(_:))))
        // v81: long-press rail blank = fullscreen; tap blank
        // returns to split (Zoe chose rail blank, no conflict
        // with swipe-up close).
        let longPress = UILongPressGestureRecognizer(
            target: self, action: #selector(railLongPressed(_:)))
        longPress.minimumPressDuration = 0.5
        rail.addGestureRecognizer(longPress)
        window.addSubview(rail)
        window.bringSubviewToFront(rail)
        rail.alpha = 0
        rail.transform = CGAffineTransform(translationX: -24, y: 0)
        UIView.animate(withDuration: 0.34, delay: 0,
                       usingSpringWithDamping: 0.86,
                       initialSpringVelocity: 0.4,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            rail.alpha = 1
            rail.transform = .identity
        }
        self.rail = rail
        self.railScroll = scroll
    }

    @objc private func railLongPressed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, isActive, let window = keyWindow() else { return }
        let point = gesture.location(in: window)
        // Only blank rail area, not on a thumbnail.
        for thumb in thumbs {
            if thumb.container.convert(thumb.container.bounds, to: window).contains(point) {
                return
            }
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        exit(restore: true, forceFullscreen: true)
    }

    private func rebuildThumbnails() {
        guard let scroll = railScroll, let window = keyWindow() else { return }
        for thumb in thumbs { thumb.container.removeFromSuperview() }
        thumbs = []
        let ordered = orderedApps(currentUUID: selectedUUID)
            .filter { $0.appUUID != selectedUUID }
        let aspect = window.bounds.width / max(1, window.bounds.height)
        let thumbWidth: CGFloat = 48
        let thumbHeight = thumbWidth / aspect
        var y = window.safeAreaInsets.top + 54
        for app in ordered {
            let container = UIView(frame: CGRect(
                x: 8, y: y, width: thumbWidth, height: thumbHeight + 22))
            let image = UIImageView(frame: CGRect(
                x: 0, y: 0, width: thumbWidth, height: thumbHeight))
            image.contentMode = .scaleAspectFit
            image.backgroundColor = UIColor(white: 0.08, alpha: 1)
            image.layer.cornerRadius = 16
            image.layer.masksToBounds = true
            image.layer.borderWidth = 0.5
            image.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
            // v46: native-style tilted rail thumbnails (Zoe trial).
            var tilt = CATransform3DIdentity
            tilt.m34 = -1.0 / 220.0
            image.layer.transform = CATransform3DRotate(tilt, 0.5, 0, 1, 0)
            container.addSubview(image)

            let icon = UIImageView(frame: CGRect(
                x: 4, y: thumbHeight - 26, width: 22, height: 22))
            icon.contentMode = .scaleAspectFit
            icon.layer.cornerRadius = 5
            icon.layer.masksToBounds = true
            icon.image = loadIcon(for: app)
            container.addSubview(icon)

            let name = UILabel(frame: CGRect(
                x: -6, y: thumbHeight + 3, width: thumbWidth + 12, height: 16))
            name.text = app.appName
            name.textColor = .white
            name.font = .systemFont(ofSize: 11, weight: .medium)
            name.textAlignment = .center
            name.lineBreakMode = .byTruncatingTail
            name.layer.shadowColor = UIColor.black.cgColor
            name.layer.shadowOpacity = 0.6
            name.layer.shadowRadius = 3
            name.layer.shadowOffset = .zero
            container.addSubview(name)

            let close = UIButton(type: .system)
            close.frame = CGRect(x: thumbWidth - 13, y: -7, width: 26, height: 26)
            close.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
            close.tintColor = UIColor.white.withAlphaComponent(0.85)
            close.backgroundColor = UIColor.black.withAlphaComponent(0.35)
            close.layer.cornerRadius = 13
            close.accessibilityLabel = app.appUUID
            close.addTarget(self, action: #selector(closeTapped(_:)),
                            for: .touchUpInside)
            container.addSubview(close)

            let tap = UITapGestureRecognizer(
                target: self, action: #selector(thumbnailTapped(_:)))
            container.addGestureRecognizer(tap)
            container.isUserInteractionEnabled = true
            scroll.addSubview(container)
            thumbs.append((app, container, image))
            y += thumbHeight + 22 + 22
        }
        scroll.contentSize = CGSize(
            width: 68, height: max(window.bounds.height, y + 32))
        reloadThumbnails()
    }

    @objc private func thumbnailTapped(_ gesture: UITapGestureRecognizer) {
        guard isActive, let container = gesture.view,
              let thumb = thumbs.first(where: { $0.container === container }),
              let window = keyWindow() else { return }
        // v38: rapid taps overlapped ghost animations and flashed
        // a big window (Zoe) — one swap per 0.35 s, kill old ghost.
        guard Date().timeIntervalSince(lastSwapAt) > 0.12 else { return }
        lastSwapAt = Date()
        window.viewWithTag(9871)?.removeFromSuperview()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // v37 swap continuity (Zoe: switching felt unnatural):
        // the tapped thumbnail visually expands into the centre
        // while the live window fades in underneath it.
        // v52: no ghost — it jittered against the live window (Zoe).
        // Current centre goes back to the rail; the tapped app
        // becomes the live centre window.
        if let currentUUID = selectedUUID,
           let current = MultitaskDockManager.shared.apps
               .first(where: { $0.appUUID == currentUUID }),
           let vc = decoratedVC(for: current) {
            if let f = current.view?.frame { savedFrames[currentUUID] = f }
            vc.clearStageState()
            stageMinimized.insert(currentUUID)
            current.view?.isHidden = true
            vc.minimizeWindow()
        }
        bringToCentre(thumb.app, in: window)
        rebuildThumbnails()
        requestFreshSnapshots()
    }

    @objc private func closeTapped(_ button: UIButton) {
        guard let uuid = button.accessibilityLabel,
              let app = MultitaskDockManager.shared.apps
                  .first(where: { $0.appUUID == uuid }) else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        stageMinimized.remove(uuid)
        app.view?.isHidden = true
        MultitaskDockManager.shared.closeWindow(app: app)
        savedFrames.removeValue(forKey: uuid)
        deleteSnapshot(for: uuid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.isActive else { return }
            // Rail empty: only the centre window is left, so stage
            // has nothing to switch between — leave it and restore
            // the centre window instead of stranding it (Zoe, v34).
            let others = MultitaskDockManager.shared.apps
                .filter { $0.appUUID != self.selectedUUID }
            if others.isEmpty {
                self.exit(restore: true)
            } else {
                self.rebuildThumbnails()
            }
        }
    }

    // MARK: - Snapshots (shared cache with the card switcher)

    private func loadIcon(for app: DockAppModel) -> UIImage? {
        if let appInfo = app.appInfo {
            return appInfo.iconIsDarkIcon(false)
        }
        return AppInfoProvider.shared
            .findAppInfo(appName: app.appName, dataUUID: app.appUUID)?
            .iconIsDarkIcon(false)
    }

    private func snapshotURL(for uuid: String) -> URL? {
        guard let group = LCSharedUtils.appGroupPath() else { return nil }
        let safe = uuid.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safe.isEmpty else { return nil }
        return group
            .appendingPathComponent("LiveContainer", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("SwitcherSnapshots", isDirectory: true)
            .appendingPathComponent("\(safe).jpg")
    }

    private func reloadThumbnails() {
        guard isActive else { return }
        for thumb in thumbs {
            if let url = snapshotURL(for: thumb.app.appUUID),
               let image = UIImage(contentsOfFile: url.path) {
                thumb.image.image = image
            } else if thumb.image.image == nil {
                thumb.image.image = loadIcon(for: thumb.app)
                thumb.image.contentMode = .center
            }
        }
    }

    private func deleteSnapshot(for uuid: String) {
        if let url = snapshotURL(for: uuid) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func requestFreshSnapshots() {
        requestGeneration += 1
        let generation = requestGeneration
        if let url = snapshotURL(for: "x") {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
        }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.snapshotRequestNotification as CFString),
            nil, nil, true)
        for delay in [0.18, 0.45, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.requestGeneration == generation,
                      self.isActive else { return }
                self.reloadThumbnails()
            }
        }
    }
}
