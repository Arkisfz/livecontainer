//
//  LCPanelView.swift
//  LiveContainerSwiftUI
//
//  The slide-in side panels (step 2 of the gesture rebuild), modelled
//  on the enhanced build (symbols in its SwiftUI binary):
//
//  - v14: the App page is a slim GLASS TASKBAR, not the old
//    floating card — one column of running-app icons (48 pt), each
//    with a red × close badge, a "Close All" pill at the bottom,
//    lower half of the screen (top at 50% height, bottom 120 pt
//    above the bottom so it never reaches the Dock), flush against
//    the screen edge (2 pt margin), thin faint border. Tap an icon
//    to switch to that app; tap anywhere else to hide the bar and
//    return to the fullscreen window.
//  - czfPanelOverlayBackdrop: tap the backdrop to close (the
//    taskbar's backdrop is transparent — no dimming — but still
//    closes on any tap outside the bar)
//  - czfPanelDragged: / YPanelGrabber: drag the handle to dismiss
//    (Sources drawer only now — the taskbar has no grabber)
//  - SourcesPanelView: the Sources page, still the old floating
//    card, hosted in the same drawer
//  - Opened from the edge gestures. The enhanced build also has
//    a Dock entry (czfOpenAppPanelFromDock), but our Dock has no
//    button for it — adding one is a UI decision, so it is left
//    unwired for now (see the v10 handover note).
//
//  The panel lives in a UIHostingController added to the key window,
//  the same pattern as MultitaskDockManager.hostingController.
//  v12: the hosting view is HIDDEN while the panel is closed (it
//  used to stay mounted and visible, and its full-window view
//  swallowed the taps meant for the app list underneath — the
//  "grid goes dead after the first right swipe" bug). It is
//  unhidden on open and hidden again 0.35 s after close, once the
//  slide-out animation has finished.
//
//  NOTE: the enhanced version has no source — this is a
//  re-implementation of its behaviour and layout from the binary
//  symbols and screenshots, not pasted code.
//

import SwiftUI

/// Which page the drawer shows. nil means closed.
enum LCPanelPage {
    case app
    case sources
}

final class LCPanelManager: ObservableObject {
    static let shared = LCPanelManager()

    @Published var openPage: LCPanelPage? = nil {
        didSet {
            // v15 (Problem 2b): tell the (ObjC) window controllers
            // the taskbar opened or closed, so a maximised window
            // can show/hide its title bar. Only post when the value
            // actually changed (openPanel can set the same page
            // again).
            guard oldValue != openPage else { return }
            NotificationCenter.default.post(
                name: Notification.Name(LCPanelStateBridge.visibilityDidChangeNotification),
                object: nil)
        }
    }

    var isOpen: Bool { openPage != nil }

    /// Panel-toggle debounce (enhanced: 0.4 s, rea report §2.5).
    /// Guards togglePanel only — the gesture entry point — so taps
    /// on the backdrop / close button / running apps stay instant.
    private var lastToggleAt = Date.distantPast
    private static let toggleDebounce: TimeInterval = 0.4

    func openPanel(_ page: LCPanelPage) {
        guard ensureHostingController() else { return }
        // Unhide before animating in (closePanel hides the view
        // 0.35 s after closing, so it is hidden here on a re-open).
        hostingController?.view.isHidden = false
        withAnimation(.easeOut(duration: 0.25)) { openPage = page }
    }

    func closePanel() {
        guard openPage != nil else { return }
        withAnimation(.easeOut(duration: 0.25)) { openPage = nil }
        // Hide the hosting view once the 0.25 s slide-out animation
        // has finished, so its full-window view cannot swallow
        // touches meant for the app underneath. A re-open inside
        // the delay must not hide the view again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.openPage == nil else { return }
            self.hostingController?.view.isHidden = true
        }
    }

    func togglePanel(_ page: LCPanelPage) {
        // 0.4 s debounce (enhanced) + medium haptic on every
        // gesture-driven panel toggle.
        guard Date().timeIntervalSince(lastToggleAt) >= Self.toggleDebounce else { return }
        lastToggleAt = Date()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if openPage == page {
            closePanel()
        } else {
            openPanel(page)
        }
    }

    // Type-erased like MultitaskDockManager.hostingController
    // (MultitaskDockView.swift:157): LCPanelRootView is iOS 16+ only,
    // so the concrete view type must not leak into this declaration.
    private var hostingController: UIHostingController<AnyView>?

    @discardableResult
    private func ensureHostingController() -> Bool {
        // LCPanelRootView is iOS 16+ only (it observes
        // MultitaskDockManager): on iOS 15 the panel simply never opens.
        guard #available(iOS 16.0, *) else { return false }
        if hostingController != nil { return true }
        guard let keyWindow = Self.keyWindow else { return false }
        let controller = UIHostingController(rootView: AnyView(LCPanelRootView()))
        controller.view.backgroundColor = .clear
        // Starts hidden: openPanel unhides it. A visible-but-empty
        // hosting view would sit over the app list and eat taps.
        controller.view.isHidden = true
        controller.view.frame = keyWindow.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        keyWindow.addSubview(controller.view)
        hostingController = controller
        return true
    }

    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }
}

/// ObjC bridge for the taskbar/panel state (v15, Problem 2b).
/// DecoratedAppSceneViewController is ObjC and cannot see the
/// Swift-only LCPanelManager, so it reads the panel state and the
/// visibility-change notification name through here.
@objc final class LCPanelStateBridge: NSObject {
    /// True while the taskbar (or Sources drawer) is open.
    @objc static var isPanelOpen: Bool { LCPanelManager.shared.isOpen }
    /// Posted (no userInfo — observers re-read isPanelOpen) whenever
    /// LCPanelManager.openPage changes.
    @objc static let visibilityDidChangeNotification = "LCPanelVisibilityDidChange"
}

/// iOS 16+ only: the panel observes MultitaskDockManager (running
/// windows strip), which is @available(iOS 16.0, *). Mirrors
/// MultitaskDockSwiftView in MultitaskDockView.swift.
@available(iOS 16.0, *)
struct LCPanelRootView: View {
    @ObservedObject private var manager = LCPanelManager.shared
    @ObservedObject private var dockManager = MultitaskDockManager.shared

    // Same default as the settings page (LCMultitaskGestureView) and
    // the gesture manager: left-handed mirroring is ON by default.
    // @AppStorage, so flipping the left-handed switch in Settings
    // moves the taskbar to the other edge immediately, no relaunch.
    @AppStorage("LCEdgeSwipeLeftHanded") private var leftHanded = true

    /// Taskbar width (v14, E): adjustable in the multitask settings
    /// (LCTaskbarWidth, App Group suite). Slim default 80 pt — just
    /// one icon column (48 pt icons) plus small margins.
    @AppStorage("LCTaskbarWidth", store: LCUtils.appGroupUserDefault) private var taskbarWidth: Double = 80

    /// Last page shown, so the drawer keeps its content while it
    /// slides out (openPage is already nil by then).
    @State private var lastPage: LCPanelPage = .app
    /// Live drag offset while the grabber is being dragged
    /// (Sources drawer only — the taskbar has no grabber).
    @State private var dragOffset: CGFloat = 0

    /// Floating-card insets (v12, bead-style) for the SOURCES
    /// drawer: it floats below the status bar / Dynamic Island (and
    /// the app-list top pills) and above the home indicator.
    private static let topInset: CGFloat = 64
    private static let bottomInset: CGFloat = 34

    /// Taskbar geometry (v14, slim): the bar hugs its icons — one
    /// 48 pt icon column plus small margins. It starts halfway down
    /// the screen and stops 120 pt above the bottom, so it never
    /// reaches the Dock. The height is derived, not a setting.
    private static let taskbarTopFraction: CGFloat = 0.5
    private static let taskbarBottomInset: CGFloat = 120
    private static let taskbarIconSize: CGFloat = 48
    private static let taskbarIconSpacing: CGFloat = 10
    /// Taskbar edge margin (v14): the bar sits flush against the
    /// screen edge — about 2 pt, no visible gap (the earlier 4 pt
    /// still left a visible gap). Left-handed: trailing edge;
    /// right-handed: leading edge.
    private static let taskbarEdgeMargin: CGFloat = 2

    private var panelAlignment: Alignment {
        Alignment(horizontal: leftHanded ? .trailing : .leading, vertical: .top)
    }

    private func drawerWidth(for page: LCPanelPage, size: CGSize) -> CGFloat {
        switch page {
        case .app:
            // Taskbar: exactly the width setting (slim, icon column).
            return CGFloat(taskbarWidth)
        case .sources:
            return min(320, size.width * 0.82)
        }
    }

    private func drawerOffset(for page: LCPanelPage, size: CGSize) -> CGFloat {
        let width = drawerWidth(for: page, size: size)
        // The taskbar carries a 2 pt edge margin in its frame, so it
        // must slide width + margin off-screen to hide completely.
        let offScreen: CGFloat = page == .app
            ? (leftHanded ? width + Self.taskbarEdgeMargin : -(width + Self.taskbarEdgeMargin))
            : (leftHanded ? width : -width)
        return (manager.openPage == nil ? offScreen : 0) + dragOffset
    }

    /// Taskbar height for the screen size: from halfway down to
    /// 120 pt above the bottom (never touches the Dock). Floored so
    /// a short screen still fits an icon and the Close All button.
    private func taskbarHeight(size: CGSize) -> CGFloat {
        max(140, size.height * Self.taskbarTopFraction - Self.taskbarBottomInset)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let page = manager.openPage ?? lastPage
            ZStack(alignment: panelAlignment) {
                // Backdrop: catches taps outside the drawer. The two
                // pages differ — v14: the taskbar's backdrop is
                // TRANSPARENT (no dimming, so the fullscreen window
                // stays fully visible) but it still closes the bar on
                // any tap outside it; the Sources drawer keeps the
                // dimmed backdrop. Both are inert while closed, so
                // the grid and guest apps stay tappable.
                // .contentShape(Rectangle()) guarantees the clear
                // backdrop still receives taps; it sits BELOW the
                // drawer in the ZStack, so taps on the bar itself
                // reach the bar, not the backdrop.
                Group {
                    if page == .app {
                        Color.clear
                    } else {
                        Color.black.opacity(0.3)
                    }
                }
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { manager.closePanel() }
                .allowsHitTesting(manager.openPage != nil)
                // The drawer is deliberately mounted even when the
                // panel is closed, so it can animate open; it is
                // hidden off-screen via `drawerOffset` and the
                // hosting view is hidden when closed (see
                // LCPanelManager). Its content is always the last
                // page shown, so the drawer does not flash a wrong
                // page while it slides out.
                if page == .app {
                    taskbarDrawer(size: size)
                        .offset(x: drawerOffset(for: .app, size: size))
                        .padding(.top, size.height * Self.taskbarTopFraction)
                        .padding(.bottom, Self.taskbarBottomInset)
                        .padding(leftHanded ? .trailing : .leading, Self.taskbarEdgeMargin)
                } else {
                    sourcesDrawer(size: size)
                        .offset(x: drawerOffset(for: .sources, size: size))
                        .padding(.top, Self.topInset)
                        .padding(.bottom, Self.bottomInset)
                }
            }
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.25), value: manager.openPage)
        .onReceive(manager.$openPage) { page in
            if let page { lastPage = page }
        }
    }

    // MARK: - Taskbar drawer (v14, app page)

    /// The taskbar: a slim glass strip hugging its icons — one
    /// 48 pt icon column plus small margins, no title, no names,
    /// no "all apps", no home entry. Lower half of the screen
    /// (top at 50% height, bottom 120 pt above the bottom, so it
    /// never reaches the Dock), flush against the screen edge
    /// (2 pt margin). Thin, faint border — not a big card.
    private func taskbarDrawer(size: CGSize) -> some View {
        VStack(spacing: Self.taskbarIconSpacing) {
            // Running apps only, one icon column. Scrolls when more
            // windows are open than fit in the lower half.
            ScrollView(showsIndicators: false) {
                VStack(spacing: Self.taskbarIconSpacing) {
                    ForEach(runningApps, id: \.appUUID) { app in
                        taskbarItem(app: app)
                    }
                }
            }
            // Close All pill, pinned to the bottom of the bar.
            Button {
                manager.closePanel()
                closeAllWindows()
            } label: {
                Text("lc.taskbar.closeAll".loc)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.secondary.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 10)
        .frame(width: drawerWidth(for: .app, size: size))
        .frame(height: taskbarHeight(size: size))
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.white.opacity(0.15), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
    }

    private var runningApps: [DockAppModel] {
        dockManager.apps
    }

    /// One taskbar icon: tap switches to that app (brings its
    /// window to the front, maximised) and hides the bar; the
    /// small × badge at the top-right closes that window.
    /// The two are SIBLING buttons in a ZStack — never nested
    /// (a Button inside a Button's label swallows the inner tap).
    private func taskbarItem(app: DockAppModel) -> some View {
        ZStack(alignment: .topTrailing) {
            Button {
                manager.closePanel()
                _ = dockManager.bringMultitaskViewToFront(uuid: app.appUUID)
            } label: {
                if let icon = app.appInfo?.iconIsDarkIcon(false) {
                    IconImageView(icon: icon)
                        .frame(width: Self.taskbarIconSize, height: Self.taskbarIconSize)
                } else {
                    RoundedRectangle(cornerRadius: Self.taskbarIconSize * 0.2667)
                        .fill(Color.secondary.opacity(0.2))
                        .frame(width: Self.taskbarIconSize, height: Self.taskbarIconSize)
                }
            }
            .buttonStyle(.plain)
            // × close badge, top-right of the icon. Its own Button
            // on top, so tapping it closes instead of switching.
            // v15 (Problem 3): the visible badge stays a 16 pt red
            // circle, but the tappable area is 36×36 — the 16 pt hit
            // target was nearly unhittable next to the 48 pt icon.
            // contentShape(Rectangle()) makes the whole 36×36 area
            // tappable, not just the visible circle. The 36×36 area
            // is centred on the original circle's centre (offset
            // 15,-15 instead of 5,-5), so the visible circle does
            // not move, and the icon's centre (24,24) stays outside
            // the × hit area — tapping the middle of an icon still
            // switches to it.
            Button {
                closeWindow(app: app)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color.red, in: Circle())
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 15, y: -15)
        }
    }

    /// Closes one window through the window's own close entry
    /// (DecoratedAppSceneViewController.closeWindow: terminates the
    /// app scene and removes the window). MultitaskDockManager has
    /// no closeWindow method — the v14 build failed on that call.
    private func closeWindow(app: DockAppModel) {
        if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController {
            vc.closeWindow()
        }
    }

    /// Closes every open window through the same close entry.
    private func closeAllWindows() {
        let apps = runningApps
        for app in apps {
            closeWindow(app: app)
        }
    }

    // MARK: - Sources drawer (unchanged floating card)

    private func sourcesDrawer(size: CGSize) -> some View {
        VStack(spacing: 0) {
            // YPanelGrabber: drag handle (drag it toward the edge to
            // dismiss, czfPanelDragged:).
            RoundedRectangle(cornerRadius: 2.5)
                .fill(Color.secondary.opacity(0.6))
                .frame(width: 36, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .gesture(dragToDismissGesture(width: drawerWidth(for: .sources, size: size)))
            sourcesPageContent
        }
        // czfAppPanelBottomInset: inset inside the drawer, below the
        // content (padding outside the frame would push the drawer
        // off the bottom of the screen).
        .padding(.bottom, 24)
        // Floating card (v12): height capped so the drawer sits
        // between the top/bottom insets; the ScrollView inside
        // sourcesPageContent scrolls within the capped height.
        // v13 fix: SwiftUI has no .frame(width:maxHeight:) overload —
        // width and the height cap must be two separate .frame calls.
        .frame(width: drawerWidth(for: .sources, size: size))
        .frame(maxHeight: size.height - Self.topInset - Self.bottomInset)
        .background(Color(UIColor.systemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.25), radius: 16, x: 0, y: 6)
    }

    /// Drag the grabber toward the panel edge to dismiss the drawer.
    private func dragToDismissGesture(width: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                let translation = value.translation.width
                // Only follow outward drags (toward the panel edge).
                if leftHanded {
                    dragOffset = max(0, min(translation, width))
                } else {
                    dragOffset = min(0, max(translation, -width))
                }
            }
            .onEnded { value in
                let outward = leftHanded ? value.translation.width : -value.translation.width
                if outward > 80 {
                    dragOffset = 0
                    manager.closePanel()
                } else {
                    withAnimation(.easeOut(duration: 0.2)) { dragOffset = 0 }
                }
            }
    }

    // MARK: - Sources page

    // SourcesPanelView: the Sources list, with its own NavigationView
    // (isEmbeddedInSettings: false) because the drawer has none.
    private var sourcesPageContent: some View {
        LCSourcesView(isEmbeddedInSettings: false)
    }
}
