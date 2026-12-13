//
//  LCAppSwitcherView.swift
//  LiveContainerSwiftUI
//
//  v28: system-style card switcher for the Dock-edge gesture.
//  The original taskbar remains available in Settings; this overlay
//  is only the alternate presentation of the same running windows.
//
//  Interaction (mirrors the iOS app switcher):
//  - most recent app is centred, older apps peek from the left
//  - swipe horizontally to browse, tap a card to enter that app
//  - swipe a card up to close that guest app
//  - tap blank space to minimise everything and return to the
//    LiveContainer home / desktop
//
//  Card pictures cannot be captured reliably from the host: a guest
//  window is a remote FBScene projection and host-side hierarchy
//  drawing produces a black image. Each guest process therefore
//  captures its own window when asked (see LCEdgeGestureFunnel.m)
//  and writes a JPEG into the App Group cache. The overlay opens
//  immediately with the cached picture / app-icon placeholder and
//  swaps in the fresh capture when it arrives.
//

import UIKit

@available(iOS 16.0, *)
final class LCAppSwitcherManager: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {

    static let shared = LCAppSwitcherManager()

    /// Darwin notifications shared with the guest-process funnel.
    /// The request is a broadcast: every running guest captures its
    /// own window and writes <dataUUID>.jpg; the host reads the
    /// files for the windows it is showing.
    private static let snapshotRequestNotification =
        "com.kdt.livecontainer.switcher.snapshot.request"
    private static let snapshotDoneNotification =
        "com.kdt.livecontainer.switcher.snapshot.done"

    private struct Card {
        let app: DockAppModel
        let container: UIView
        let imageView: UIImageView
        let placeholder: UIView
        var loadedSnapshotDate: Date?
    }

    enum Style {
        case cards
        case stage
    }

    private var style: Style = .cards
    private var overlay: UIView?
    private var scrollView: UIScrollView?
    private var cards: [Card] = []
    private var currentUUID: String?
    /// Stage Manager mode: the app shown as the large centre card.
    private var selectedUUID: String?
    private var snapshotCache: [String: UIImage] = [:]
    private var requestGeneration = 0
    private var isDismissing = false

    var isVisible: Bool { overlay != nil }

    private override init() {
        super.init()
        // Guest captures land asynchronously; reload whichever card
        // files changed when a guest reports completion.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            Unmanaged.passUnretained(self).toOpaque(),
            { _, observer, _, _, _ in
                guard let observer else { return }
                let manager = Unmanaged<LCAppSwitcherManager>
                    .fromOpaque(observer).takeUnretainedValue()
                DispatchQueue.main.async { manager.reloadSnapshots() }
            },
            Self.snapshotDoneNotification as CFString,
            nil,
            .deliverImmediately)
    }

    // MARK: - Presentation

    /// Shows the card switcher. Returns false when there is no
    /// running guest window to show.
    @discardableResult
    func present(currentUUID: String?, style: Style = .cards) -> Bool {
        guard overlay == nil, !isDismissing else { return true }
        let dock = MultitaskDockManager.shared
        guard !dock.apps.isEmpty else { return false }
        guard let window = keyWindow() else { return false }

        self.currentUUID = currentUUID
        self.selectedUUID = currentUUID
        self.style = style
        // Cards lay out oldest-to-newest (current on the right);
        // Stage Manager reads most-recent-first down the side rail.
        let ordered = style == .stage
            ? Array(orderedApps(currentUUID: currentUUID).reversed())
            : orderedApps(currentUUID: currentUUID)

        let overlay = UIView(frame: window.bounds)
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.backgroundColor = .clear

        let blur = UIVisualEffectView(
            effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
        blur.frame = overlay.bounds
        blur.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.addSubview(blur)

        let dim = UIView(frame: overlay.bounds)
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.28)
        overlay.addSubview(dim)

        let scrollView = UIScrollView(frame: overlay.bounds)
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceHorizontal = style == .cards
        scrollView.alwaysBounceVertical = style == .stage
        scrollView.decelerationRate = .normal
        scrollView.delegate = self
        overlay.addSubview(scrollView)

        let blankTap = UITapGestureRecognizer(
            target: self, action: #selector(blankAreaTapped(_:)))
        blankTap.delegate = self
        overlay.addGestureRecognizer(blankTap)

        self.overlay = overlay
        self.scrollView = scrollView
        cards = ordered.map { makeCard(for: $0, in: scrollView) }
        layoutCards()
        reloadSnapshots()

        window.addSubview(overlay)
        window.bringSubviewToFront(overlay)

        // Cards start centred on the most recent app (rightmost),
        // with the previous app peeking in from the left, like iOS.
        // Stage Manager starts at the top.
        if style == .cards, let last = cards.last {
            scrollView.contentOffset = offsetToCenter(last.container)
        }
        updateCardAppearance()

        overlay.alpha = 0
        scrollView.transform = CGAffineTransform(scaleX: 1.07, y: 1.07)
            .translatedBy(x: 0, y: 18)
        UIView.animate(withDuration: 0.34, delay: 0,
                       usingSpringWithDamping: 0.86,
                       initialSpringVelocity: 0.4,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            overlay.alpha = 1
            scrollView.transform = .identity
        }

        requestFreshSnapshots()
        return true
    }

    func dismiss(animated: Bool = true, completion: (() -> Void)? = nil) {
        guard let overlay, let scrollView else {
            completion?()
            return
        }
        guard !isDismissing else { return }
        isDismissing = true
        requestGeneration += 1

        let finish = { [weak self] in
            overlay.removeFromSuperview()
            self?.overlay = nil
            self?.scrollView = nil
            self?.cards = []
            self?.currentUUID = nil
            self?.isDismissing = false
            completion?()
        }

        guard animated else {
            finish()
            return
        }
        UIView.animate(withDuration: 0.24, delay: 0,
                       options: [.curveEaseIn, .allowUserInteraction],
                       animations: {
            overlay.alpha = 0
            scrollView.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
                .translatedBy(x: 0, y: 10)
        }, completion: { _ in finish() })
    }

    // MARK: - Ordering

    /// Most-recent-first order: visible windows by z-order, then
    /// minimised windows in reverse launch order. The overlay lays
    /// cards out oldest-to-newest so the current app ends up on the
    /// right with older apps peeking from the left.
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
        return Array(recentFirst.reversed())
    }

    // MARK: - Cards

    private func makeCard(for app: DockAppModel, in scrollView: UIScrollView) -> Card {
        let container = UIView()
        container.backgroundColor = .clear

        let header = UIView()
        header.backgroundColor = .clear
        container.addSubview(header)

        let iconView = UIImageView()
        iconView.contentMode = .scaleAspectFit
        iconView.layer.cornerRadius = 7
        iconView.layer.masksToBounds = true
        header.addSubview(iconView)

        let nameLabel = UILabel()
        nameLabel.text = app.appName
        nameLabel.textColor = .white
        nameLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        nameLabel.lineBreakMode = .byTruncatingTail
        header.addSubview(nameLabel)

        let shadowView = UIView()
        shadowView.backgroundColor = .clear
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.42
        shadowView.layer.shadowRadius = 22
        shadowView.layer.shadowOffset = CGSize(width: 0, height: 10)
        container.addSubview(shadowView)

        let cardView = UIView()
        cardView.backgroundColor = UIColor(white: 0.10, alpha: 1)
        cardView.layer.cornerRadius = 30
        cardView.layer.masksToBounds = true
        cardView.layer.borderWidth = 0.5
        cardView.layer.borderColor = UIColor.white.withAlphaComponent(0.16).cgColor
        shadowView.addSubview(cardView)

        let imageView = UIImageView()
        // Fit, never fill: the whole guest window stays visible.
        // Card frames use the screen aspect below, so a full-screen
        // snapshot fills the card with no letterbox bars; a smaller
        // windowed snapshot letterboxes instead of being cropped.
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = UIColor(white: 0.08, alpha: 1)
        imageView.clipsToBounds = true
        imageView.backgroundColor = UIColor(white: 0.10, alpha: 1)
        cardView.addSubview(imageView)

        let placeholder = UIView()
        placeholder.backgroundColor = UIColor(white: 0.13, alpha: 1)
        cardView.addSubview(placeholder)

        let placeholderIcon = UIImageView()
        placeholderIcon.contentMode = .scaleAspectFit
        placeholderIcon.layer.cornerRadius = 18
        placeholderIcon.layer.masksToBounds = true
        placeholder.addSubview(placeholderIcon)

        let placeholderName = UILabel()
        placeholderName.text = app.appName
        placeholderName.textColor = UIColor.white.withAlphaComponent(0.82)
        placeholderName.font = .systemFont(ofSize: 17, weight: .semibold)
        placeholderName.textAlignment = .center
        placeholder.addSubview(placeholderName)

        // Frames are assigned in layoutCards; keep references by tag
        // so the Card struct stays small.
        header.tag = 1
        iconView.tag = 2
        nameLabel.tag = 3
        shadowView.tag = 4
        cardView.tag = 5
        imageView.tag = 6
        placeholder.tag = 7
        placeholderIcon.tag = 8
        placeholderName.tag = 9
        container.accessibilityLabel = app.appName

        let icon = loadIcon(for: app)
        iconView.image = icon
        placeholderIcon.image = icon

        if let cached = snapshotCache[app.appUUID] {
            imageView.image = cached
            placeholder.isHidden = true
        }

        let tap = UITapGestureRecognizer(
            target: self, action: #selector(cardTapped(_:)))
        container.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(
            target: self, action: #selector(cardPanned(_:)))
        pan.delegate = self
        container.addGestureRecognizer(pan)

        scrollView.addSubview(container)
        return Card(app: app, container: container,
                    imageView: imageView, placeholder: placeholder,
                    loadedSnapshotDate: nil)
    }

    private func loadIcon(for app: DockAppModel) -> UIImage? {
        if let appInfo = app.appInfo {
            return appInfo.iconIsDarkIcon(false)
        }
        return AppInfoProvider.shared
            .findAppInfo(appName: app.appName, dataUUID: app.appUUID)?
            .iconIsDarkIcon(false)
    }

    /// Guest snapshots are full-screen windows, so cards use the
    /// screen's own aspect ratio. The old fixed heights (rail
    /// 64x92, centre x1.78) were much wider than the snapshot and
    /// aspect-fill cropped the sides of every small window.
    private var snapshotAspect: CGFloat {
        guard let overlay, overlay.bounds.height > 0 else { return 0.46 }
        return overlay.bounds.width / overlay.bounds.height
    }

    private var cardWidth: CGFloat {
        guard let overlay else { return 300 }
        if style == .stage {
            // Large centre window; the side rail uses its own size
            // in layoutCards.
            return max(220, overlay.bounds.width - 112)
        }
        return min(overlay.bounds.width * 0.72, 340)
    }

    private var cardHeight: CGFloat {
        cardWidth / snapshotAspect
    }

    /// Native-style stack: cards overlap, so the stride is
    /// smaller than the card and one flick travels several apps
    /// instead of paging one screen at a time (Zoe, v32).
    private var cardStride: CGFloat { cardWidth * 0.84 }
    private let cardSpacing: CGFloat = 18
    private var headerHeight: CGFloat { 40 }

    private func layoutCards() {
        guard let overlay, let scrollView else { return }
        let width = cardWidth
        let height = cardHeight
        let top = overlay.safeAreaInsets.top + 46

        if style == .stage {
            // iPad Stage Manager, adapted to iPhone portrait: the
            // selected app is the large window on the right, the
            // other recent apps stack down a rail on the left.
            // Tapping a rail card swaps it into the centre; tapping
            // the centre card enters that app.
            let mainIndex = cards.firstIndex(where: { $0.app.appUUID == selectedUUID }) ?? 0
            let railWidth: CGFloat = 64
            let railHeight = railWidth / snapshotAspect
            let railSpacing: CGFloat = 16
            var railY = top + 28
            var contentBottom = top + 28 + headerHeight + height
            for (index, card) in cards.enumerated() {
                if index == mainIndex {
                    card.container.frame = CGRect(
                        x: railWidth + 32, y: top + 28,
                        width: width, height: headerHeight + height)
                    layoutCardInternals(card, width: width, height: height,
                                        headerHeight: headerHeight)
                    card.container.alpha = 1
                } else {
                    card.container.frame = CGRect(
                        x: 16, y: railY,
                        width: railWidth, height: railHeight)
                    layoutCardInternals(card, width: railWidth, height: railHeight,
                                        headerHeight: 0)
                    card.container.alpha = 0.92
                    railY += railHeight + railSpacing
                    contentBottom = max(contentBottom, railY)
                }
                card.container.transform = .identity
            }
            scrollView.contentSize = CGSize(
                width: overlay.bounds.width,
                height: max(overlay.bounds.height, contentBottom + 40))
            return
        }

        let sideInset = max(0, (overlay.bounds.width - width) / 2)
        for (index, card) in cards.enumerated() {
            let x = sideInset + CGFloat(index) * cardStride
            card.container.frame = CGRect(
                x: x, y: top, width: width, height: headerHeight + height)
            layoutCardInternals(card, width: width, height: height)
        }
        let contentWidth = sideInset * 2 + width
            + CGFloat(max(0, cards.count - 1)) * cardStride
        scrollView.contentSize = CGSize(
            width: max(contentWidth, overlay.bounds.width),
            height: overlay.bounds.height)
    }

    private func layoutCardInternals(_ card: Card, width: CGFloat, height: CGFloat,
                                     headerHeight: CGFloat = 40) {
        let container = card.container
        guard let header = container.viewWithTag(1),
              let icon = container.viewWithTag(2),
              let name = container.viewWithTag(3),
              let shadow = container.viewWithTag(4),
              let cardView = container.viewWithTag(5),
              let image = container.viewWithTag(6),
              let placeholder = container.viewWithTag(7),
              let placeholderIcon = container.viewWithTag(8),
              let placeholderName = container.viewWithTag(9) else { return }

        header.isHidden = headerHeight <= 0
        header.frame = CGRect(x: 2, y: 0, width: width - 4, height: headerHeight)
        icon.frame = CGRect(x: 0, y: 5, width: 30, height: 30)
        name.frame = CGRect(x: 40, y: 5, width: max(0, width - 44), height: 30)

        shadow.frame = CGRect(x: 0, y: headerHeight, width: width, height: height)
        let cornerRadius: CGFloat = width < 110 ? 16 : 30
        cardView.layer.cornerRadius = cornerRadius
        shadow.layer.shadowPath = UIBezierPath(
            roundedRect: shadow.bounds, cornerRadius: cornerRadius).cgPath
        cardView.frame = shadow.bounds
        image.frame = cardView.bounds
        placeholder.frame = cardView.bounds
        let placeholderIconSize = min(84, width * 0.52)
        placeholderIcon.frame = CGRect(
            x: (width - placeholderIconSize) / 2,
            y: height * 0.36,
            width: placeholderIconSize, height: placeholderIconSize)
        placeholderName.isHidden = width < 110
        placeholderName.frame = CGRect(
            x: 16, y: height * 0.36 + placeholderIconSize + 12,
            width: max(0, width - 32), height: 24)
    }

    private func offsetToCenter(_ container: UIView) -> CGPoint {
        guard let overlay, let scrollView else { return .zero }
        let maxX = max(0, scrollView.contentSize.width - overlay.bounds.width)
        let x = container.frame.midX - overlay.bounds.width / 2
        return CGPoint(x: min(max(0, x), maxX), y: 0)
    }

    private func updateCardAppearance() {
        guard style == .cards else { return }
        guard let overlay, let scrollView else { return }
        let centreX = scrollView.contentOffset.x + overlay.bounds.width / 2
        for card in cards {
            let signed = card.container.frame.midX - centreX
            let distance = abs(signed)
            let progress = min(1, distance / max(1, cardStride))
            let scale = 1 - progress * 0.07
            // Pull side cards a little further behind the centre
            // one, and keep the centre card on top of the stack.
            let pull = -signed * 0.10 * progress
            card.container.transform = CGAffineTransform(translationX: pull, y: progress * 10)
                .scaledBy(x: scale, y: scale)
            card.container.alpha = 1 - progress * 0.22
            card.container.layer.zPosition = 100 - progress * 10
            card.container.viewWithTag(1)?.alpha = max(0, 1 - progress * 1.6)
        }
    }

    // MARK: - Scroll snapping

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCardAppearance()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard style == .cards, let overlay, !cards.isEmpty else { return }
        let proposedCentre = targetContentOffset.pointee.x + overlay.bounds.width / 2
        guard let nearest = cards.min(by: {
            abs($0.container.frame.midX - proposedCentre)
                < abs($1.container.frame.midX - proposedCentre)
        }) else { return }
        targetContentOffset.pointee = offsetToCenter(nearest.container)
    }

    // MARK: - Actions

    @objc private func cardTapped(_ gesture: UITapGestureRecognizer) {
        guard let container = gesture.view,
              let card = cards.first(where: { $0.container === container }) else { return }
        // Stage Manager: a rail tap swaps that app into the centre;
        // tapping the centre card enters it.
        if style == .stage, card.app.appUUID != selectedUUID {
            selectedUUID = card.app.appUUID
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIView.animate(withDuration: 0.38, delay: 0,
                           usingSpringWithDamping: 0.86,
                           initialSpringVelocity: 0.35,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                self.layoutCards()
            }
            return
        }
        select(card.app)
    }

    @objc private func blankAreaTapped(_ gesture: UITapGestureRecognizer) {
        guard let overlay else { return }
        let point = gesture.location(in: overlay)
        // Taps on a card belong to that card, not to the desktop.
        for card in cards {
            let frame = card.container.convert(card.container.bounds, to: overlay)
            if frame.contains(point) { return }
        }
        showDesktop()
    }

    @objc private func cardPanned(_ gesture: UIPanGestureRecognizer) {
        guard let container = gesture.view,
              let index = cards.firstIndex(where: { $0.container === container }) else { return }
        let card = cards[index]
        let translation = gesture.translation(in: container)

        switch gesture.state {
        case .began:
            // Lock the scroll view the moment a card drag begins:
            // letting both move is the "ghost swipe" Zoe saw —
            // the whole page bounces while the card also travels.
            scrollView?.isScrollEnabled = false
        case .changed:
            let dy = min(0, translation.y)
            container.transform = CGAffineTransform(translationX: 0, y: dy)
            container.alpha = max(0.15, 1 + dy / 420)
        case .ended, .cancelled, .failed:
            scrollView?.isScrollEnabled = true
            let velocity = gesture.velocity(in: container)
            if translation.y < -110 || velocity.y < -650 {
                close(card)
            } else {
                UIView.animate(withDuration: 0.28, delay: 0,
                               usingSpringWithDamping: 0.82,
                               initialSpringVelocity: 0.3,
                               options: [.curveEaseOut, .allowUserInteraction]) {
                    container.transform = .identity
                    container.alpha = 1
                } completion: { [weak self] _ in
                    self?.updateCardAppearance()
                }
            }
        default:
            break
        }
    }

    /// The card pan only claims clearly vertical drags; horizontal
    /// browsing stays with the scroll view.
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        guard abs(velocity.y) > abs(velocity.x) * 1.15 && velocity.y < 0 else {
            return false
        }
        // In Stage Manager only the centre card can be flicked up
        // to close; rail drags scroll the rail.
        if style == .stage {
            guard let card = cards.first(where: { $0.container === view }),
                  card.app.appUUID == selectedUUID else { return false }
            return velocity.y < -500
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // A card drag and the scroll view must never run together
        // (ghost swipe); taps may coexist with either.
        if gestureRecognizer is UIPanGestureRecognizer,
           otherGestureRecognizer is UIPanGestureRecognizer {
            return false
        }
        return true
    }

    private func select(_ app: DockAppModel) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let uuid = app.appUUID
        let wasCurrent = uuid == currentUUID
        dismiss {
            LCEdgeGestureManager.shared.noteSwitcherSelected(uuid: uuid)
            if !wasCurrent {
                _ = MultitaskDockManager.shared.bringMultitaskViewToFront(uuid: uuid)
            }
        }
    }

    private func showDesktop() {
        let uuid = currentUUID
        dismiss {
            LCEdgeGestureManager.shared.showDesktopFromSwitcher(currentUUID: uuid)
        }
    }

    private func close(_ card: Card) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let app = card.app
        snapshotCache.removeValue(forKey: app.appUUID)
        if let url = snapshotURL(for: app.appUUID) {
            try? FileManager.default.removeItem(at: url)
        }
        LCEdgeGestureManager.shared.noteSwitcherClosed(uuid: app.appUUID)
        MultitaskDockManager.shared.closeWindow(app: app)

        UIView.animate(withDuration: 0.28, delay: 0,
                       options: [.curveEaseIn, .allowUserInteraction],
                       animations: {
            card.container.transform = CGAffineTransform(
                translationX: 0, y: -self.cardHeight * 0.82)
            card.container.alpha = 0
        }, completion: { [weak self] _ in
            guard let self else { return }
            card.container.removeFromSuperview()
            self.cards.removeAll { $0.app.appUUID == app.appUUID }
            if self.style == .stage {
                self.selectedUUID = self.cards.first?.app.appUUID
            }
            if self.cards.isEmpty {
                self.dismiss()
                return
            }
            UIView.animate(withDuration: 0.3, delay: 0,
                           usingSpringWithDamping: 0.86,
                           initialSpringVelocity: 0.3,
                           options: [.curveEaseOut, .allowUserInteraction]) {
                self.layoutCards()
                if self.style == .cards, let nearest = self.nearestCard() {
                    self.scrollView?.contentOffset = self.offsetToCenter(nearest.container)
                }
            } completion: { _ in
                self.updateCardAppearance()
            }
        })
    }

    private func nearestCard() -> Card? {
        guard let overlay, let scrollView else { return cards.last }
        let centreX = scrollView.contentOffset.x + overlay.bounds.width / 2
        return cards.min(by: {
            abs($0.container.frame.midX - centreX)
                < abs($1.container.frame.midX - centreX)
        })
    }

    // MARK: - Snapshots

    private func snapshotDirectory() -> URL? {
        guard let group = LCSharedUtils.appGroupPath() else { return nil }
        return group
            .appendingPathComponent("LiveContainer", isDirectory: true)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Caches", isDirectory: true)
            .appendingPathComponent("SwitcherSnapshots", isDirectory: true)
    }

    private func snapshotURL(for uuid: String) -> URL? {
        let safe = uuid.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !safe.isEmpty else { return nil }
        return snapshotDirectory()?.appendingPathComponent("\(safe).jpg")
    }

    private func requestFreshSnapshots() {
        requestGeneration += 1
        let generation = requestGeneration
        if let directory = snapshotDirectory() {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
        }
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.snapshotRequestNotification as CFString),
            nil, nil, true)
        // Darwin delivery is normally prompt; these retries cover a
        // guest that writes its file just after the done notice.
        for delay in [0.18, 0.45, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.requestGeneration == generation,
                      self.overlay != nil else { return }
                self.reloadSnapshots()
            }
        }
    }

    private func reloadSnapshots() {
        guard overlay != nil else { return }
        for index in cards.indices {
            let uuid = cards[index].app.appUUID
            guard let url = snapshotURL(for: uuid),
                  let attributes = try? FileManager.default
                    .attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date else { continue }
            if let loaded = cards[index].loadedSnapshotDate, loaded >= modified {
                continue
            }
            guard let image = UIImage(contentsOfFile: url.path) else { continue }
            cards[index].loadedSnapshotDate = modified
            snapshotCache[uuid] = image
            cards[index].imageView.image = image
            cards[index].placeholder.isHidden = true
        }
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first
    }
}
