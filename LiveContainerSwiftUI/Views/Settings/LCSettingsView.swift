//
//  LCSettingsView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//
//  Settings page in the enhanced build's style: a large title, a
//  "search settings" field on top, and rounded cards whose rows each
//  carry a white SF Symbol on a coloured circle. No proxy section:
//  this build has no proxy feature, so there is deliberately no
//  "proxy settings" row anywhere on this page (or the app settings
//  sub-page). There is also no "refresh certificate" row: importing a
//  certificate from the store is only offered while no certificate
//  is installed yet.
//
//  The per-app defaults (appearance, keep-alive, gestures, signing
//  app, keychain bridge, power saving, ...) live in the "App
//  Settings" sub-page (LCAppSettingsPage); the backup/restore rows
//  (settings backup plus app backup) live in Data Management
//  (LCDataManagementView). Everything else from the original page is
//  kept: certificate import/remove, JIT-less diagnosis, JIT, the
//  32-bit emulator picker, Sources/Modules, storage/data management,
//  About, and the developer section behind the 5-tap version label.
//

import Foundation
import SwiftUI

enum JITEnablerType : Int, CaseIterable, Identifiable {
    var id: Int { rawValue }
    case SideJITServer = 0
    case StikJIT = 1
    case JITStreamerEBLegacy = 2
    case StikJITLC = 3
    case SideStore = 4
    case StosDebug = 5
    case StosDebugLC = 6
    
    var displayName: String {
        switch self {
        case .StikJIT: "StikDebug"
        case .StikJITLC: "StikDebug (Another LiveContainer/Multitask)"
        case .StosDebug: "StosDebug"
        case .StosDebugLC: "StosDebug (Another LiveContainer/Multitask)"
        case .SideJITServer: "SideJITServer/JITStreamer 2.0"
        case .SideStore: "SideStore"
        case .JITStreamerEBLegacy: "JitStreamer-EB (Relaunch)"
        }
    }
}

// MARK: - Shared card-style UI (also used by LCAppSettingsPage)

/// A white SF Symbol on a coloured circle, ~28pt, as in the enhanced
/// build's settings pages.
struct SettingsIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: 28, height: 28)
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

/// One rounded white card holding a vertical stack of rows.
struct SettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(Color(UIColor.systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }
}

/// Divider between two rows of a card, inset past the row icon.
struct SettingsRowDivider: View {
    var body: some View {
        Divider().padding(.leading, 54)
    }
}

/// Small grey section header, aligned with the card contents.
struct SettingsSectionHeader: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 18)
            .padding(.bottom, 6)
    }
}

/// Small grey explanatory text under a card.
struct SettingsSectionFooter: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 6)
    }
}

/// The "search settings" pill used at the top of both settings pages.
struct SettingsSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("lc.settings.searchSettings".loc, text: $text)
                .autocorrectionDisabled(true)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(UIColor.systemGray5))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

struct LCSettingsView: View {
    @State var errorShow = false
    @State var errorInfo = ""
    @State var successShow = false
    @State var successInfo = ""

    @State private var certificateDataFound = false
    
    @StateObject private var certificateImportAlert = YesNoHelper()
    @StateObject private var certificateImportFromBuiltInSideStoreAlert = YesNoHelper()
    @StateObject private var certificateRemoveAlert = YesNoHelper()
    // Own confirmation for 清除 SideStore: nukeSideStore() used to share
    // certificateRemoveAlert (title "删除证书"), so tapping it popped a
    // certificate dialog. This helper has its own title/message.
    @StateObject private var nukeSideStoreAlert = YesNoHelper()
    @StateObject private var certificateImportFileAlert = AlertHelper<URL>()
    @StateObject private var certificateImportPasswordAlert = InputHelper()
    
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) var JITEnabler: JITEnablerType = .SideJITServer
    @AppStorage("LCSideJITServerAddress", store: LCUtils.appGroupUserDefault) var sideJITServerAddress : String = ""
    @AppStorage("LCDeviceUDID", store: LCUtils.appGroupUserDefault) var deviceUDID: String = ""
    @AppStorage("LCSelected32BitEmulator", store: LCUtils.appGroupUserDefault) var selected32BitEmulator : String = ""
    
    @State var store : Store = .Unknown
    
    @AppStorage("LCLoadTweaksToSelf") var injectToLCItelf = false
    @AppStorage("LCIgnoreJITOnLaunch") var ignoreJITOnLaunch = false
    @AppStorage("LCKeepSelectedWhenQuit") var keepSelectedWhenQuit = false
    @AppStorage("LCWaitForDebugger") var waitForDebugger = false
    @AppStorage("LCSharePrivateDataWithLiveProcess") var sharePrivateDataWithLiveProcess = false
    // NOTE: BKNoWatchdogs was removed (fake-switch audit): no watchdog
    // termination code exists in this codebase to gate.
    
    @EnvironmentObject private var sharedModel : SharedModel
    
    @State private var isViewAppeared = false
    // Pushes the Sources page for a "source" deep link (Sources has no tab
    // any more, so the link lands on Settings first).
    @State private var showSourcesPage = false
    // Number shown next to the Modules row; same definition as the Modules
    // page (entries in the tweak folder without the ".disabled" suffix).
    @State private var enabledTweakCount = 0

    @State private var searchText = ""
    
    let storeName = LCUtils.getStoreName()
    
    init() {
        _certificateDataFound = State(initialValue: LCSharedUtils.certificatePassword() != nil)
        _store = State(initialValue: LCUtils.store())
    }

    // The search filters rows by their (localised) title, case
    // insensitive; an empty search shows everything.
    private func matchesTitle(_ title: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        return title.localizedCaseInsensitiveContains(query)
    }

    private func matchesAny(_ titles: [String]) -> Bool {
        titles.contains { matchesTitle($0) }
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 0) {
                    SettingsSearchField(text: $searchText)

                    jitLessSection
                    jitSection
                    emulatorCard
                    appSettingsCard
                    sourcesModulesCard
                    storageDataCard
                    aboutSection
                    versionLabel
                    developerSection

                    Spacer()
                        .frame(height: 24)
                }
                .frame(maxWidth: .infinity)
            }
            .background(Color(UIColor.systemGroupedBackground))
            .navigationTitle("lc.tabView.settings".loc)
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                // v23: no bottom tab bar any more — this circular "<"
                // returns to the Apps page. Same look as the App
                // Settings sub-page's back button (white circle,
                // black chevron, no text).
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        sharedModel.selectedTab = .apps
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color(UIColor.systemBackground)))
                            .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 1)
                    }
                    .accessibilityLabel("lc.tabView.apps".loc)
                }
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .alert("lc.common.error".loc, isPresented: $errorShow) {
        } message: {
            Text(errorInfo)
        }
        .alert("lc.common.success".loc, isPresented: $successShow) {
        } message: {
            Text(successInfo)
        }
        .alert("lc.settings.importCertificate".loc, isPresented: $certificateImportAlert.show) {
            Button {
                certificateImportAlert.close(result: true)
            } label: {
                Text("lc.common.ok".loc)
            }

            Button("lc.common.cancel".loc, role: .cancel) {
                certificateImportAlert.close(result: false)
            }
        } message: {
            Text("lc.settings.importCertificateDesc".loc)
        }
        .alert("lc.settings.removeCertificate".loc, isPresented: $certificateRemoveAlert.show) {
            Button(role: .destructive) {
                certificateRemoveAlert.close(result: true)
            } label: {
                Text("lc.common.ok".loc)
            }

            Button("lc.common.cancel".loc, role: .cancel) {
                certificateRemoveAlert.close(result: false)
            }
        } message: {
            Text("lc.settings.removeCertificateDesc".loc)
        }
        .alert("lc.settings.dev.nukeSideStoreConfirm".loc, isPresented: $nukeSideStoreAlert.show) {
            Button(role: .destructive) {
                nukeSideStoreAlert.close(result: true)
            } label: {
                Text("lc.common.ok".loc)
            }

            Button("lc.common.cancel".loc, role: .cancel) {
                nukeSideStoreAlert.close(result: false)
            }
        } message: {
            Text("lc.settings.dev.nukeSideStoreDesc".loc)
        }
        .alert("lc.settings.importCertFromBuiltinSideStore".loc, isPresented: $certificateImportFromBuiltInSideStoreAlert.show) {
            Button {
                certificateImportFromBuiltInSideStoreAlert.close(result: true)
            } label: {
                Text("lc.common.ok".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                certificateImportFromBuiltInSideStoreAlert.close(result: false)
            }
        } message: {
            Text("lc.settings.importCertFromBuiltinSideStoreDesc".loc)
        }
        .betterFileImporter(isPresented: $certificateImportFileAlert.show, types: [.p12], multiple: false, callback: { fileUrls in
            certificateImportFileAlert.close(result: fileUrls[0])
        }, onDismiss: {
            certificateImportFileAlert.close(result: nil)
        })
        .textFieldAlert(
            isPresented: $certificateImportPasswordAlert.show,
            title: "lc.settings.importCertificateInputPassword".loc,
            text: $certificateImportPasswordAlert.initVal,
            placeholder: "",
            action: { newText in
                certificateImportPasswordAlert.close(result: newText)
            },
            actionCancel: {_ in
                certificateImportPasswordAlert.close(result: nil)
                certificateImportPasswordAlert.show = false
            }
        )
        .onAppear() {
            refreshEnabledTweakCount()
            if !isViewAppeared {
                guard sharedModel.selectedTab == .settings, let link = sharedModel.deepLink else { return }
                // A "source" link is left in place: LCSourcesView consumes it
                // once the Sources row below pushes it.
                if link.host != "source" {
                    sharedModel.deepLink = nil
                }
                handleURL(url: link)
                isViewAppeared = true
            }
        }
        .onChange(of: sharedModel.deepLink) { link in
            guard sharedModel.selectedTab == .settings, let link else { return }
            if link.host != "source" {
                sharedModel.deepLink = nil
            }
            handleURL(url: link)
        }
    }


    // MARK: - Sections (one short ViewBuilder each, so the
    // type checker never has to solve the whole page at once)

    @ViewBuilder
    private var jitLessSection: some View {
                    // MARK: JIT-less mode
                    // No "refresh certificate" row here on purpose.
                    if sharedModel.multiLCStatus != 2
                        && matchesAny(["lc.settings.removeCertificate".loc,
                                       "lc.settings.importCertificate".loc,
                                       "lc.settings.jitlessDiagnose".loc]) {
                        SettingsSectionHeader(text: "lc.settings.jitLess".loc)
                        SettingsCard {
                            if !certificateDataFound {
                                if matchesTitle("lc.settings.importCertificate".loc) {
                                    Button {
                                        Task { await importCertificate() }
                                    } label: {
                                        HStack(spacing: 12) {
                                            SettingsIcon(systemName: "square.and.arrow.down", color: .blue)
                                            Text("lc.settings.importCertificate".loc)
                                            Spacer()
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                    }
                                    SettingsRowDivider()
                                }
                                if (store == .AltStore || store == .SideStore)
                                    && matchesTitle("lc.settings.importCertificateFromStore %@".localizeWithFormat(storeName)) {
                                    Button {
                                        Task { await importCertificateFromSideStore() }
                                    } label: {
                                        HStack(spacing: 12) {
                                            SettingsIcon(systemName: "square.and.arrow.down", color: .blue)
                                            Text("lc.settings.importCertificateFromStore %@".localizeWithFormat(storeName))
                                            Spacer()
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                    }
                                    SettingsRowDivider()
                                }
                            } else if matchesTitle("lc.settings.removeCertificate".loc) {
                                Button {
                                    Task { await removeCertificate() }
                                } label: {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "trash", color: .red)
                                        Text("lc.settings.removeCertificate".loc)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                }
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
                        }
                        SettingsSectionFooter(text: "lc.settings.jitLessDesc".loc)
                    }
    }

    @ViewBuilder
    private var jitSection: some View {
                    // MARK: JIT
                    if matchesAny(["lc.settings.JitAddress".loc,
                                   "lc.settings.JitUDID".loc,
                                   "lc.settings.jitEnabler".loc]) {
                        SettingsSectionHeader(text: "JIT")
                        SettingsCard {
                            if (JITEnabler == .SideJITServer || JITEnabler == .JITStreamerEBLegacy)
                                && matchesTitle("lc.settings.JitAddress".loc) {
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "globe", color: .blue)
                                    Text("lc.settings.JitAddress".loc)
                                    Spacer()
                                    TextField(JITEnabler == .SideJITServer ? "http://x.x.x.x:8080" : "http://[fd00::]:9172", text: $sideJITServerAddress)
                                        .multilineTextAlignment(.trailing)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                SettingsRowDivider()
                            }
                            if JITEnabler == .SideJITServer
                                && matchesTitle("lc.settings.JitUDID".loc) {
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "iphone", color: .gray)
                                    Text("lc.settings.JitUDID".loc)
                                    Spacer()
                                    TextField("", text: $deviceUDID)
                                        .multilineTextAlignment(.trailing)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.jitEnabler".loc) {
                                // Same two-line layout as the enhanced
                                // build: title on the first line, the
                                // selected tool on a second line in grey,
                                // so a long value never wraps the row.
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "bolt.fill", color: .orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("lc.settings.jitEnabler".loc)
                                        Menu {
                                            ForEach(JITEnablerType.allCases) { enablerType in
                                                Button {
                                                    JITEnabler = enablerType
                                                } label: {
                                                    if JITEnabler == enablerType {
                                                        Label(enablerType.displayName, systemImage: "checkmark")
                                                    } else {
                                                        Text(enablerType.displayName)
                                                    }
                                                }
                                            }
                                        } label: {
                                            HStack(spacing: 4) {
                                                Text(JITEnabler.displayName)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                                Image(systemName: "chevron.up.chevron.down")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                            }
                        }
                        SettingsSectionFooter(text: "lc.settings.JitDesc".loc)
                    }
    }

    @ViewBuilder
    private var emulatorCard: some View {
                    // MARK: Default 32-bit emulator
                    if matchesTitle("lc.settings.selected32BitEmulator".loc) {
                        SettingsCard {
                            HStack(spacing: 12) {
                                SettingsIcon(systemName: "cpu", color: .purple)
                                Text("lc.settings.selected32BitEmulator".loc)
                                Spacer()
                                if sharedModel.arm32EmuApps.isEmpty {
                                    // Nothing to choose: show a plain
                                    // "None" instead of a one-item menu.
                                    Text("lc.common.none".loc)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Picker(selection: $selected32BitEmulator) {
                                        Text("lc.common.none".loc).tag("")
                                        ForEach(sharedModel.arm32EmuApps, id: \.self) { app in
                                            Text(app.appInfo.displayName()).tag(app.appInfo.relativeBundlePath!)
                                        }
                                    } label: {
                                        EmptyView()
                                    }
                                    .pickerStyle(.menu)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                        }
                        .padding(.top, 18)
                    }
    }

    @ViewBuilder
    private var appSettingsCard: some View {
                    // MARK: App settings sub-page
                    if matchesTitle("lc.settings.appSettings".loc) {
                        SettingsCard {
                            NavigationLink {
                                LCAppSettingsPage()
                            } label: {
                                HStack(spacing: 12) {
                                    SettingsIcon(systemName: "iphone", color: .blue)
                                    Text("lc.settings.appSettings".loc)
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
                    }
    }

    @ViewBuilder
    private var sourcesModulesCard: some View {
                    // MARK: Sources & Modules (used to be bottom tabs)
                    if sharedModel.multiLCStatus != 2
                        && matchesAny(["lc.tabView.sources".loc, "lc.tabView.tweaks".loc]) {
                        SettingsCard {
                            if matchesTitle("lc.tabView.sources".loc) {
                                NavigationLink(destination: LCSourcesView(isEmbeddedInSettings: true), isActive: $showSourcesPage) {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "books.vertical", color: .blue)
                                        Text("lc.tabView.sources".loc)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                }
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.tabView.tweaks".loc) {
                                NavigationLink(destination: LCTweaksView(isEmbeddedInSettings: true)) {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "wrench.and.screwdriver", color: .orange)
                                        Text("lc.tabView.tweaks".loc)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Text("lc.settings.enabledTweaksCount %lld".localizeWithFormat(enabledTweakCount))
                                            .foregroundStyle(.secondary)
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
                    }
    }

    @ViewBuilder
    private var storageDataCard: some View {
                    // MARK: Storage & data management
                    if matchesAny(["lc.settings.storageManagement".loc,
                                   "lc.settings.dataManagement".loc]) {
                        SettingsCard {
                            if sharedModel.multiLCStatus != 2
                                && matchesTitle("lc.settings.storageManagement".loc) {
                                NavigationLink {
                                    LCStorageManagementView()
                                } label: {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "internaldrive", color: .blue)
                                        Text("lc.settings.storageManagement".loc)
                                            .foregroundStyle(.primary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                }
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dataManagement".loc) {
                                NavigationLink {
                                    LCDataManagementView()
                                } label: {
                                    HStack(spacing: 12) {
                                        SettingsIcon(systemName: "folder", color: .green)
                                        Text("lc.settings.dataManagement".loc)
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
                    }
    }

    @ViewBuilder
    private var aboutSection: some View {
                    // MARK: About
                    if matchesAny(["LiveContainer/LiveContainer", "khanhduytran0", "Huge_Black"]) {
                        SettingsSectionHeader(text: "lc.settings.about".loc)
                        SettingsCard {
                            HStack(spacing: 12) {
                                Image("GitHub")
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                    .clipShape(Circle())
                                Button("LiveContainer/LiveContainer") {
                                    openGitHub()
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            SettingsRowDivider()
                            HStack(spacing: 12) {
                                Image("Twitter")
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                    .clipShape(Circle())
                                Button("khanhduytran0") {
                                    openTwitter()
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            SettingsRowDivider()
                            HStack(spacing: 12) {
                                Image("GitHub")
                                    .resizable()
                                    .frame(width: 28, height: 28)
                                    .clipShape(Circle())
                                Button("Huge_Black") {
                                    openGitHub2()
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                        }
                        SettingsSectionFooter(text: "lc.settings.warning".loc)
                    }
    }

    @ViewBuilder
    private var versionLabel: some View {
                    // Version label; tap 5 times for developer mode.
                    VStack {
                        Text(LCUtils.getVersionInfo())
                            .foregroundStyle(.gray)
                            .onTapGesture(count: 5) {
                                sharedModel.developerMode = true
                            }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
    }

    @ViewBuilder
    private var developerSection: some View {
                    // MARK: Developer mode (hidden until the version label
                    // is tapped 5 times; kept exactly as in v2)
                    if sharedModel.developerMode
                        && matchesAny(["lc.settings.injectLCItself".loc,
                                       "lc.settings.dev.ignoreJITOnLaunch".loc,
                                       "lc.settings.dev.keepSelectedWhenQuit".loc,
                                       "lc.settings.dev.waitForDebugger".loc,
                                       "lc.settings.dev.allowPrivateDataFromLiveProcess".loc,
                                       "lc.settings.dev.exportCert".loc,
                                       "lc.settings.dev.exportDyld".loc,
                                       "lc.settings.dev.nukeSideStore".loc,
                                       "lc.settings.dev.exportMainBundle".loc,
                                       "lc.settings.dev.resetSymbolOffsets".loc,
                                       "lc.settings.dev.showFlexOverlay".loc]) {
                        SettingsSectionHeader(text: "lc.settings.dev.header".loc)
                        SettingsCard {
                            if matchesTitle("lc.settings.injectLCItself".loc) {
                                Toggle(isOn: $injectToLCItelf) {
                                    Text("lc.settings.injectLCItself".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.ignoreJITOnLaunch".loc) {
                                Toggle(isOn: $ignoreJITOnLaunch) {
                                    Text("lc.settings.dev.ignoreJITOnLaunch".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.keepSelectedWhenQuit".loc) {
                                Toggle(isOn: $keepSelectedWhenQuit) {
                                    Text("lc.settings.dev.keepSelectedWhenQuit".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.waitForDebugger".loc) {
                                Toggle(isOn: $waitForDebugger) {
                                    Text("lc.settings.dev.waitForDebugger".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.allowPrivateDataFromLiveProcess".loc) {
                                Toggle(isOn: $sharePrivateDataWithLiveProcess) {
                                    Text("lc.settings.dev.allowPrivateDataFromLiveProcess".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                SettingsRowDivider()
                            }
                            // NOTE: the "disable LiveProcess watchdog" row
                            // was removed (fake-switch audit): no watchdog
                            // termination code exists in this codebase to
                            // gate, so the toggle did nothing. The key
                            // stays in Localizable.xcstrings, unused.
                            if matchesTitle("lc.settings.dev.exportCert".loc) {
                                Button {
                                    export()
                                } label: {
                                    Text("lc.settings.dev.exportCert".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.exportDyld".loc) {
                                Button {
                                    exportDyld()
                                } label: {
                                    Text("lc.settings.dev.exportDyld".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.nukeSideStore".loc) {
                                Button {
                                    Task { await nukeSideStore() }
                                } label: {
                                    Text("lc.settings.dev.nukeSideStore".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.exportMainBundle".loc) {
                                Button {
                                    exportMainBundle()
                                } label: {
                                    Text("lc.settings.dev.exportMainBundle".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.resetSymbolOffsets".loc) {
                                Button {
                                    resetSymbolOffsets()
                                } label: {
                                    Text("lc.settings.dev.resetSymbolOffsets".loc)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                SettingsRowDivider()
                            }
                            if matchesTitle("lc.settings.dev.showFlexOverlay".loc) {
                                Button {
                                    presentFLEXOverlay()
                                } label: {
                                    Text("lc.settings.dev.showFlexOverlay".loc)
                                }
                                .disabled(NSClassFromString("FLEXManager") == nil)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        SettingsSectionFooter(text: "lc.settings.injectLCItselfDesc".loc)
                    }
    }

    func openGitHub() {
        UIApplication.shared.open(URL(string: "https://github.com/LiveContainer/LiveContainer")!)
    }
    
    func openGitHub2() {
        UIApplication.shared.open(URL(string: "https://github.com/hugeBlack")!)
    }
    
    func openTwitter() {
        UIApplication.shared.open(URL(string: "https://twitter.com/khanhduytran0")!)
    }

    func export() {
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        
        // 1. Copy embedded.mobileprovision from the main bundle to Documents
        if let embeddedURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") {
            let destinationURL = documentsURL.appendingPathComponent("embedded.mobileprovision")
            do {
                try fileManager.copyItem(at: embeddedURL, to: destinationURL)
                print("Successfully copied embedded.mobileprovision to Documents.")
            } catch {
                print("Error copying embedded.mobileprovision: \(error)")
            }
        } else {
            print("embedded.mobileprovision not found in the main bundle.")
        }
        
        // 2. Read "certData" from UserDefaults and save to cert.p12 in Documents
        if let certData = LCUtils.certificateData() {
            let certFileURL = documentsURL.appendingPathComponent("cert.p12")
            do {
                try certData.write(to: certFileURL)
                print("Successfully wrote certData to cert.p12 in Documents.")
            } catch {
                print("Error writing certData to cert.p12: \(error)")
            }
        } else {
            print("certData not found in UserDefaults.")
        }
        
        // 3. Read "certPassword" from UserDefaults and save to pass.txt in Documents
        if let certPassword = LCSharedUtils.certificatePassword() {
            let passwordFileURL = documentsURL.appendingPathComponent("pass.txt")
            do {
                try certPassword.write(to: passwordFileURL, atomically: true, encoding: .utf8)
                print("Successfully wrote certPassword to pass.txt in Documents.")
            } catch {
                print("Error writing certPassword to pass.txt: \(error)")
            }
        } else {
            print("certPassword not found in UserDefaults.")
        }

        // Done-feedback: these exports used to run silently, so tapping
        // the row looked like a dead link.
        successInfo = "lc.settings.dev.exportCertDone".loc
        successShow = true
    }
    
    func exportMainBundle() {
        let url = Bundle.main.bundleURL
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied main bundle to Documents.")
            successInfo = "lc.settings.dev.exportMainBundleDone".loc
            successShow = true
        } catch {
            print("Error copying main bundle \(error)")
        }
    }
    
    func resetSymbolOffsets() {
        LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
        successInfo = "lc.settings.dev.resetSymbolOffsetsDone".loc
        successShow = true
    }
    
    func presentFLEXOverlay() {
        let manager = (NSClassFromString("FLEXManager") as? NSObject.Type)?.perform(NSSelectorFromString("sharedManager"))
            .takeUnretainedValue() as? NSObject
        manager?.perform(NSSelectorFromString("showExplorer"))
    }
    
    func importCertificate() async {
        guard let doImport = await certificateImportAlert.open(), doImport else {
            return
        }
        guard let certificateURL = await certificateImportFileAlert.open() else {
            return
        }
        guard let certificatePassword = await certificateImportPasswordAlert.open() else {
            return
        }
        let certificateData : Data
        do {
            certificateData = try Data(contentsOf: certificateURL)
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
            return
        }
        
        guard let _ = LCUtils.getCertTeamId(withKeyData: certificateData, password: certificatePassword) else {
            errorInfo = "lc.settings.invalidCertError".loc
            errorShow = true
            return
        }

        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(certificatePassword, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        certificateDataFound = true

        UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
    }
    
    func importCertificateFromSideStore() async {
        if UserDefaults.sideStoreExist() {
            if let ans = await certificateImportFromBuiltInSideStoreAlert.open(), ans {
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: "signingCertificate",
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecAttrService as String: "com.kdt.livecontainer",
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
                ]
                
                var item: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &item)
                
                guard status == errSecSuccess else {
                    if status == errSecItemNotFound {
                        errorInfo = "lc.settings.importCertFromBuiltinSideStore.certNotFounndErr".loc
                        errorShow = true
                    } else {
                        errorInfo = "Keychain read error: \(status)"
                        errorShow = true
                    }
                    return
                }
                
                guard let data = item as? Data else {
                    errorInfo = "Failed to decode certificate data"
                    errorShow = true
                    return
                }
                
                let passwordQuery: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrAccount as String: "signingCertificatePassword",
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                    kSecAttrService as String: "com.kdt.livecontainer",
                    kSecAttrSynchronizable as String: kSecAttrSynchronizableAny
                ]
                
                var passwordItem: CFTypeRef?
                let passwordStatus = SecItemCopyMatching(passwordQuery as CFDictionary, &passwordItem)
                var password = ""
                if passwordStatus == errSecSuccess,
                   let passwordData = passwordItem as? Data,
                   let pwd = String(data: passwordData, encoding: .utf8) {
                    password = pwd
                }
                
                onSideStoreCertificateCallback(certificateData: data, password: password)
                
                return
            }
        }
        
        let storeScheme : String
        if store == .AltStore {
            storeScheme = "altstore-classic"
        } else {
            storeScheme = "sidestore"
        }
        
        guard let url = URL(string: "\(storeScheme.lowercased())://certificate?callback_template=livecontainer%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29") else {
            errorInfo = "Failed to initialize certificate import URL."
            errorShow = true
            return
        }
        await UIApplication.shared.open(url)
    }
    func onSideStoreCertificateCallback(certificateData: Data, password: String) {
        LCUtils.appGroupUserDefault.set(certificateData, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(password, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(NSDate.now, forKey: "LCCertificateUpdateDate")
        certificateDataFound = true
    }
    
    func removeCertificate() async {
        guard let doRemove = await certificateRemoveAlert.open(), doRemove else {
            return
        }

        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateData")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificatePassword")
        LCUtils.appGroupUserDefault.set(nil, forKey: "LCCertificateUpdateDate")
        certificateDataFound = false

        UserDefaults.standard.set(nil, forKey: "LCAppGroupID")
    }
    
    func nukeSideStore() async {
        guard let doRemove = await nukeSideStoreAlert.open(), doRemove else {
            return
        }
        do {
            let fm = FileManager.default
            let sidestoreAppGroupURL = LCPath.lcGroupDocPath.deletingLastPathComponent()
            try fm.removeItem(at: sidestoreAppGroupURL.appendingPathComponent("Database"))
            try fm.removeItem(at: sidestoreAppGroupURL.appendingPathComponent("Apps"))
        } catch {
            print("wtf \(error)")
        }
    }
    
    func exportDyld() {
        let url = URL(fileURLWithPath: "/usr/lib/dyld")
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied dyld to Documents.")
            successInfo = "lc.settings.dev.exportDyldDone".loc
            successShow = true
        } catch {
            print("Error copying dyld \(error)")
        }
    }
    
    func refreshEnabledTweakCount() {
        // Same definition as the Modules page: every entry in the tweak
        // folder that is not suffixed ".disabled". TweakLoader.dylib counts
        // too, because the Modules page lists it as enabled.
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: LCPath.tweakPath.path) else {
            enabledTweakCount = 0
            return
        }
        enabledTweakCount = names.filter { !$0.hasSuffix(LCTweakItem.disabledSuffix) }.count
    }

    func handleURL(url: URL) {
        if url.host == "source" {
            // Sources has no tab any more. Open its row; the link stays in
            // sharedModel.deepLink so LCSourcesView can consume it and add
            // the source (see the .onAppear/.onChange guards above).
            showSourcesPage = true
            return
        }
        if url.host == "certificate" {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                let queryItems = components.queryItems?.reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
                guard let encodedCert = queryItems["cert"]?.removingPercentEncoding,
                      let password = queryItems["password"],
                      let certData = Data(base64Encoded: encodedCert)
                else { return }
                
                onSideStoreCertificateCallback(certificateData: certData, password: password)
                
            }
        }
    }
}
