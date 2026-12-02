//
//  LCPanelView.swift
//  LiveContainerSwiftUI
//
//  The slide-in side panels (step 2 of the gesture rebuild), modelled
//  on the enhanced build (symbols in its SwiftUI binary):
//
//  - PinnedAppsStripView: a horizontal strip of pinned apps
//  - RunningAppsStripView: a horizontal strip of running windows
//  - AllAppsButtonView + _showAllApps: a button that expands
//    AllAppsListView (the full app list)
//  - czfPanelOverlayBackdrop: tap the backdrop to close
//  - czfPanelDragged: / YPanelGrabber: drag the handle to dismiss
//  - czfAppPanelBottomInset: bottom inset of the panel
//  - SourcesPanelView: the Sources page, hosted in the same drawer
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

    @Published var openPage: LCPanelPage? = nil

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

/// iOS 16+ only: the panel observes MultitaskDockManager (running
/// windows strip), which is @available(iOS 16.0, *). Mirrors
/// MultitaskDockSwiftView in MultitaskDockView.swift.
@available(iOS 16.0, *)
struct LCPanelRootView: View {
    @ObservedObject private var manager = LCPanelManager.shared
    @ObservedObject private var dockManager = MultitaskDockManager.shared
    @ObservedObject private var sortManager = LCAppSortManager.shared
    @ObservedObject private var sharedModel = DataManager.shared.model

    // Same default as the settings page (LCMultitaskGestureView) and
    // the gesture manager: left-handed mirroring is ON by default.
    @AppStorage("LCEdgeSwipeLeftHanded") private var leftHanded = true

    /// Last page shown, so the drawer keeps its content while it
    /// slides out (openPage is already nil by then).
    @State private var lastPage: LCPanelPage = .app
    /// Whether the full app list is expanded (AllAppsButtonView).
    /// v12: expanded by default — the panel used to open mostly
    /// empty, with the list hidden behind the button.
    @State private var showAllApps = true
    /// Live drag offset while the grabber is being dragged.
    @State private var dragOffset: CGFloat = 0

    /// Floating-card insets (v12, bead-style): the drawer no longer
    /// runs full height — it floats below the status bar / Dynamic
    /// Island (and the app-list top pills) and above the home
    /// indicator, like the bead plugin's drawer.
    private static let topInset: CGFloat = 64
    private static let bottomInset: CGFloat = 34

    private var panelAlignment: Alignment {
        Alignment(horizontal: leftHanded ? .trailing : .leading, vertical: .top)
    }

    private func drawerWidth(size: CGSize) -> CGFloat {
        min(320, size.width * 0.82)
    }

    private func drawerOffset(size: CGSize) -> CGFloat {
        let width = drawerWidth(size: size)
        let offScreen: CGFloat = leftHanded ? width : -width
        return (manager.openPage == nil ? offScreen : 0) + dragOffset
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: panelAlignment) {
                // czfPanelOverlayBackdrop: tap the empty area to close.
                Color.black.opacity(manager.openPage == nil ? 0 : 0.3)
                    .ignoresSafeArea()
                    .onTapGesture { manager.closePanel() }
                    .allowsHitTesting(manager.openPage != nil)
                drawer(page: manager.openPage ?? lastPage, size: geo.size)
                    .padding(.top, Self.topInset)
                    .padding(.bottom, Self.bottomInset)
                    .offset(x: drawerOffset(size: geo.size))
            }
        }
        .ignoresSafeArea()
        .animation(.easeOut(duration: 0.25), value: manager.openPage)
        .onReceive(manager.$openPage) { page in
            if let page { lastPage = page }
        }
    }

    // MARK: - Drawer

    private func drawer(page: LCPanelPage, size: CGSize) -> some View {
        VStack(spacing: 0) {
            // YPanelGrabber: drag handle (drag it toward the edge to
            // dismiss, czfPanelDragged:).
            RoundedRectangle(cornerRadius: 2.5)
                .fill(Color.secondary.opacity(0.6))
                .frame(width: 36, height: 5)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .gesture(dragToDismissGesture(width: drawerWidth(size: size)))
            switch page {
            case .app:
                appPageContent
            case .sources:
                sourcesPageContent
            }
        }
        // czfAppPanelBottomInset: inset inside the drawer, below the
        // content (padding outside the frame would push the drawer
        // off the bottom of the screen).
        .padding(.bottom, 24)
        // Floating card (v12): height capped so the drawer sits
        // between the top/bottom insets; the ScrollView inside
        // appPageContent scrolls within the capped height.
        // v13 fix: SwiftUI has no .frame(width:maxHeight:) overload —
        // width and the height cap must be two separate .frame calls.
        .frame(width: drawerWidth(size: size))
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

    // MARK: - App page

    private var appPageContent: some View {
        VStack(spacing: 0) {
            HStack {
                Text("lc.gesture.appPanel".loc)
                    .font(.headline)
                Spacer()
                Button { manager.closePanel() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                        .background(Color.secondary.opacity(0.15), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // PinnedAppsStripView
                    if !pinnedApps.isEmpty {
                        stripSection(title: "lc.panel.pinned".loc, apps: pinnedApps)
                    }
                    // RunningAppsStripView
                    if !runningApps.isEmpty {
                        runningStripSection
                    }
                    // AllAppsButtonView: tap to expand AllAppsListView.
                    Button {
                        withAnimation { showAllApps.toggle() }
                    } label: {
                        HStack {
                            Text("lc.panel.allApps".loc)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: showAllApps ? "chevron.up" : "chevron.down")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .padding(.horizontal, 16)
                    if showAllApps {
                        allAppsList
                    }
                }
                .padding(.vertical, 8)
            }
        }
    }

    private var pinnedApps: [LCAppModel] {
        sharedModel.apps.filter { sortManager.isPinned($0) }
    }

    private var runningApps: [DockAppModel] {
        dockManager.apps
    }

    private func stripSection(title: String, apps: [LCAppModel]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(apps, id: \.self) { app in
                        stripItem(app: app)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var runningStripSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("lc.panel.running".loc)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(runningApps, id: \.appUUID) { app in
                        runningStripItem(app: app)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func stripItem(app: LCAppModel) -> some View {
        Button { launch(app) } label: {
            VStack(spacing: 4) {
                if let icon = app.appInfo.iconIsDarkIcon(false) {
                    IconImageView(icon: icon)
                        .frame(width: 48, height: 48)
                } else {
                    RoundedRectangle(cornerRadius: 48 * 0.2667)
                        .fill(Color.secondary.opacity(0.2))
                        .frame(width: 48, height: 48)
                }
                Text(app.displayName)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .frame(width: 60)
            }
        }
        .buttonStyle(.plain)
    }

    private func runningStripItem(app: DockAppModel) -> some View {
        Button {
            manager.closePanel()
            _ = dockManager.bringMultitaskViewToFront(uuid: app.appUUID)
        } label: {
            VStack(spacing: 4) {
                if let icon = app.appInfo?.iconIsDarkIcon(false) {
                    IconImageView(icon: icon)
                        .frame(width: 48, height: 48)
                } else {
                    RoundedRectangle(cornerRadius: 48 * 0.2667)
                        .fill(Color.secondary.opacity(0.2))
                        .frame(width: 48, height: 48)
                }
                Text(app.appName)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .frame(width: 60)
            }
        }
        .buttonStyle(.plain)
    }

    // AllAppsListView: the full app list in the app-list sort order.
    private var allAppsList: some View {
        VStack(spacing: 0) {
            ForEach(sortManager.sortedApps, id: \.self) { app in
                Button { launch(app) } label: {
                    HStack(spacing: 12) {
                        if let icon = app.appInfo.iconIsDarkIcon(false) {
                            IconImageView(icon: icon)
                                .frame(width: 40, height: 40)
                        } else {
                            RoundedRectangle(cornerRadius: 40 * 0.2667)
                                .fill(Color.secondary.opacity(0.2))
                                .frame(width: 40, height: 40)
                        }
                        Text(app.displayName)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        if isRunning(app) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func isRunning(_ app: LCAppModel) -> Bool {
        guard let folderName = app.uiSelectedContainer?.folderName else { return false }
        return dockManager.apps.contains { $0.appUUID == folderName }
    }

    /// Tap an app to launch it — runApp already brings a running
    /// window to the front instead of relaunching (see
    /// LCAppModel.runApp / bringExistingMultitaskWindowIfNeeded).
    private func launch(_ app: LCAppModel) {
        manager.closePanel()
        Task { try? await app.runApp() }
    }

    // MARK: - Sources page

    // SourcesPanelView: the Sources list, with its own NavigationView
    // (isEmbeddedInSettings: false) because the drawer has none.
    private var sourcesPageContent: some View {
        LCSourcesView(isEmbeddedInSettings: false)
    }
}
