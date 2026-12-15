//
//  MultitaskDockView.swift
//  LiveContainer
//
//  Created by boa-z on 2025/6/28.
//

import Foundation
import SwiftUI
import UIKit
import Combine

// MARK: - App Info Provider
class AppInfoProvider {
    
    static let shared = AppInfoProvider()
    
    private var infoCacheByUUID = [String: LCAppInfo]()
    private var infoCacheByName = [String: LCAppInfo]()
    private let cacheQueue = DispatchQueue(label: "com.livecontainer.appinfoprovider.cachequeue", attributes: .concurrent)
    
    private init() {}
    
    public func findAppInfo(appName: String, dataUUID: String) -> LCAppInfo? {
        if let appInfo = findAppInfoFromSharedModel(appName: appName, dataUUID: dataUUID) {
            return appInfo
        }
        if let appInfo = findAppInfo(byUUID: dataUUID) {
            return appInfo
        }
        return findAppInfo(byName: appName)
    }
    
    public func findAppInfo(byUUID dataUUID: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByUUID[dataUUID] }) {
            return cachedInfo
        }
        
        guard let appGroupPath = LCSharedUtils.appGroupPath()?.path else { return nil }
        
        let searchPaths = [
            "\(appGroupPath)/LiveContainer/Data/Application/\(dataUUID)/LCAppInfo.plist",
            "\(appGroupPath)/Containers/\(dataUUID)/LCAppInfo.plist",
            "\(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? "")/Data/Application/\(dataUUID)/LCAppInfo.plist"
        ]
        
        for path in searchPaths {
            if FileManager.default.fileExists(atPath: path),
               let appInfoDict = NSDictionary(contentsOfFile: path),
               let bundlePath = appInfoDict["bundlePath"] as? String,
               let appInfo = LCAppInfo(bundlePath: bundlePath) {
                
                cacheQueue.async(flags: .barrier) { self.infoCacheByUUID[dataUUID] = appInfo }
                return appInfo
            }
        }
        return nil
    }

    public func findAppInfo(byName appName: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByName[appName] }) {
            return cachedInfo
        }

        var searchPaths: [String] = []
        if let appGroupPath = LCSharedUtils.appGroupPath()?.path {
            searchPaths.append("\(appGroupPath)/LiveContainer/Applications")
        }
        if let docPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path {
            searchPaths.append("\(docPath)/Applications")
        }

        for appsPath in searchPaths {
            guard let appDirs = try? FileManager.default.contentsOfDirectory(atPath: appsPath) else { continue }
            
            for appDir in appDirs where appDir.hasSuffix(".app") {
                if let appInfo = LCAppInfo(bundlePath: "\(appsPath)/\(appDir)"), appInfo.displayName() == appName {
                    cacheQueue.async(flags: .barrier) { self.infoCacheByName[appName] = appInfo }
                    return appInfo
                }
            }
        }
        return nil
    }

    private func findAppInfoFromSharedModel(appName: String, dataUUID: String) -> LCAppInfo? {
        let allApps = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
        
        for appModel in allApps {
            if appModel.appInfo.containers.contains(where: { $0.folderName == dataUUID }) {
                return appModel.appInfo
            }
        }
        
        for appModel in allApps {
            if appModel.appInfo.displayName() == appName {
                return appModel.appInfo
            }
        }
        return nil
    }
    
    public func clearCache() {
        cacheQueue.async(flags: .barrier) {
            self.infoCacheByUUID.removeAll()
            self.infoCacheByName.removeAll()
        }
    }
}

// MARK: - App Model for Dock
@objc class DockAppModel: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    @objc let appName: String
    @objc let appUUID: String
    let appInfo: LCAppInfo?
    /// The window's view. `var`, not `let` (v14, D): a window can be
    /// re-registered — e.g. the native-window path in LCUtils
    /// registers the app with view=nil before the window exists, and
    /// a re-created window brings a new view object. When the same
    /// UUID is registered again with a real view, the model adopts
    /// it (see addRunningAppWithInfo); otherwise currentWindowUUID /
    /// minimize / bring-to-front keep matching a stale or nil view
    /// and silently do nothing — the v13 log symptom.
    var view: UIView?
    
    @objc init(appName: String, appUUID: String, appInfo: LCAppInfo? = nil, view: UIView?) {
        self.appName = appName
        self.appUUID = appUUID
        self.appInfo = appInfo
        self.view = view
        super.init()
    }
}

// MARK: - MultitaskDockView Manager
@available(iOS 16.0, *)
@objc public class MultitaskDockManager: NSObject, ObservableObject {
    @objc public static let shared = MultitaskDockManager()
    
    @Published var apps: [DockAppModel] = []
    @Published var isVisible: Bool = false {
        didSet { syncTaskbarOutToAppGroup() }
    }
    // v16: the Dock rests COLLAPSED (a narrow strip at the edge),
    // so a maximised window opens as screen fullscreen (no title
    // bar) by default. The right-edge gesture expands it.
    @Published @objc var isCollapsed: Bool = true {
        didSet { syncTaskbarOutToAppGroup() }
    }
    @Published var isDockHidden: Bool = false {
        didSet { syncTaskbarOutToAppGroup() }
    }
    @Published var settingsChanged: Bool = false

    /// v19: mirror isTaskbarOut into the App Group
    /// (LCDockIsTaskbarOut) so the guest-process funnel can tell
    /// whether the Dock is actually expanded before posting a
    /// dismiss notification. Written whenever any of the three
    /// inputs changes (didSet above); the initial value is false
    /// (isVisible starts false) and the App Group key is absent
    /// until the first write, which the guest also reads as false.
    /// Deliberately NOT a backup key: runtime state, not a user
    /// setting.
    private func syncTaskbarOutToAppGroup() {
        LCUtils.appGroupUserDefault.set(isTaskbarOut, forKey: "LCDockIsTaskbarOut")
    }

    // MARK: - Hide Dock setting (LCHideDock)
    /// The 隐藏快捷栏 setting (App Group suite, default OFF like the
    /// settings page). When ON the dock starts slid to the side and is
    /// re-hidden whenever the setting itself changes. v18: the
    /// setting is AUTHORITATIVE — while it is ON, an edge swipe
    /// must NOT bring the Dock back (showDockFromHidden refuses,
    /// and the gesture manager does not even try). The user turns
    /// the switch OFF to get the Dock back.
    private var hideDockSetting: Bool {
        let defaults = LCUtils.appGroupUserDefault
        return defaults.object(forKey: "LCHideDock") == nil
            ? false : defaults.bool(forKey: "LCHideDock")
    }

    /// v18: read-only view of hideDockSetting for the gesture
    /// manager — it checks this before toggling the Dock, so a
    /// swipe while the switch is ON plays no haptic and logs
    /// "hidden-by-switch" instead of expanding.
    @objc public var isDockHiddenBySetting: Bool { hideDockSetting }

    /// Last LCHideDock value this manager applied. Only a real change
    /// of the setting re-applies it, so a dock the user swiped back
    /// in is not re-hidden by unrelated settings changes.
    private var lastAppliedHideDock: Bool?

    /// v16: which edge the Dock lives on, from the mirror switch
    /// (UserDefaults.standard, default ON = left-handed = right
    /// edge). The ORIGINAL Dock had no handedness at all — its side
    /// was whatever the user had dragged it to — so the left-handed
    /// effective-page logic is implemented symmetrically: the side
    /// follows this switch live, and flipping it re-layouts the
    /// Dock immediately (standardDefaultsDidChange). Read live on
    /// every use, never cached, so a flip takes effect without a
    /// relaunch.
    var dockOnRightSide: Bool {
        UserDefaults.standard.object(forKey: "LCEdgeSwipeLeftHanded") == nil
            ? true : UserDefaults.standard.bool(forKey: "LCEdgeSwipeLeftHanded")
    }

    /// Last LCEdgeSwipeLeftHanded value this manager applied, so a
    /// mirror flip (and only a flip) re-layouts the Dock and re-arms
    /// its edge recognizer on the new side.
    private var lastAppliedLeftHanded: Bool?

    /// v16: the 任务栏宽度 setting (App Group suite, default 80 pt).
    /// It governs the Dock's width when EXPANDED; the collapsed
    /// strip keeps the 快捷栏宽度 (LCDockWidth / originalDockWidth).
    private var taskbarWidthSetting: CGFloat {
        let stored = LCUtils.appGroupUserDefault.double(forKey: "LCTaskbarWidth")
        return stored > 0 ? CGFloat(stored) : 64
    }

    /// v13 smoothness: last isCollapsed / dockWidth values seen by
    /// userDefaultsDidChange. Together with lastAppliedHideDock they
    /// are the only three Dock-relevant values — userDefaultsDidChange
    /// returns early unless one of them really changed, so unrelated
    /// App Group writes (launch keys, minimize timestamps, backup
    /// restores) no longer re-render the Dock.
    private var lastAppliedCollapsed: Bool?
    private var lastAppliedDockWidth: CGFloat?

    @objc public var windowHostingView = VirtualWindowsHostView()
    internal var hostingController: UIHostingController<AnyView>?

    public struct Constants {
        // MARK: - Layout & Sizing
        static let defaultDockWidth: CGFloat = 20.0
        static let minAdaptiveDockWidth: CGFloat = 50.0
        static let minAdaptiveIconSize: CGFloat = 10.0
        static let maxIconSize: CGFloat = 100.0
        static let minCollapsedHeight: CGFloat = 60.0
        static let minCollapsedButtonSize: CGFloat = 44.0
        static let maxCollapsedButtonSize: CGFloat = 80.0
        static let initialDockShowHeight: CGFloat = 120.0

        // MARK: - Margins & Padding
        static let adaptiveWidthVerticalMargin: CGFloat = 20.0
        static let dockVerticalMargin: CGFloat = 30.0
        /// Gap in points between the screen midline and the top of
        /// the expanded Dock (v23: the Dock's top is pinned just
        /// below the midline, not at the old bottom-anchored
        /// position).
        static let dockTopGapBelowMidline: CGFloat = 10.0
        static let dockContentSpacing: CGFloat = 8.0
        static let dockVerticalPadding: CGFloat = 30.0
        // Extra padding is derived from dockVerticalPadding to match the SwiftUI layout exactly
        
        // MARK: - Ratios & Factors
        static let iconToWidthRatio: CGFloat = 0.75
        static let collapsedButtonToWidthRatio: CGFloat = 0.7
        static let maxHeightRatioOfAvailableArea: CGFloat = 0.85
        
        // MARK: - Animation & Interaction
        static var hideGestureThreshold: CGFloat {
            get {
                let ans = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
                if ans != 0 {
                    return ans / 5
                } else {
                    return 16
                }
            }
        }
        // v18: the original Dock's edge-swipe decision (a swipe on
        // the Dock edge fires once its horizontal travel passes
        // 30 pt — no velocity, no sensitivity; v23: lower half
        // only, start below the screen midline)
        // now lives in LCEdgeGestureManager.dockToggleDistance:
        // the Dock's own edge recognizer is gone, the UIPan drives
        // the Dock directly.
        static let standardAnimationDuration: TimeInterval = 0.3
        static let longAnimationDuration: TimeInterval = 0.4
        static let shortAnimationDuration1: TimeInterval = 0.15
        static let shortAnimationDuration2: TimeInterval = 0.1
        
        static let standardSpringDamping: CGFloat = 0.8
        static let showHideSpringDamping: CGFloat = 0.7
        static let standardSpringVelocity: CGFloat = 0.3
        static let showHideSpringVelocity: CGFloat = 0.5
        
        static let initialScale: CGFloat = 0.8
        static let bringToFrontScale: CGFloat = 1.02
    }
    
    // Original dock width from user settings (without auto-adjustment)
    private var originalDockWidth: CGFloat {
        let storedValue = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
        return storedValue > 0 ? CGFloat(storedValue) : Constants.defaultDockWidth
    }
    
    // Calculate adaptive dock width (auto-adjust when exceeding safe area)
    public var dockWidth: CGFloat {
        guard !apps.isEmpty else { return originalDockWidth }
        
        let totalVerticalMargin = Constants.adaptiveWidthVerticalMargin * 2
        let availableHeight = self.safeAreaHeight - totalVerticalMargin
        
        let maxSafeHeight = availableHeight * Constants.maxHeightRatioOfAvailableArea
        
        // v16: expanded Dock uses the 任务栏宽度 (LCTaskbarWidth,
        // default 80); the collapsed strip keeps the 快捷栏宽度
        // (LCDockWidth / originalDockWidth). v23: the adaptive
        // shrink below applies only while collapsed — while
        // expanded the icon list scrolls instead (item 7).
        let userWidth = isCollapsed ? originalDockWidth : taskbarWidthSetting
        let iconSize = calculateIconSize(for: userWidth)
        let requiredHeight = expandedDockHeight(for: userWidth, iconSize: iconSize)
        
        // v23: the adaptive shrink below applies ONLY while
        // collapsed (its frame renders nothing, so the shrink is
        // invisible there anyway). While expanded the icon list
        // scrolls (item 7) instead of shrinking — the icons keep
        // their normal size and overflow is scrolled through.
        if isCollapsed, requiredHeight > maxSafeHeight && !apps.isEmpty {
            let buttonSize = calculateButtonSize(for: userWidth)
            let baseHeight = expandedDockBaseHeight(for: userWidth, buttonSize: buttonSize)
            let availableForIcons = maxSafeHeight - baseHeight
            let maxAllowedIconSize = availableForIcons / CGFloat(apps.count)
            
            let targetIconSize = max(Constants.minAdaptiveIconSize, maxAllowedIconSize)
            
            let targetWidth = targetIconSize / Constants.iconToWidthRatio
            
            return max(Constants.minAdaptiveDockWidth, targetWidth)
        }
        
        return userWidth
    }
    
    // Calculate icon size based on dock width
    private func calculateIconSize(for width: CGFloat) -> CGFloat {
        let iconSize = width * Constants.iconToWidthRatio
        return max(Constants.minAdaptiveIconSize, min(Constants.maxIconSize, iconSize))
    }

    private func calculateButtonSize(for width: CGFloat) -> CGFloat {
        let targetSize = width * Constants.collapsedButtonToWidthRatio
        return max(Constants.minCollapsedButtonSize, min(Constants.maxCollapsedButtonSize, targetSize))
    }

    private func expandedDockBaseHeight(for width: CGFloat, buttonSize: CGFloat) -> CGFloat {
        // v16: base = padding + Collapse button + MinimizeAll button
        // + Close All pill (~30 pt). Rows are Collapse, MinimizeAll,
        // the icons, Close All — gaps between rows = apps.count + 2.
        let spacingCount = max(self.apps.count + 2, 0)
        let totalSpacingHeight = CGFloat(spacingCount) * Constants.dockContentSpacing
        return Constants.dockVerticalPadding + buttonSize * 2 + 30 + totalSpacingHeight
    }

    private func expandedDockHeight(for width: CGFloat, iconSize: CGFloat) -> CGFloat {
        let buttonSize = calculateButtonSize(for: width)
        let baseHeight = expandedDockBaseHeight(for: width, buttonSize: buttonSize)
        let iconHeight = CGFloat(self.apps.count) * iconSize
        return baseHeight + iconHeight
    }

    private func collapsedDockHeight(for width: CGFloat) -> CGFloat {
        let buttonSize = calculateButtonSize(for: width)
        return Constants.dockVerticalPadding + buttonSize
    }
    

    // Calculate adaptive icon size
    public var adaptiveIconSize: CGFloat {
        return calculateIconSize(for: dockWidth)
    }

    public var keyWindow: UIWindow? {
        (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.windows.first
    }

    public var safeAreaInsets: UIEdgeInsets {
        if #available(iOS 11.0, *) {
            return keyWindow?.safeAreaInsets ?? .zero
        }
        return .zero
    }

    private var safeAreaHeight: CGFloat {
        keyWindow!.bounds.height - safeAreaInsets.top - safeAreaInsets.bottom
    }
    
    override init() {
        super.init()
        keyWindow!.rootViewController!.view.subviews.first!.addSubview(self.windowHostingView)
        // Central edge-gesture manager (switch app / panels): same timing
        // as the Dock itself, so its recognizer is on the key window from
        // the moment multitasking exists.
        LCEdgeGestureManager.shared.installIfNeeded()
        setupDockView()
        // 隐藏快捷栏: remember the setting's current value so
        // userDefaultsDidChange only reacts to a real change of it.
        lastAppliedHideDock = hideDockSetting
        // v16: remember the mirror switch the same way, so a flip
        // (and only a flip) re-layouts the Dock on the new side.
        lastAppliedLeftHanded = dockOnRightSide
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: LCUtils.appGroupUserDefault
        )
        // v16: the mirror switch (LCEdgeSwipeLeftHanded) lives in
        // UserDefaults.standard, NOT the App Group suite — the
        // App Group observer above never sees it flip. This
        // observer watches the standard suite instead.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(standardDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
        // Minimise auto-close: once a minute, close windows that
        // have been left minimised longer than the chosen time
        // (Picture-in-Picture windows and keep-alive apps are
        // exempt). The timer is retained by the run loop; the
        // manager is a singleton that lives for the app's lifetime.
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.closeExpiredMinimizedWindows()
        }
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    @objc private func deviceOrientationDidChange() {
        DispatchQueue.main.async {
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }

    @objc private func userDefaultsDidChange() {
        DispatchQueue.main.async {
            // v13 smoothness: App Group writes are frequent (5-6 keys
            // per guest-app launch, 2 per minimize/restore), and every
            // one used to toggle settingsChanged + recompute the Dock
            // frame — the Dock visibly re-animated 5-6 times per
            // launch. Only a real change of a Dock-relevant value
            // continues; unrelated writes return here.
            let hideDock = self.hideDockSetting
            let collapsed = self.isCollapsed
            let width = self.dockWidth
            guard hideDock != self.lastAppliedHideDock
                || collapsed != self.lastAppliedCollapsed
                || width != self.lastAppliedDockWidth else { return }
            self.lastAppliedCollapsed = collapsed
            self.lastAppliedDockWidth = width
            self.settingsChanged.toggle()
            // 隐藏快捷栏: only a real change of the LCHideDock value
            // re-applies it, so a dock the user swiped back in is not
            // re-hidden by unrelated settings changes.
            if self.lastAppliedHideDock != hideDock {
                self.lastAppliedHideDock = hideDock
                self.isDockHidden = hideDock
                // v18: turning the switch OFF returns the Dock to
                // its collapsed resting state (invisible, edge swipe
                // pops it out) — NOT to whatever state it had when
                // the switch was turned ON. Without this, a Dock
                // that was expanded when the switch went ON stays
                // expanded (and visible) when the switch goes OFF,
                // so the switch feels like it did nothing.
                if !hideDock {
                    self.isCollapsed = true
                }
                // The title bar follows the Dock: a hidden Dock means
                // maximised windows go screen fullscreen (no title
                // bar), a shown Dock means window fullscreen.
                self.refreshWindowTitleBars()
            }
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }

    /// v16: the mirror switch (LCEdgeSwipeLeftHanded) flipped.
    /// The Dock's side follows a mirror flip immediately — no
    /// relaunch: the Dock re-layouts to that edge. (v18: the
    /// master 内置手势 switch no longer appears here — the Dock
    /// has no edge recognizer of its own any more; the UIPan
    /// that drives it is installed/uninstalled by
    /// LCEdgeGestureManager.installIfNeeded.) Only a real change
    /// of the mirror value continues; every other
    /// standard-defaults write returns here.
    @objc private func standardDefaultsDidChange() {
        DispatchQueue.main.async {
            let onRight = self.dockOnRightSide
            guard onRight != self.lastAppliedLeftHanded else { return }
            self.lastAppliedLeftHanded = onRight
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    private func setupDockView() {
        DispatchQueue.main.async {
            let dockView = AnyView(MultitaskDockSwiftView()
                .environmentObject(self))
            
            self.hostingController = UIHostingController(rootView: dockView)
            self.hostingController?.view.autoresizingMask = [.flexibleTopMargin, .flexibleLeftMargin, .flexibleRightMargin, .flexibleBottomMargin]
            self.hostingController?.view.backgroundColor = .clear
        }
    }

    private func updateDockFrame(animated: Bool = true) {
        guard let hostingController = hostingController else { return }

        let screenBounds = keyWindow!.bounds
        let currentDockWidth = self.dockWidth
        
        let dockHeight = calculateTargetDockHeight(forWidth: currentDockWidth)

        let currentFrame = hostingController.view.frame
        // v16: the side is NOT the dragged frame any more — the Dock
        // is fixed to the edge the mirror switch picks (left-handed
        // = right edge). The frame's old midX is ignored.
        let isOnRightSide = dockOnRightSide
        let targetX = calculateTargetX(isDockHidden: self.isDockHidden, 
                                    isOnRightSide: isOnRightSide, 
                                    dockWidth: currentDockWidth, 
                                    screenWidth: screenBounds.width)

        let targetY = calculateTargetY(for: currentFrame, 
                                    dockHeight: dockHeight, 
                                    screenHeight: screenBounds.height)
        
        let newFrame = CGRect(x: targetX, y: targetY, width: currentDockWidth, height: dockHeight)
        
        applyNewFrame(newFrame, for: hostingController, animated: animated)
        // Always-on-top (v16): every re-layout re-asserts the Dock
        // above any guest window that may have been brought forward
        // since the last layout.
        bringDockToFront()
    }

    // MARK: - Frame Calculation Helpers

    /// v23: the expanded Dock's top is pinned just below the screen
    /// midline and its bottom may reach the safe-area bottom, so the
    /// tallest the Dock frame can ever be is this pinned span. On
    /// iPhone 14 Pro (852 pt tall, safe-area bottom 818) that is
    /// 818 − 436 = 382 pt — shorter than the old 85%-of-safe-area
    /// cap (611 pt), which no longer binds.
    private var expandedDockMaxHeight: CGFloat {
        let screenHeight = keyWindow!.bounds.height
        let pinnedTop = screenHeight * 0.5 + Constants.dockTopGapBelowMidline
        let safeBottom = screenHeight - safeAreaInsets.bottom
        return max(0, safeBottom - pinnedTop)
    }

    private func calculateTargetDockHeight(forWidth width: CGFloat) -> CGFloat {
        if isCollapsed {
            let collapsedHeight = collapsedDockHeight(for: width)
            return max(Constants.minCollapsedHeight, collapsedHeight)
        } else {
            let currentIconSize = calculateIconSize(for: width)
            let requiredHeight = expandedDockHeight(for: width, iconSize: currentIconSize)
            // v23: with the top pinned below the midline and the
            // icon list scrolling (item 7), the frame never grows
            // past the pinned span — the ScrollView absorbs the
            // overflow instead of the icons shrinking.
            return min(requiredHeight, expandedDockMaxHeight)
        }
    }

    func calculateTargetX(isDockHidden: Bool, isOnRightSide: Bool, dockWidth: CGFloat, screenWidth: CGFloat) -> CGFloat {

        let safeInsets = self.safeAreaInsets
        var ans : CGFloat
        if isOnRightSide {
            ans = screenWidth - dockWidth
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == UIInterfaceOrientation.landscapeLeft {
                ans -= safeInsets.right
            }
            
            if isDockHidden {
                // v12: hide means FULLY off-screen (the whole dock
                // width), not a 50-60 pt peek. The old dockHiddenOffset
                // (LCDockWidth*2/3, or 50) left a 30-40 pt strip
                // visible, so the 隐藏快捷栏 switch looked fake.
                // v18: the Dock comes back from here ONLY by turning
                // the 隐藏快捷栏 switch OFF (userDefaultsDidChange)
                // — an edge swipe must NOT recall it while the
                // switch is ON (showDockFromHidden refuses).
                ans += dockWidth
            }
        } else {
            ans = 0
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == UIInterfaceOrientation.landscapeRight {
                ans += safeInsets.left
            }
            if isDockHidden {
                // v12: fully off-screen (see the right-side branch).
                ans -= dockWidth
            }
        }
        
        return ans;

    }

    private func calculateTargetY(for currentFrame: CGRect, dockHeight: CGFloat, screenHeight: CGFloat) -> CGFloat {
        // v23: the expanded Dock's top is pinned just below the
        // screen midline (midline + a small gap), so it never
        // collides with the top of the screen and stays fully
        // inside it; the horizontal position is unchanged and the
        // bottom may reach the safe-area bottom. The collapsed
        // Dock keeps the old rule (its frame renders nothing, so
        // the Y is invisible).
        if !isCollapsed {
            return screenHeight * 0.5 + Constants.dockTopGapBelowMidline
        }
        // v16: the Dock is FIXED — it no longer follows a dragged Y
        // (currentFrame is ignored). It sits in the lower half of
        // the screen, its bottom 120 pt above the screen bottom, so
        // it never collides with the home indicator or the bottom
        // Dock bar. Clamped to the safe-area top so a short screen
        // can never push it under the status bar.
        let safeAreaMinY = self.safeAreaInsets.top + Constants.dockVerticalMargin
        let targetY = screenHeight - 120 - dockHeight
        return max(safeAreaMinY, targetY)
    }

    private func applyNewFrame(_ newFrame: CGRect, for hostingController: UIHostingController<AnyView>, animated: Bool) {
        if animated {
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.standardSpringDamping,
                initialSpringVelocity: Constants.standardSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.frame = newFrame
            }
        } else {
            hostingController.view.frame = newFrame
        }
    }
    
    @objc public func addRunningApp(_ appName: String, appUUID: String, view: UIView?) {
        let appInfo = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
        addRunningAppWithInfo(appInfo, appUUID: appUUID, view: view)
    }
    
    @objc public func removeRunningApp(_ appUUID: String) {
        guard isDockEnabled() else { return }
        
        DispatchQueue.main.async {
            self.apps.removeAll { $0.appUUID == appUUID }
            
            if self.apps.isEmpty {
                self.hideDock()
            } else if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc public func showDock() {
        guard isDockEnabled() else { return }
        guard !isVisible, let hostingController = hostingController else { return }
        
        guard let keyWindow = self.keyWindow else { return }
        
        DispatchQueue.main.async {
            self.isVisible = true
            // 隐藏快捷栏 (LCHideDock): when the setting is on, the
            // dock starts slid to the side instead of fully visible.
            // It comes back ONLY by turning the switch OFF (v18:
            // an edge swipe must not recall it while the switch
            // is ON).
            self.isDockHidden = self.hideDockSetting
            self.lastAppliedHideDock = self.hideDockSetting
            
            let screenBounds = keyWindow.bounds
            let currentDockWidth = self.dockWidth
            let initialHeight = Constants.initialDockShowHeight
            
            // If not already in view hierarchy, add it
            if hostingController.view.superview == nil {
                keyWindow.addSubview(hostingController.view)
                hostingController.view.frame = CGRect(
                    x: self.dockOnRightSide ? screenBounds.width - currentDockWidth : 0,
                    y: (screenBounds.height - initialHeight) / 2,
                    width: currentDockWidth,
                    height: initialHeight
                )
            }
            
            self.updateDockFrame(animated: false)
            
            hostingController.view.alpha = 0
            let initialScale = Constants.initialScale
            hostingController.view.transform = CGAffineTransform(scaleX: initialScale, y: initialScale)
            
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 1
                hostingController.view.transform = .identity
            }
        }
    }
    
    @objc public func hideDock() {
        guard isVisible, let hostingController = hostingController else { return }
        
        DispatchQueue.main.async {
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 0
                let finalScale = Constants.initialScale
                hostingController.view.transform = CGAffineTransform(scaleX: finalScale, y: finalScale)
                // Move off-screen to hide, but keep in view hierarchy
                let screenBounds = self.keyWindow!.bounds
                let currentDockWidth = self.dockWidth
                let targetX = self.calculateTargetX(isDockHidden: true, isOnRightSide: self.dockOnRightSide, dockWidth: currentDockWidth, screenWidth: screenBounds.width)
                let targetY = hostingController.view.frame.origin.y // Keep current Y
                hostingController.view.frame.origin = CGPoint(x: targetX, y: targetY)
            } completion: { _ in
                self.isVisible = false
                hostingController.view.transform = .identity
            }
        }
    }

    @objc public func animateFrame(to finalFrame: CGRect) {
        guard let hostingController = self.hostingController else { return }
        
        UIView.animate(
            withDuration: Constants.standardAnimationDuration,
            delay: 0,
            usingSpringWithDamping: Constants.standardSpringDamping,
            initialSpringVelocity: Constants.standardSpringVelocity,
            options: .curveEaseOut
        ) {
            hostingController.view.frame = finalFrame
        }
    }

    // Find and bring corresponding multitask view to front
    /// v26: windowHostingView is attached once in init() to the app-list
    /// SwiftUI view (keyWindow.rootViewController.view.subviews.first).
    /// Navigating to Settings replaces that SwiftUI view, which removes
    /// windowHostingView — and every guest window inside it — from the
    /// hierarchy. Coming back rebuilds the list but never re-attaches it,
    /// so guest windows become orphaned: bring-to-front finds the stored
    /// view but bringSubviewToFront is a no-op on a view with no
    /// superview, and the app's window never appears (until a restart).
    /// Re-attach windowHostingView whenever a window is shown or added.
    private func ensureWindowHostingViewAttached() {
        guard windowHostingView.window == nil else { return }
        guard let keyWindow = keyWindow,
              let firstSubview = keyWindow.rootViewController?.view.subviews.first else { return }
        firstSubview.addSubview(windowHostingView)
    }

    func bringMultitaskViewToFront(uuid: String, from center: CGPoint? = nil) -> Bool {
        // v26: re-attach the virtual-window host if Settings navigation orphaned it.
        ensureWindowHostingViewAttached()
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            return false
        }

        for window in windowScene.windows {
            if let targetView = findMultitaskView(in: window, withUUID: uuid) {
                passURLSchemeToView(targetView)
                animateViewAppearance(targetView, from: center, in: window)
                return true
            }
        }
        
        return false
    }

    private func passURLSchemeToView(_ view: UIView) {
        if let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
            UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
            if let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController {
                decoratedVC.appSceneVC.openURLScheme(launchUrl)
            }
        }
    }

    private func animateViewAppearance(_ view: UIView, from center: CGPoint?, in window: UIWindow) {
        let isHidden = view.isHidden || view.alpha < 0.1
        let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController
        let isMaximized = decoratedVC?.isMaximized ?? false
        
        // when a fullscreen multitask app is brought to front, optionally hide other windows
        if UserDefaults.lcShared().bool(forKey: "LCMaxOneAppOnStage") && isMaximized {
            MultitaskDockManager.shared.minimizeAllWindows(except: decoratedVC)
        }
        
        if isHidden {
            // This window was minimised and is being brought back, so
            // it is no longer minimised: clear it from the list the
            // keep-alive module checks for power saving.
            if let bundleId = decoratedVC?.appSceneVC.bundleId {
                // A minimised window left alone longer than the
                // auto-close time is closed instead of restored.
                if shouldAutoCloseMinimizedWindow(bundleId: bundleId) {
                    decoratedVC?.closeWindow()
                    return
                }
                var minimised = UserDefaults.lcShared().array(forKey: "LCMinimizedAppBundlePaths") as? [String] ?? []
                minimised.removeAll { $0 == bundleId }
                UserDefaults.lcShared().set(minimised, forKey: "LCMinimizedAppBundlePaths")
                var minimisedAt = UserDefaults.lcShared().dictionary(forKey: "LCMinimizedAtTimestamps") ?? [:]
                minimisedAt.removeValue(forKey: bundleId)
                UserDefaults.lcShared().set(minimisedAt, forKey: "LCMinimizedAtTimestamps")
            }
            view.layer.removeAllAnimations()
            view.isHidden = true
            view.transform = .identity
            let origFrame = view.frame
            let pipManager = PiPManager.shared!
            if let decoratedVC = view._viewDelegate(), pipManager.isPiP(withDecoratedVC: decoratedVC) {
                pipManager.stopPiP()
            } else {
                view.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
                view.isHidden = false
                let smaller = min(view.frame.size.width, view.frame.size.height)
                view.frame.size = CGSize(width: smaller, height: smaller)
                if let center { view.center = center }
            }
            
            self.bringViewToFront(view, in: window)
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: 1.0,
                initialSpringVelocity: 0,
                options: .curveEaseInOut,
                animations: {
                    view.alpha = 1.0
                    view.transform = .identity
                    view.frame = origFrame
                }
            )
        } else {
            bringViewToFront(view, in: window)
            
            UIView.animate(withDuration: Constants.shortAnimationDuration1, animations: {
                let scale = Constants.bringToFrontScale
                view.transform = CGAffineTransform(scaleX: scale, y: scale)
            }) { _ in
                UIView.animate(withDuration: Constants.shortAnimationDuration2) {
                    view.transform = .identity
                }
            }
        }
    }

    private func bringViewToFront(_ view: UIView, in window: UIWindow) {
        if let superview = view.superview {
            superview.bringSubviewToFront(view)
        }
        if let windowSuperview = window.superview {
            windowSuperview.bringSubviewToFront(window)
        }
        // v16 always-on-top: a window coming forward must not
        // cover the Dock — re-assert the Dock above it.
        bringDockToFront()
    }
    
    // Recursively find multitask view
    private func findMultitaskView(in view: UIView, withUUID uuid: String) -> UIView? {
        apps.first { $0.appUUID == uuid }?.view
    }
    
    // Get view's dataUUID property through reflection
    private func getDataUUID(from view: UIView) -> String? {
        let mirror = Mirror(reflecting: view)
        
        if let child = (mirror.children.first { $0.label == "dataUUID" })?.value as? String {
            return child
        }
        
        if view.responds(to: NSSelectorFromString("dataUUID")) {
            return view.value(forKey: "dataUUID") as? String
        }
        
        return nil
    }
    
    @objc public func addRunningAppWithInfo(_ appInfo: LCAppInfo?, appUUID: String, view: UIView?) {
        guard isDockEnabled() else { return }

        // v14 (D): the whole dedup runs on the main queue, so a
        // re-registration can never slip past the contains-check and
        // append a duplicate. When the UUID is already registered,
        // adopt the new view when it is a real one: the native-window
        // path (LCUtils) registers view=nil before the window exists,
        // and a re-created window brings a new view object. Dropping
        // the re-registration (the old behaviour) left the model
        // pointing at a stale or nil view, which made
        // currentWindowUUID() return nil and minimize / bring-to-front
        // silently do nothing. A nil re-registration never overwrites
        // a real view.
        DispatchQueue.main.async {
            // v26: a fresh launch after Settings navigation also needs the
            // virtual-window host re-attached, or the new window's view
            // lands inside the orphaned windowHostingView and stays invisible.
            self.ensureWindowHostingViewAttached()
            if let existing = self.apps.first(where: { $0.appUUID == appUUID }) {
                if let view = view, existing.view !== view {
                    existing.view = view
                }
                return
            }

            let appName = appInfo?.displayName() ?? "Unknown App"
            let appModel = DockAppModel(appName: appName, appUUID: appUUID, appInfo: appInfo, view: view)

            self.apps.append(appModel)

            // v83 placement (Zoe): one half occupied -> fill
            // empty half; third+ -> centred stage-size window.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                guard let v = view, let win = v.window,
                      let vc = v._viewDelegate() as? DecoratedAppSceneViewController,
                      !vc.isMaximized, !vc.isOnStage else { return }
                let others = self.apps.filter { $0.appUUID != appUUID && !($0.view?.isHidden ?? true) && ($0.view?.alpha ?? 0) > 0.1 }
                let b = win.bounds
                if others.count == 1, let of = others[0].view?.frame,
                   of.width > b.width * 0.9, of.height < b.height * 0.75 {
                    let top = of.minY < b.height / 2
                    v.frame = top ? CGRect(x: 0, y: of.maxY, width: b.width, height: b.height - of.maxY)
                                  : CGRect(x: 0, y: 0, width: b.width, height: of.minY)
                    vc.updateOriginalFrame(); vc.applyScalePolicyForCurrentFrame()
                    NotificationCenter.default.post(name: Notification.Name("LCSplitChanged"), object: nil)
                } else if others.count >= 2 {
                    let w = max(220, b.width - 84); let h = w / (b.width / b.height)
                    v.frame = CGRect(x: (b.width - w) / 2, y: max(60, (b.height - h) / 2), width: w, height: h)
                    vc.updateOriginalFrame(); vc.applyScalePolicyForCurrentFrame()
                }
            }
            if self.apps.count == 1 {
                self.showDock()
            } else if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc public func minimizeAllWindows(except: DecoratedAppSceneViewController? = nil) {
        DispatchQueue.main.async {
            self.apps.forEach { app in
                if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                   vc != except {
                    app.view?.layer.removeAllAnimations()
                    vc.minimizeWindow()
                }
            }
        }
    }

    // MARK: - Minimised-window auto-close

    /// The time (seconds since 1970) a window was minimised, or nil
    /// if it was never recorded. Stored as NSNumber in the App Group
    /// defaults by DecoratedAppSceneViewController.minimizeWindow.
    private func minimizedAt(bundleId: String) -> Double? {
        let value = UserDefaults.lcShared().dictionary(forKey: "LCMinimizedAtTimestamps")?[bundleId]
        if let number = value as? NSNumber { return number.doubleValue }
        return value as? Double
    }

    /// True when a minimised window has been left alone longer than
    /// the auto-close time in Settings. Picture-in-Picture windows
    /// are never recorded as minimised, so they never reach here.
    func shouldAutoCloseMinimizedWindow(bundleId: String) -> Bool {
        // lcShared() is UserDefaults(suiteName:) which returns UserDefaults?,
        // so it must be unwrapped before calling bool/double on it.
        guard let defaults = UserDefaults.lcShared() else { return false }
        let autoCloseEnabled = defaults.object(forKey: "LCMinAutoCloseEnabled") == nil
            ? true : defaults.bool(forKey: "LCMinAutoCloseEnabled")
        guard autoCloseEnabled else { return false }
        let minutes = defaults.double(forKey: "LCMinAutoCloseMinutes")
        let limit = (minutes > 0 ? minutes : 30) * 60
        guard let at = minimizedAt(bundleId: bundleId) else { return false }
        return Date().timeIntervalSince1970 - at > limit
    }

    /// Close every window that has been left minimised longer than
    /// the chosen time. Apps with keep-alive on are exempt (the
    /// keep-alive whitelist). Called once a minute from the timer in
    /// init(), and the restore path checks the same condition before
    /// bringing a window back.
    @objc public func closeExpiredMinimizedWindows() {
        // lcShared() is UserDefaults(suiteName:) which returns UserDefaults?,
        // so it must be unwrapped before calling bool/dictionary/array/set on it.
        guard let defaults = UserDefaults.lcShared() else { return }
        let autoCloseEnabled = defaults.object(forKey: "LCMinAutoCloseEnabled") == nil
            ? true : defaults.bool(forKey: "LCMinAutoCloseEnabled")
        guard autoCloseEnabled else { return }
        guard let stamps = defaults.dictionary(forKey: "LCMinimizedAtTimestamps"),
              !stamps.isEmpty else { return }
        var minimised = defaults.array(forKey: "LCMinimizedAppBundlePaths") as? [String] ?? []
        var stampsLeft = stamps
        for app in apps {
            guard let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                  let bundleId = vc.appSceneVC.bundleId,
                  minimised.contains(bundleId),
                  shouldAutoCloseMinimizedWindow(bundleId: bundleId) else { continue }
            // Keep-alive apps are exempt from auto-close.
            if app.appInfo?.keepAlive == true { continue }
            vc.closeWindow()
            minimised.removeAll { $0 == bundleId }
            stampsLeft.removeValue(forKey: bundleId)
        }
        defaults.set(minimised, forKey: "LCMinimizedAppBundlePaths")
        defaults.set(stampsLeft, forKey: "LCMinimizedAtTimestamps")
    }
    
    @objc public func notifyDockCollapseChanged() {
        self.updateDockFrame()
        refreshWindowTitleBars()
    }

    /// v16: true while the Dock is out as a taskbar (visible,
    /// expanded, not hidden). Read by LCEdgeGestureManager (the
    /// Show-Desktop toggle does nothing while the Dock is out) and
    /// by DecoratedAppSceneViewController (the title bar follows
    /// the Dock: maximised + Dock out = window fullscreen with
    /// title bar; maximised + Dock away = screen fullscreen).
    @objc public var isTaskbarOut: Bool {
        isVisible && !isCollapsed && !isDockHidden
    }

    /// v16: re-apply the title-bar rule to every maximised window.
    /// Called when the Dock's collapse / hidden state changes (the
    /// title bar follows the Dock) — notifyDockCollapseChanged and
    /// userDefaultsDidChange share this instead of each keeping
    /// its own copy of the loop.
    @objc public func refreshWindowTitleBars() {
        apps.forEach { app in
            if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController, vc.isMaximized {
                vc.updateVerticalConstraints()
            }
        }
    }

    /// v16: always-on-top — the Dock is the topmost view in the
    /// key window, so no guest window may cover it. Called from
    /// updateDockFrame (every Dock re-layout) and bringViewToFront
    /// (a window coming forward), and from
    /// DecoratedAppSceneViewController touchesBegan (a tap bringing
    /// a window forward). The Dock's hosting view is only as big
    /// as the Dock itself, so bringing it to front never blocks
    /// touches outside the strip, and it never covers system UI
    /// (its frame is bounded to the lower half — v23: top pinned
    /// just below the screen midline, bottom at the safe-area
    /// bottom).
    @objc public func bringDockToFront() {
        // v17: keep the tap-to-collapse overlay in step with the
        // Dock's topmost state.
        updateDismissOverlay()
        guard let hostingController = hostingController,
              let superview = hostingController.view.superview else { return }
        superview.bringSubviewToFront(hostingController.view)
    }

    /// v17: tap-anywhere-to-collapse. While the Dock is expanded,
    /// a fullscreen transparent overlay sits directly below the
    /// Dock hosting view (above the app content) and collapses the
    /// Dock on any tap outside the Dock. It only exists while the
    /// Dock is out (isTaskbarOut) — collapsed / hidden / no Dock,
    /// there is nothing to dismiss, so it is removed. It never
    /// blocks the Dock itself (it is below the hosting view), and
    /// it never blocks system UI (it lives in the key window, below
    /// the status bar / control centre / home indicator layers).
    /// A tap on it is consumed (like the v14 taskbar backdrop): it
    /// collapses the Dock and does not reach the app below.
    /// Edge swipes still work while it is up: the tap recognizer
    /// only fires on taps, and a swipe is not a tap, so the
    /// window's edge recognizer sees the swipe normally.
    private var dismissOverlayView: UIView?

    /// v21: true when `point` (in `window` coordinates) falls
    /// inside any visible window's title bar (the UINavigationBar
    /// of a DecoratedAppSceneViewController). The title bar can sit
    /// at the TOP or at the BOTTOM of the window (bottomWindowBar
    /// setting), so this tests the bar's actual frame, not a fixed
    /// top/bottom strip — both are covered.
    func isPointInAnyTitleBar(_ point: CGPoint, in window: UIWindow) -> Bool {
        for app in apps {
            guard let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                  let navBar = vc.navigationBar,
                  let _ = navBar.window,
                  !navBar.isHidden, navBar.alpha > 0 else { continue }
            let barFrame = navBar.convert(navBar.bounds, to: window)
            if barFrame.contains(point) { return true }
        }
        return false
    }

    private func updateDismissOverlay() {
        guard let keyWindow = self.keyWindow else { return }
        guard isTaskbarOut, let hostingController = hostingController else {
            dismissOverlayView?.removeFromSuperview()
            dismissOverlayView = nil
            return
        }
        if dismissOverlayView == nil {
            // v21: DockDismissOverlayView — the tap-anywhere-to-dismiss
            // overlay, except over window title bars (see its hitTest).
            let overlay = DockDismissOverlayView(frame: keyWindow.bounds)
            overlay.backgroundColor = .clear
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            let tap = UITapGestureRecognizer(target: self, action: #selector(dismissOverlayTapped(_:)))
            overlay.addGestureRecognizer(tap)
            dismissOverlayView = overlay
        }
        guard let overlay = dismissOverlayView else { return }
        if overlay.superview !== keyWindow {
            keyWindow.addSubview(overlay)
        }
        // Directly below the Dock hosting view (Dock stays tappable)
        // and above everything else.
        if let dockView = hostingController.view, dockView.superview === keyWindow {
            keyWindow.insertSubview(overlay, belowSubview: dockView)
        }
        overlay.frame = keyWindow.bounds
    }

    @objc private func dismissOverlayTapped(_ gesture: UITapGestureRecognizer) {
        hideDockToSide()
    }

    /// Close one window (v16): through the window's own
    /// view-controller — app.view?._viewDelegate() as?
    /// DecoratedAppSceneViewController -> vc.closeWindow(). There
    /// is NO dockManager.closeWindow (the v14 build broke on
    /// exactly that call), so the × buttons and Close All go
    /// through this one entry point.
    func closeWindow(app: DockAppModel) {
        guard let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController else { return }
        vc.closeWindow()
        // v98: divider must not linger after closing split apps.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NotificationCenter.default.post(name: Notification.Name("LCSplitChanged"), object: nil)
        }
    }

    /// Close every open window (v16): snapshot first, because
    /// closeWindow removes the app from `apps` — iterating the
    /// live array would skip entries.
    @objc public func closeAllWindows() {
        let snapshot = apps
        for app in snapshot {
            closeWindow(app: app)
        }
    }
    
    // Toggle dock hide/show state
    @objc public func toggleDockVisibility() {
        DispatchQueue.main.async {
            self.isDockHidden.toggle()
            self.updateDockFrame()
        }
    }
    
    /// v16 (restored from upstream — the ORIGINAL Dock's edge-swipe
    /// logic, which is what makes an edge swipe work inside a guest
    /// app): show the Dock from hidden AND expand it (pop-out).
    /// The original only cleared isDockHidden; v16 also clears
    /// isCollapsed, because the Dock's resting state is the
    /// collapsed strip and a swipe that recalls it should land on
    /// the usable full bar, not the strip.
    /// v18: the 隐藏快捷栏 switch is AUTHORITATIVE — when it is ON,
    /// this refuses, so an edge swipe can never bring the Dock
    /// back while the user hid it via the switch. (The gesture
    /// manager checks the same setting first; this is the choke
    /// point for any other caller.)
    @objc public func showDockFromHidden() {
        guard !hideDockSetting else { return }
        DispatchQueue.main.async {
            self.isDockHidden = false
            self.isCollapsed = false
            self.updateDockFrame()
            // v20: the title bar follows the Dock — re-run the
            // title-bar rule now that isTaskbarOut is true, so a
            // maximised window switches to window fullscreen
            // (title bar shown) while the Dock is out. The
            // edge-swipe path never did this (only the hide-Dock
            // switch did), so the window stayed screen fullscreen
            // with the Dock out.
            self.refreshWindowTitleBars()
        }
    }

    /// v16 (restored from upstream, state remapped): collapse the
    /// Dock to its side strip (close). The original set
    /// isDockHidden = true (fully off-screen); v16 collapses
    /// instead, because the strip IS the Dock's resting place at
    /// the side and fully-hiding belongs to the 隐藏快捷栏 switch
    /// (LCHideDock) alone.
    @objc public func hideDockToSide() {
        DispatchQueue.main.async {
            self.isCollapsed = true
            self.updateDockFrame()
            // v20: same as showDockFromHidden — re-run the
            // title-bar rule now that isTaskbarOut is false, so a
            // maximised window returns to screen fullscreen
            // (title bar hidden) when the Dock collapses.
            self.refreshWindowTitleBars()
        }
    }

    // v18: the Dock's own UIScreenEdgePanGestureRecognizer is GONE.
    // It never fired inside fullscreen guest apps (v17 log), so the
    // UIPan in LCEdgeGestureManager drives the Dock directly
    // (evaluateGesture's Dock branch -> toggleDock ->
    // showDockFromHidden / hideDockToSide). The Dock's decision
    // (30 pt, lower half only, no velocity, no sensitivity) is
    // copied there as LCEdgeGestureManager.dockToggleDistance.

    // MARK: - Multitask Mode Check
    private func isDockEnabled() -> Bool {
        let multitaskMode = MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        return multitaskMode == .virtualWindow
    }
}

// MARK: - SwiftUI Dock View
@available(iOS 16.0, *)
public struct MultitaskDockSwiftView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    // Calculate dynamic padding based on user settings
    private var dynamicPadding: CGFloat {
        let basePadding: CGFloat = 4
        let extraPadding = (dockManager.dockWidth - MultitaskDockManager.Constants.defaultDockWidth) * 0.2
        return max(basePadding, basePadding + extraPadding)
    }

    /// v23: the icon list's height inside the Dock frame — its
    /// content height (icons + gaps), capped at the space left in
    /// the frame after the fixed chrome (padding + MinimizeAll +
    /// Close All + VStack spacing), so a short list stays compact
    /// and a long list scrolls. The Close All pill is ~30 pt tall
    /// (13 pt text + 12 pt vertical padding).
    private func iconListHeight(in frameHeight: CGFloat) -> CGFloat {
        let count = dockManager.apps.count
        guard count > 0 else { return 0 }
        let contentHeight = CGFloat(count) * dockManager.adaptiveIconSize
            + CGFloat(count - 1) * 8
        let chromeHeight = dynamicPadding * 2 + dockManager.adaptiveIconSize + 30 + 16
        return min(contentHeight, max(0, frameHeight - chromeHeight))
    }
    
    public var body: some View {
        GeometryReader { g in
            // v18: collapsed = NOTHING at all. The v17 EmptyView
            // sat inside a padded, background-filled VStack, so it
            // still rendered a faint pill (padding + black 0.3 fill
            // + white 0.3 stroke, ~8×8 pt) — the "water droplet"
            // Zoe saw at the right edge after hiding the Dock. The
            // body itself now branches at the top level: in the
            // collapsed state there is no VStack, no padding, no
            // background, no opacity layer — literally no view.
            // The hosting view stays mounted (so the expand path
            // still works), but it renders nothing and takes no
            // touches: an empty SwiftUI view has no hit target, so
            // touches pass through to the app below. Expand is by
            // the edge swipe (LCEdgeGestureManager's UIPan), not
            // by tapping anything — there is nothing to tap.
            if dockManager.isCollapsed {
                EmptyView()
            } else {
                VStack(spacing: 8) {
                    MinimizeAllButtonView()
                        .onTapGesture {
                            dockManager.minimizeAllWindows()
                        }

                    // v23: the icon list scrolls vertically (no
                    // scroll bar) when it does not fit. Minimize-all
                    // stays fixed above and close-all stays fixed
                    // below, outside the ScrollView. The icons keep
                    // their normal size — overflow scrolls instead
                    // of shrinking. The ScrollView's height is its
                    // content height, capped at the space left in
                    // the frame, so a short list stays compact (the
                    // VStack is centred in the frame, as before)
                    // and a long list scrolls.
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 8) {
                            ForEach(dockManager.apps) { app in
                                // v16: every running app gets a × that
                                // closes just that window (closeWindow),
                                // on top of the icon tap that switches
                                // to it. The × is a sibling in a ZStack,
                                // NOT nested inside AppIconView, so the
                                // icon's press gesture and the × tap never
                                // fight over the same touch.
                                ZStack(alignment: .topTrailing) {
                                    AppIconView(app: app)
                                    Button(action: { dockManager.closeWindow(app: app) }) {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.white)
                                            .frame(width: 16, height: 16)
                                            .background(Circle().fill(Color.red))
                                    }
                                    // v15 tap-target fix, kept: the visual
                                    // red circle stays 16 pt, but the
                                    // tappable area is 36×36 (contentShape),
                                    // offset so the circle's centre stays
                                    // on the icon's top-right corner.
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                                    .offset(x: 15, y: -15)
                                }
                            }
                        }
                    }
                    .frame(height: iconListHeight(in: g.size.height))

                    // v16: close every open window at once. v24:
                    // "全部关闭" at 13pt + 10pt side padding is ~72pt,
                    // exactly the Dock's 80pt width minus its 4pt
                    // padding, so it truncated to "全..". 12pt + 6pt
                    // padding is ~60pt and fits, with a scale-down
                    // safety net so it can never truncate again.
                    Button(action: { dockManager.closeAllWindows() }) {
                            Text("lc.taskbar.closeAll".loc)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color.red.opacity(0.8)))
                        }
                    }
                .padding(dynamicPadding)
                .modifier { content in
                    if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                        content.glassEffect(.regular, in: .rect(cornerRadius: 15))
                    } else {
                        content.background(
                            RoundedRectangle(cornerRadius: 15)
                                .fill(Color.black.opacity(dockManager.isDockHidden ? 0.3 : 0.7))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 15)
                                        .stroke(Color.white.opacity(dockManager.isDockHidden ? 0.1 : 0.3), lineWidth: 1)
                                )
                        )
                    }
                }
                .scaleEffect(dockManager.isVisible ? 1.0 : 0.8)
                .opacity(dockManager.isDockHidden ? 0.4 : 1.0)
                .position(x: g.size.width / 2, y: g.size.height / 2)
            }
        }



        .ignoresSafeArea()
        // v16: NO drag-to-move. The Dock is fixed to the edge the
        // mirror switch picks (left-handed = right edge) at a fixed
        // lower-half Y — it cannot be dragged to another side or
        // another height. The old DragGesture(minimumDistance: 5)
        // (move + snap-back + the v14-removed swipe-away hide) is
        // gone entirely, with its dragOffset / isMoving state,
        // isPositionChangeGesture and updateFrameAfterAnimation.
        // The icon tap is a plain Button (v24; it used to be
        // onPressGesture's DragGesture minimumDistance 0, which
        // hijacked ScrollView drags — see DockIconButtonStyle).
        // It is a tap, not a repositioning drag.
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isCollapsed)
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isDockHidden)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.dockWidth)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.settingsChanged)
    }
    
    public init() {}
}

// MARK: - Minimize All Button View
@available(iOS 16.0, *)
struct MinimizeAllButtonView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.8))
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Image(systemName: "rectangle.stack.badge.minus")
                .foregroundColor(.white)
                .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .semibold))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
    }
}

// MARK: - Icon Cache Manager
class IconCacheManager {
    static let shared = IconCacheManager()
    private var cache: [String: UIImage] = [:]
    private let cacheQueue = DispatchQueue(label: "icon.cache.queue", attributes: .concurrent)
    
    private init() {}
    
    func getIcon(for key: String) -> UIImage? {
        return cacheQueue.sync {
            return cache[key]
        }
    }
    
    func setIcon(_ icon: UIImage, for key: String) {
        cacheQueue.async(flags: .barrier) {
            self.cache[key] = icon
        }
    }
    
    func clearCache() {
        cacheQueue.async(flags: .barrier) {
            self.cache.removeAll()
        }
    }
}
// MARK: - App Icon View
@available(iOS 16.0, *)
struct AppIconView: View {
    let app: DockAppModel
    @State private var appIcon: UIImage?
    @State private var isLoading = true
    @EnvironmentObject var dockManager: MultitaskDockManager
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    
    private var iconSize: CGFloat {
        return dockManager.adaptiveIconSize
    }
    
    var body: some View {
        Button {
            let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
            impactFeedback.impactOccurred()
            let _ = dockManager.bringMultitaskViewToFront(uuid: app.appUUID)
        } label: {
            Group {
                if isLoading && appIcon == nil {
                    LoadingIconView()
                } else if let icon = appIcon {
                    IconImageView(icon: icon)
                } else {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color.gray.opacity(0.3))
                }
            }
            .frame(width: iconSize, height: iconSize)
            .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 3)
        }
        .buttonStyle(DockIconButtonStyle())
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: MultitaskDockManager.Constants.standardAnimationDuration), value: dockManager.settingsChanged)
        .onAppear {
            loadAppIcon()
        }
    }
    
    private func loadAppIcon() {
        let cacheKey = "\(app.appName)_\(app.appUUID)"
        
        if let cachedIcon = IconCacheManager.shared.getIcon(for: cacheKey) {
            self.appIcon = cachedIcon
            self.isLoading = false
            return
        }
        
        DispatchQueue.global(qos: .userInitiated).async {
            var finalIcon: UIImage?
            
            if let appInfo = self.app.appInfo {
                finalIcon = appInfo.iconIsDarkIcon(darkModeIcon)
            } else {
                if let foundAppInfo = AppInfoProvider.shared.findAppInfo(appName: self.app.appName, dataUUID: self.app.appUUID) {
                    finalIcon = foundAppInfo.iconIsDarkIcon(darkModeIcon)
                }
            }
            
            DispatchQueue.main.async {
                self.isLoading = false
                if let icon = finalIcon {
                    self.appIcon = icon
                    IconCacheManager.shared.setIcon(icon, for: cacheKey)
                }
            }
        }
    }
}

// MARK: - Dock Icon Button Style
// v24: the icon tap is a real Button, not a DragGesture. The old
// onPressGesture (simultaneous DragGesture minimumDistance 0)
// recognised every drag starting on an icon before the ScrollView's
// pan could, so the list never scrolled — and the drag's onEnded
// switched apps instead (that is why Zoe's scroll attempts kept
// switching apps). A Button coexists with ScrollView scrolling:
// drags scroll, taps switch. The style keeps the 1.15x press scale.
struct DockIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 1.15 : 1.0)
            .animation(.easeInOut(duration: 0.1), value: configuration.isPressed)
    }
}

// MARK: - Loading Icon View
struct LoadingIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.3))
            
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.2)
        }
    }
}

/// v21: the tap-anywhere-to-dismiss overlay, with a hole over
/// window title bars. When the Dock is out, taps on a window's
/// title bar — minimize / maximize / close buttons, app-name
/// menu, title-bar drag — must reach the buttons, not dismiss
/// the Dock. hitTest returns nil for points inside any visible
/// title bar, so the touch falls through to the window below;
/// everywhere else the overlay catches the tap and dismisses
/// the Dock. The title bar can sit at the TOP or at the BOTTOM
/// of the window (bottomWindowBar setting); the check uses the
/// bar's actual frame, so both are covered.
@available(iOS 16.0, *)
private final class DockDismissOverlayView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let window = self.window else { return super.hitTest(point, with: event) }
        // Overlay fills keyWindow, but convert anyway so the test
        // stays correct if the overlay is ever inset or transformed.
        let windowPoint = convert(point, to: window)
        if MultitaskDockManager.shared.isPointInAnyTitleBar(windowPoint, in: window) {
            return nil
        }
        return super.hitTest(point, with: event)
    }
}
