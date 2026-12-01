//
//  LCAppSettingsPage.swift
//  LiveContainerSwiftUI
//
//  The "App Settings" sub-page, in the same card style as the main
//  settings page (see LCSettingsView): rounded cards, one coloured
//  circle icon per row. It gathers the per-app defaults that used to
//  be scattered across the main settings page: notifications,
//  appearance, multi-LiveContainer, multitasking, keep-alive,
//  gestures, the signing app, keychain bridge, power saving, source
//  refresh, and the quiet-switch / frame / signing toggles.
//
//  Note the keep-alive switch here is the GLOBAL switch
//  (LCKeepAliveEnabled). It is labelled "保活（无声音频）": this
//  build's keep-alive loops synthesised silent audio through
//  AVAudioEngine (see TweakLoader/LCKeepAlive.m), with a
//  beginBackgroundTask as fallback. The per-app switch lives in each
//  app's own settings page, as in v2.
//
//  No proxy section: this build has no proxy feature.
//

import Foundation
import SwiftUI
import UserNotifications

struct LCAppSettingsPage: View {
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) var dynamicColors = true
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    @AppStorage("LCFrameShortcutIcons") var frameShortIcon = false
    @AppStorage("LCSwitchAppWithoutAsking") var silentSwitchApp = false
    @AppStorage("LCOpenWebPageWithoutAsking") var silentOpenWebPage = false
    @AppStorage("LCDontSignApp", store: LCUtils.appGroupUserDefault) var dontSignApp = false
    @AppStorage("LCStrictHiding", store: LCUtils.appGroupUserDefault) var strictHiding = false
    // Background keep-alive for guest apps (off by default; the
    // per-app switch lives in each app's own settings page).
    @AppStorage("LCKeepAliveEnabled", store: LCUtils.appGroupUserDefault) var keepAliveEnabled = false
    // Edge-swipe app switching: on by default, mirrored for
    // left-handed use. Up/down gestures are unaffected.
    @AppStorage("LCEdgeSwipeLeftHanded") var leftHandedEdgeSwipe = true
    @AppStorage("LCEdgeSwipeEnabled") var edgeSwipeEnabled = true
    // Horizontal swipe distance that counts as a switch (40-100 pt).
    // Default 80 pt = "low" sensitivity on the gesture page: fewer
    // accidental triggers. Shared with LCMultitaskGestureView.
    @AppStorage("LCEdgeSwipeThreshold") var edgeSwipeThreshold: Double = 80
    // Signing app opened by the top-left button (SideKite by default).
    @AppStorage("LCSigningApp", store: LCUtils.appGroupUserDefault) var signingApp: SigningAppChoice = .sideKite
    // Keychain bridge: guest apps share LiveContainer's keychain group.
    @AppStorage("LCKeychainBridgeEnabled", store: LCUtils.appGroupUserDefault) var keychainBridgeEnabled = true
    // Guest-app notification forwarding (TweakLoader Notification hook).
    @AppStorage("LCForwardGuestNotifications", store: LCUtils.appGroupUserDefault) var forwardGuestNotifications = true
    // Minimised apps are not kept alive while this is on.
    @AppStorage("LCMinimizePowerSaving", store: LCUtils.appGroupUserDefault) var minimizePowerSaving = false
    @AppStorage("LCAutoRefreshSources") var autoRefreshSources = false

    @State private var notificationAuthStatus = ""
    @State private var searchText = ""

    @State private var store: Store = LCUtils.store()

    @EnvironmentObject private var sharedModel: SharedModel

    private func matchesTitle(_ title: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        return title.localizedCaseInsensitiveContains(query)
    }

    private func matchesAny(_ titles: [String]) -> Bool {
        titles.contains { matchesTitle($0) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SettingsSearchField(text: $searchText)

                    notificationsSection
                    appearanceSection
                    multiLCSection
                    multitaskingCard
                    keepAliveCard
                    gesturesSection
                    signingCard
                    keychainCard
                    powerSavingCard
                    autoRefreshCard
                    appBehaviourCard
                    strictHidingCard

                Spacer()
                    .frame(height: 24)
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle("lc.settings.appSettings".loc)
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            refreshNotificationStatus()
        }
    }


    // MARK: - Sections (one short ViewBuilder each, so the
    // type checker never has to solve the whole page at once)

    @ViewBuilder
    private var notificationsSection: some View {
                // MARK: Notifications
                if matchesAny(["lc.settings.notifications".loc,
                               "lc.settings.forwardGuestNotifications".loc]) {
                    SettingsCard {
                        if matchesTitle("lc.settings.notifications".loc) {
                            Button {
                                requestNotificationPermission()
                            } label: {
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "bell.fill", color: .orange)
                                    Text("lc.settings.notifications".loc)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text(notificationAuthStatus)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                            SettingsRowDivider()
                        }
                        if matchesTitle("lc.settings.forwardGuestNotifications".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "bell.badge", color: .blue)
                                Text("lc.settings.forwardGuestNotifications".loc)
                                Spacer()
                                Toggle("", isOn: $forwardGuestNotifications)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.top, 18)
                    SettingsSectionFooter(text: "lc.settings.forwardGuestNotificationsDesc".loc)
                }
    }

    @ViewBuilder
    private var appearanceSection: some View {
                // MARK: Appearance
                if matchesAny(["lc.settings.dynamicColors".loc,
                               "lc.settings.darkModeIcon".loc]) {
                    SettingsSectionHeader(text: "lc.settings.interface".loc)
                    SettingsCard {
                        if matchesTitle("lc.settings.dynamicColors".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "paintpalette", color: .purple)
                                Text("lc.settings.dynamicColors".loc)
                                Spacer()
                                Toggle("", isOn: $dynamicColors)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            if #available(iOS 18.0, *) {
                                SettingsRowDivider()
                            }
                        }
                        if #available(iOS 18.0, *),
                           matchesTitle("lc.settings.darkModeIcon".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "moon.fill", color: .purple)
                                Text("lc.settings.darkModeIcon".loc)
                                Spacer()
                                Toggle("", isOn: $darkModeIcon)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                    SettingsSectionFooter(text: "lc.settings.dynamicColors.desc".loc)
                }
    }

    @ViewBuilder
    private var multiLCSection: some View {
                // MARK: Multi-LiveContainer
                if (store != .Unknown && store != .ADP) || LCUtils.isAppGroupAltStoreLike() {
                    if matchesAny(["lc.settings.multiLC".loc,
                                   "lc.settings.multiLCIsSecond".loc,
                                   "lc.settings.jitlessDiagnose".loc]) {
                        SettingsCard {
                            if sharedModel.multiLCStatus == 2 {
                                // The second LiveContainer has no
                                // JIT-less section on the main page, so
                                // the diagnosis entry lives here, as
                                // it did in the original layout.
                                if matchesTitle("lc.settings.multiLCIsSecond".loc) {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "iphone", color: .blue)
                                        Text("lc.settings.multiLCIsSecond".loc)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    SettingsRowDivider()
                                }
                                if matchesTitle("lc.settings.jitlessDiagnose".loc) {
                                    NavigationLink {
                                        LCJITLessDiagnoseView()
                                    } label: {
                                        HStack(spacing: 12) {
                                            SettingsIcon(systemName: "wrench", color: .gray)
                                            Text("lc.settings.jitlessDiagnose".loc)
                                                .foregroundStyle(.primary)
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                    }
                                }
                            } else if matchesTitle("lc.settings.multiLC".loc) {
                                NavigationLink {
                                    LCMultiLCManagementView()
                                } label: {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "iphone", color: .blue)
                                        Text("lc.settings.multiLC".loc)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                }
                            }
                        }
                        .padding(.top, 18)
                        SettingsSectionFooter(text: "lc.settings.multiLCDesc".loc)
                    }
                }
    }

    @ViewBuilder
    private var multitaskingCard: some View {
                // MARK: Multitasking
                if #available(iOS 16.1, *) {
                    if matchesTitle("lc.appBanner.multitask".loc) {
                        SettingsCard {
                            NavigationLink {
                                LCMultitaskSettingView()
                            } label: {
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "square.stack", color: .purple)
                                    Text("lc.appBanner.multitask".loc)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                        .padding(.top, 18)
                        SettingsSectionFooter(text: "lc.settings.multitaskDesc".loc)
                    }
                }
    }

    @ViewBuilder
    private var keepAliveCard: some View {
                // MARK: Keep-alive
                if matchesTitle("lc.settings.keepAlive".loc) {
                    SettingsCard {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "heart.fill", color: .red)
                            Text("lc.settings.keepAlive".loc)
                            Spacer()
                            Toggle("", isOn: $keepAliveEnabled)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    SettingsSectionFooter(text: "lc.settings.keepAliveDesc".loc)
                }
    }

    @ViewBuilder
    private var gesturesSection: some View {
                // MARK: Gestures
                if matchesAny(["lc.settings.leftHandedGestures".loc,
                               "lc.settings.edgeSwipe".loc,
                               "lc.settings.edgeSwipeSensitivity".loc]) {
                    SettingsSectionHeader(text: "lc.settings.gestures".loc)
                    SettingsCard {
                        if matchesTitle("lc.settings.leftHandedGestures".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "hand.point.up.left", color: .blue)
                                Text("lc.settings.leftHandedGestures".loc)
                                Spacer()
                                Toggle("", isOn: $leftHandedEdgeSwipe)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            SettingsRowDivider()
                        }
                        if matchesTitle("lc.settings.edgeSwipe".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "arrow.left.and.right", color: .blue)
                                Text("lc.settings.edgeSwipe".loc)
                                Spacer()
                                Toggle("", isOn: $edgeSwipeEnabled)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            if edgeSwipeEnabled {
                                SettingsRowDivider()
                            }
                        }
                        if edgeSwipeEnabled
                            && matchesTitle("lc.settings.edgeSwipeSensitivity".loc) {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("lc.settings.edgeSwipeSensitivity".loc)
                                    Spacer()
                                    Text("lc.settings.edgeSwipeSensitivityValue %lld".localizeWithFormat(Int(edgeSwipeThreshold)))
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: $edgeSwipeThreshold, in: 40...100, step: 5) {
                                    Text("lc.settings.edgeSwipeSensitivity".loc)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                        }
                    }
                    SettingsSectionFooter(text: "lc.settings.leftHandedGesturesDesc".loc)
                }
    }

    @ViewBuilder
    private var signingCard: some View {
                // MARK: Signing app
                if matchesTitle("lc.settings.signingApp".loc) {
                    SettingsCard {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "signature", color: .orange)
                            Picker(selection: $signingApp) {
                                ForEach(SigningAppChoice.allCases, id: \.self) { choice in
                                    Text(choice.displayName).tag(choice)
                                }
                            } label: {
                                Text("lc.settings.signingApp".loc)
                            }
                            .pickerStyle(.menu)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                    }
                }
    }

    @ViewBuilder
    private var keychainCard: some View {
                // MARK: Keychain bridge
                if matchesTitle("lc.settings.keychainBridge".loc) {
                    SettingsCard {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "key.fill", color: .yellow)
                            Text("lc.settings.keychainBridge".loc)
                            Spacer()
                            Toggle("", isOn: $keychainBridgeEnabled)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .padding(.top, 18)
                    SettingsSectionFooter(text: "lc.settings.keychainBridgeDesc".loc)
                }
    }

    @ViewBuilder
    private var powerSavingCard: some View {
                // MARK: Minimise power saving
                if matchesTitle("lc.settings.minimizePowerSaving".loc) {
                    SettingsCard {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "leaf.fill", color: .green)
                            Text("lc.settings.minimizePowerSaving".loc)
                            Spacer()
                            Toggle("", isOn: $minimizePowerSaving)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .padding(.top, 18)
                    SettingsSectionFooter(text: "lc.settings.minimizePowerSavingDesc".loc)
                }
    }

    @ViewBuilder
    private var autoRefreshCard: some View {
                // MARK: Auto-refresh sources
                if matchesTitle("lc.settings.autoRefreshSources".loc) {
                    SettingsCard {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "arrow.clockwise", color: .blue)
                            Text("lc.settings.autoRefreshSources".loc)
                            Spacer()
                            Toggle("", isOn: $autoRefreshSources)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .padding(.top, 18)
                    SettingsSectionFooter(text: "lc.settings.autoRefreshSourcesDesc".loc)
                }
    }

    @ViewBuilder
    private var appBehaviourCard: some View {
                // MARK: App behaviour
                if matchesAny(["lc.settings.FrameIcon".loc,
                               "lc.settings.silentSwitchApp".loc,
                               "lc.settings.silentOpenWebPage".loc,
                               "lc.settings.dontSign".loc,
                               "lc.settings.clearNotifications".loc]) {
                    SettingsCard {
                        if matchesTitle("lc.settings.FrameIcon".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "plus.square", color: .green)
                                Text("lc.settings.FrameIcon".loc)
                                Spacer()
                                Toggle("", isOn: $frameShortIcon)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            SettingsRowDivider()
                        }
                        if matchesTitle("lc.settings.silentSwitchApp".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "eye.slash", color: .gray)
                                Text("lc.settings.silentSwitchApp".loc)
                                Spacer()
                                Toggle("", isOn: $silentSwitchApp)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            SettingsRowDivider()
                        }
                        if matchesTitle("lc.settings.silentOpenWebPage".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "globe", color: .teal)
                                Text("lc.settings.silentOpenWebPage".loc)
                                Spacer()
                                Toggle("", isOn: $silentOpenWebPage)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            SettingsRowDivider()
                        }
                        if matchesTitle("lc.settings.dontSign".loc) {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "signature", color: .orange)
                                Text("lc.settings.dontSign".loc)
                                Spacer()
                                Toggle("", isOn: $dontSignApp)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            SettingsRowDivider()
                        }
                        if matchesTitle("lc.settings.clearNotifications".loc) {
                            Button {
                                clearNotifications()
                            } label: {
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "bell.slash", color: .red)
                                    Text("lc.settings.clearNotifications".loc)
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                            }
                        }
                    }
                    .padding(.top, 18)
                    if matchesTitle("lc.settings.FrameIcon".loc) {
                        SettingsSectionFooter(text: "lc.settings.FrameIconDesc".loc)
                    }
                }
    }

    @ViewBuilder
    private var strictHidingCard: some View {
                // Hidden apps: strict hiding (only when unlocked, as before).
                if sharedModel.isHiddenAppUnlocked
                    && matchesTitle("lc.settings.strictHiding".loc) {
                    SettingsCard {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "eye.slash.fill", color: .gray)
                            Text("lc.settings.strictHiding".loc)
                            Spacer()
                            Toggle("", isOn: $strictHiding)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .padding(.top, 18)
                    SettingsSectionFooter(text: "lc.settings.strictHidingDesc".loc)
                }
    }

    func refreshNotificationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let key: String
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                key = "lc.settings.notificationStatusAuthorized"
            case .denied:
                key = "lc.settings.notificationStatusDenied"
            default:
                key = "lc.settings.notificationStatusNotDetermined"
            }
            DispatchQueue.main.async {
                notificationAuthStatus = key.loc
            }
        }
    }

    func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            refreshNotificationStatus()
        }
    }

    func clearNotifications() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.removeAllDeliveredNotifications()
        notificationCenter.removeAllPendingNotificationRequests()
        if #available(iOS 16.0, *) {
            notificationCenter.setBadgeCount(0)
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
    }
}
