//
//  LCSettingsView.swift
//  LiveContainerSwiftUI
//
//  Created by s s on 2024/8/21.
//

import Foundation
import SwiftUI
import UserNotifications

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
        case .SideStore: "SideStore"
        case .JITStreamerEBLegacy: "JitStreamer-EB (Relaunch)"
        case .SideJITServer: "SideJITServer/JITStreamer 2.0"
        }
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
    @StateObject private var certificateImportFileAlert = AlertHelper<URL>()
    @StateObject private var certificateImportPasswordAlert = InputHelper()
    
    @AppStorage("LCFrameShortcutIcons") var frameShortIcon = false
    @AppStorage("LCSwitchAppWithoutAsking") var silentSwitchApp = false
    @AppStorage("LCOpenWebPageWithoutAsking") var silentOpenWebPage = false
    @AppStorage("LCDontSignApp", store: LCUtils.appGroupUserDefault) var dontSignApp = false
    @AppStorage("LCStrictHiding", store: LCUtils.appGroupUserDefault) var strictHiding = false
    @AppStorage("dynamicColors", store: LCUtils.appGroupUserDefault) var dynamicColors = true
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    // Edge-swipe app switching (see LCAppListView): on by default, and
    // mirrored for left-handed use. Up/down gestures are unaffected.
    @AppStorage("LCEdgeSwipeLeftHanded") var leftHandedEdgeSwipe = true
    @AppStorage("LCEdgeSwipeEnabled") var edgeSwipeEnabled = true
    // Horizontal swipe distance that counts as a switch (40–100 pt).
    @AppStorage("LCEdgeSwipeThreshold") var edgeSwipeThreshold: Double = 60
    // Background keep-alive for guest apps (off by default; per-app
    // switch lives in each app's own settings page).
    @AppStorage("LCKeepAliveEnabled", store: LCUtils.appGroupUserDefault) var keepAliveEnabled = false
    // Keychain bridge: guest apps share LiveContainer's keychain group.
    // Upstream already bridges unconditionally, so this defaults to on
    // to preserve existing behaviour; turning it off may make guest
    // apps lose saved logins.
    @AppStorage("LCKeychainBridgeEnabled", store: LCUtils.appGroupUserDefault) var keychainBridgeEnabled = true
    // Guest-app notification forwarding (TweakLoader Notification hook).
    @AppStorage("LCForwardGuestNotifications", store: LCUtils.appGroupUserDefault) var forwardGuestNotifications = true
    // Minimised apps are not kept alive while this is on.
    @AppStorage("LCMinimizePowerSaving", store: LCUtils.appGroupUserDefault) var minimizePowerSaving = false
    @AppStorage("LCAutoRefreshSources") var autoRefreshSources = false
    // Signing app opened by the top-left button (SideKite by default).
    @AppStorage("LCSigningApp", store: LCUtils.appGroupUserDefault) var signingApp: SigningAppChoice = .sideKite

    @State private var notificationAuthStatus = ""
    @StateObject private var settingsRestoreFileAlert = AlertHelper<URL>()
    
    @AppStorage("LCSideJITServerAddress", store: LCUtils.appGroupUserDefault) var sideJITServerAddress : String = ""
    @AppStorage("LCDeviceUDID", store: LCUtils.appGroupUserDefault) var deviceUDID: String = ""
    @AppStorage("LCJITEnablerType", store: LCUtils.appGroupUserDefault) var JITEnabler: JITEnablerType = .SideJITServer
    
    @State var store : Store = .Unknown
    
    @AppStorage("LCLoadTweaksToSelf") var injectToLCItelf = false
    @AppStorage("LCIgnoreJITOnLaunch") var ignoreJITOnLaunch = false
    @AppStorage("LCSelected32BitEmulator", store: LCUtils.appGroupUserDefault) var selected32BitEmulator : String = ""
    @AppStorage("LCKeepSelectedWhenQuit") var keepSelectedWhenQuit = false
    @AppStorage("LCWaitForDebugger") var waitForDebugger = false
    @AppStorage("LCSharePrivateDataWithLiveProcess") var sharePrivateDataWithLiveProcess = false
    @AppStorage("BKNoWatchdogs") var disableLiveProcessWatchdog = false
    
    @EnvironmentObject private var sharedModel : SharedModel
    
    @State private var isViewAppeared = false
    // Pushes the Sources page for a "source" deep link (Sources has no tab
    // any more, so the link lands on Settings first).
    @State private var showSourcesPage = false
    // Number shown next to the Modules row; same definition as the Modules
    // page (entries in the tweak folder without the ".disabled" suffix).
    @State private var enabledTweakCount = 0
    
    let storeName = LCUtils.getStoreName()
    
    init() {
        _certificateDataFound = State(initialValue: LCSharedUtils.certificatePassword() != nil)
        _store = State(initialValue: LCUtils.store())
    }
    
    var body: some View {
        NavigationView {
            Form {
                if sharedModel.multiLCStatus != 2 {
                    Section{
                        if !certificateDataFound {
                            Button {
                                Task{ await importCertificate() }
                            } label: {
                                Text("lc.settings.importCertificate".loc)
                            }
                        } else {
                            Button {
                                Task{ await removeCertificate() }
                            } label: {
                                Text("lc.settings.removeCertificate".loc)
                            }
                        }
                        if store == .AltStore || store == .SideStore {
                            Button {
                                Task{ await importCertificateFromSideStore() }
                            } label: {
                                if certificateDataFound {
                                    Text("lc.settings.refreshCertificateFromStore %@".localizeWithFormat(storeName))
                                } else {
                                    Text("lc.settings.importCertificateFromStore %@".localizeWithFormat(storeName))
                                }
                            }
                        }
                        
                        NavigationLink {
                            LCJITLessDiagnoseView()
                        } label: {
                            Text("lc.settings.jitlessDiagnose".loc)
                        }

                    } header: {
                        Text("lc.settings.jitLess".loc)
                    } footer: {
                        Text("lc.settings.jitLessDesc".loc)
                    }
                }
                if (store != .Unknown && store != .ADP) || LCUtils.isAppGroupAltStoreLike() {
                    Section{
                        NavigationLink {
                            LCMultiLCManagementView()
                        } label: {
                            if sharedModel.multiLCStatus == 0 {
                                Text("lc.settings.multiLC".loc)
                            } else if sharedModel.multiLCStatus == 2 {
                                Text("lc.settings.multiLCIsSecond".loc)
                            }
                            
                        }
                        .disabled(sharedModel.multiLCStatus == 2)
                        
                        if(sharedModel.multiLCStatus == 2) {
                            NavigationLink {
                                LCJITLessDiagnoseView()
                            } label: {
                                Text("lc.settings.jitlessDiagnose".loc)
                            }
                        }
                    } footer: {
                        Text("lc.settings.multiLCDesc".loc)
                    }
                }
                
                if #available(iOS 16.1, *) {
                    Section {
                        NavigationLink {
                            LCMultitaskSettingView()
                        } label: {
                            Text("lc.appBanner.multitask".loc)
                        }
                    } footer: {
                        Text("lc.settings.multitaskDesc".loc)
                    }
                }

                // Sources and Modules used to be bottom tabs. They are rarely
                // used, so they moved here. Icons and destinations are the
                // original ones; only the entry point changed.
                if sharedModel.multiLCStatus != 2 {
                    Section {
                        NavigationLink(destination: LCSourcesView(isEmbeddedInSettings: true), isActive: $showSourcesPage) {
                            Label("lc.tabView.sources".loc, systemImage: "books.vertical")
                        }
                        NavigationLink(destination: LCTweaksView(isEmbeddedInSettings: true)) {
                            HStack {
                                Label("lc.tabView.tweaks".loc, systemImage: "wrench.and.screwdriver")
                                Spacer()
                                Text("lc.settings.enabledTweaksCount %lld".localizeWithFormat(enabledTweakCount))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                Section {
                    Toggle(isOn: $leftHandedEdgeSwipe) {
                        Text("lc.settings.leftHandedGestures".loc)
                    }
                    Toggle(isOn: $edgeSwipeEnabled) {
                        Text("lc.settings.edgeSwipe".loc)
                    }
                    if edgeSwipeEnabled {
                        VStack(alignment: .leading) {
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
                    }
                } header: {
                    Text("lc.settings.gestures".loc)
                } footer: {
                    VStack(alignment: .leading) {
                        Text("lc.settings.leftHandedGesturesDesc".loc)
                        Text("lc.settings.edgeSwipeDesc".loc)
                    }
                }

                Section {
                    Picker(selection: $signingApp) {
                        ForEach(SigningAppChoice.allCases, id: \.self) { choice in
                            Text(choice.displayName).tag(choice)
                        }
                    } label: {
                        Text("lc.settings.signingApp".loc)
                    }
                }

                Section {
                    Toggle(isOn: $keepAliveEnabled) {
                        Text("lc.settings.keepAlive".loc)
                    }
                } footer: {
                    Text("lc.settings.keepAliveDesc".loc)
                }

                Section {
                    Toggle(isOn: $keychainBridgeEnabled) {
                        Text("lc.settings.keychainBridge".loc)
                    }
                } footer: {
                    Text("lc.settings.keychainBridgeDesc".loc)
                }

                Section {
                    HStack {
                        Text("lc.settings.notifications".loc)
                        Spacer()
                        Text(notificationAuthStatus)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        requestNotificationPermission()
                    } label: {
                        Text("lc.settings.requestNotificationPermission".loc)
                    }
                    Toggle(isOn: $forwardGuestNotifications) {
                        Text("lc.settings.forwardGuestNotifications".loc)
                    }
                } footer: {
                    Text("lc.settings.forwardGuestNotificationsDesc".loc)
                }

                Section {
                    Toggle(isOn: $minimizePowerSaving) {
                        Text("lc.settings.minimizePowerSaving".loc)
                    }
                } footer: {
                    Text("lc.settings.minimizePowerSavingDesc".loc)
                }

                Section {
                    Toggle(isOn: $autoRefreshSources) {
                        Text("lc.settings.autoRefreshSources".loc)
                    }
                } footer: {
                    Text("lc.settings.autoRefreshSourcesDesc".loc)
                }

                Section {
                    Button {
                        backupSettings()
                    } label: {
                        Text("lc.settings.backupSettings".loc)
                    }
                    Button {
                        Task { await restoreSettings() }
                    } label: {
                        Text("lc.settings.restoreSettings".loc)
                    }
                } footer: {
                    Text("lc.settings.backupSettingsDesc".loc)
                }
                
                Section {
                    if JITEnabler == .SideJITServer || JITEnabler == .JITStreamerEBLegacy {
                        HStack {
                            Text("lc.settings.JitAddress".loc)
                            Spacer()
                            TextField(JITEnabler == .SideJITServer ? "http://x.x.x.x:8080" : "http://[fd00::]:9172", text: $sideJITServerAddress)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if JITEnabler == .SideJITServer {
                        HStack {
                            Text("lc.settings.JitUDID".loc)
                            Spacer()
                            TextField("", text: $deviceUDID)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    Picker(selection: $JITEnabler) {
                        ForEach(JITEnablerType.allCases) { enablerType in
                            Text(enablerType.displayName).tag(enablerType)
                        }
                    } label: {
                        Text("lc.settings.jitEnabler".loc)
                    }

                } header: {
                    Text("JIT")
                } footer: {
                    Text("lc.settings.JitDesc".loc)
                }
                
                Section {
                    Picker(selection: $selected32BitEmulator) {
                        ForEach(sharedModel.arm32EmuApps, id: \.self) { app in
                            Text("lc.common.none".loc).tag("")
                            Text(app.appInfo.displayName()).tag(app.appInfo.relativeBundlePath!)
                        }
                    } label: {
                        Text("lc.settings.selected32BitEmulator".loc)
                    }
                }
                
                Section{
                    Toggle(isOn: $dynamicColors) {
                        Text("lc.settings.dynamicColors".loc)
                    }
                    if #available(iOS 18.0, *) {
                        Toggle(isOn: $darkModeIcon) {
                            Text("lc.settings.darkModeIcon".loc)
                        }
                    }
                    
                } header: {
                    Text("lc.settings.interface".loc)
                } footer: {
                    Text("lc.settings.dynamicColors.desc".loc)
                }
                Section{
                    Toggle(isOn: $frameShortIcon) {
                        Text("lc.settings.FrameIcon".loc)
                    }
                } header: {
                    Text("lc.common.miscellaneous".loc)
                } footer: {
                    Text("lc.settings.FrameIconDesc".loc)
                }
                
                Section {
                    Toggle(isOn: $silentSwitchApp) {
                        Text("lc.settings.silentSwitchApp".loc)
                    }
                } footer: {
                    Text("lc.settings.silentSwitchAppDesc".loc)
                }
                
                Section {
                    Toggle(isOn: $silentOpenWebPage) {
                        Text("lc.settings.silentOpenWebPage".loc)
                    }
                } footer: {
                    Text("lc.settings.silentOpenWebPageDesc".loc)
                }
                
                if sharedModel.isHiddenAppUnlocked {
                    Section {
                        Toggle(isOn: $strictHiding) {
                            Text("lc.settings.strictHiding".loc)
                        }
                    } footer: {
                        Text("lc.settings.strictHidingDesc".loc)
                    }
                }
                
                Section {
                    Toggle(isOn: $dontSignApp) {
                        Text("lc.settings.dontSign".loc)
                    }
                } footer: {
                    Text("lc.settings.dontSignDesc".loc)
                }

                Section {
                    Button {
                        clearNotifications()
                    } label: {
                        Text("lc.settings.clearNotifications".loc)
                    }
                }

                Section {
                    if sharedModel.multiLCStatus != 2 {
                        NavigationLink {
                            LCStorageManagementView()
                        } label: {
                            Text("lc.settings.storageManagement".loc)
                        }
                    }
                    NavigationLink {
                        LCDataManagementView()
                    } label: {
                        Text("lc.settings.dataManagement".loc)
                    }
                }
                
                Section {
                    HStack {
                        Image("GitHub")
                        Button("LiveContainer/LiveContainer") {
                            openGitHub()
                        }
                    }
                    HStack {
                        Image("Twitter")
                        Button("khanhduytran0") {
                            openTwitter()
                        }
                    }
                    HStack {
                        Image("GitHub")
                        Button("Huge_Black") {
                            openGitHub2()
                        }
                    }
                } header: {
                    Text("lc.settings.about".loc)
                } footer: {
                    Text("lc.settings.warning".loc)
                }
                
                VStack{
                    Text(LCUtils.getVersionInfo())
                        .foregroundStyle(.gray)
                        .onTapGesture(count: 5) {
                            sharedModel.developerMode = true
                        }
                }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    .background(Color(UIColor.systemGroupedBackground))
                    .listRowInsets(EdgeInsets())
                
                if sharedModel.developerMode {
                    Section {
                        Toggle(isOn: $injectToLCItelf) {
                            Text("lc.settings.injectLCItself".loc)
                        }
                        Toggle(isOn: $ignoreJITOnLaunch) {
                            Text("lc.settings.dev.ignoreJITOnLaunch".loc)
                        }
                        Toggle(isOn: $keepSelectedWhenQuit) {
                            Text("lc.settings.dev.keepSelectedWhenQuit".loc)
                        }
                        Toggle(isOn: $waitForDebugger) {
                            Text("lc.settings.dev.waitForDebugger".loc)
                        }
                        Toggle(isOn: $sharePrivateDataWithLiveProcess) {
                            Text("lc.settings.dev.allowPrivateDataFromLiveProcess".loc)
                        }
                        Toggle(isOn: $disableLiveProcessWatchdog) {
                            Text("lc.settings.dev.disableLiveProcessWatchdog".loc)
                        }
                        Button {
                            export()
                        } label: {
                            Text("lc.settings.dev.exportCert".loc)
                        }
                        Button {
                            exportDyld()
                        } label: {
                            Text("lc.settings.dev.exportDyld".loc)
                        }
                        Button {
                            Task { await nukeSideStore() }
                        } label: {
                            Text("lc.settings.dev.nukeSideStore".loc)
                        }
                        Button {
                            exportMainBundle()
                        } label: {
                            Text("lc.settings.dev.exportMainBundle".loc)
                        }
                        Button {
                            resetSymbolOffsets()
                        } label: {
                            Text("lc.settings.dev.resetSymbolOffsets".loc)
                        }
                        Button {
                            presentFLEXOverlay()
                        } label: {
                            Text("lc.settings.dev.showFlexOverlay".loc)
                        }
                        .disabled(NSClassFromString("FLEXManager") == nil)
                    } header: {
                        Text("lc.settings.dev.header".loc)
                    } footer: {
                        Text("lc.settings.injectLCItselfDesc".loc)
                    }
                }
            }
            .navigationBarTitle("lc.tabView.settings".loc)
            .alert("lc.common.error".loc, isPresented: $errorShow){
            } message: {
                Text(errorInfo)
            }
            .alert("lc.common.success".loc, isPresented: $successShow){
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
            .betterFileImporter(isPresented: $settingsRestoreFileAlert.show, types: [.json], multiple: false, callback: { fileUrls in
                settingsRestoreFileAlert.close(result: fileUrls[0])
            }, onDismiss: {
                settingsRestoreFileAlert.close(result: nil)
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
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .onAppear() {
            refreshNotificationStatus()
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
    
    func openGitHub() {
        UIApplication.shared.open(URL(string: "https://github.com/LiveContainer/LiveContainer")!)
    }
    
    func openGitHub2() {
        UIApplication.shared.open(URL(string: "https://github.com/hugeBlack")!)
    }
    
    func openTwitter() {
        UIApplication.shared.open(URL(string: "https://twitter.com/khanhduytran0")!)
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

    // Settings backup / restore (see LCSettingsBackup): only the v2
    // settings keys are exported, never certificates, keychain contents
    // or app data. The file lands in Documents, so it shows up in the
    // Files app (file sharing is enabled for this app).
    func backupSettings() {
        guard let url = LCSettingsBackup.writeBackup() else {
            errorInfo = "lc.settings.restoreFailed".loc
            errorShow = true
            return
        }
        successInfo = "lc.settings.backupSaved %@".localizeWithFormat(url.lastPathComponent)
        successShow = true
    }

    func restoreSettings() async {
        guard let url = await settingsRestoreFileAlert.open() else {
            return
        }
        do {
            let applied = try LCSettingsBackup.applyBackup(from: url)
            if applied > 0 {
                successInfo = "lc.settings.restoreDone".loc
                successShow = true
            } else {
                errorInfo = "lc.settings.restoreFailed".loc
                errorShow = true
            }
        } catch {
            errorInfo = "lc.settings.restoreFailed".loc
            errorShow = true
        }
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
    }
    
    func exportMainBundle() {
        let url = Bundle.main.bundleURL
        let fileManager = FileManager.default
        let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        do {
            let destinationURL = documentsURL.appendingPathComponent(url.lastPathComponent)
            try fileManager.copyItem(at: url, to: destinationURL)
            print("Successfully copied main bundle to Documents.")
        } catch {
            print("Error copying main bundle \(error)")
        }
    }
    
    func resetSymbolOffsets() {
        LCUtils.appGroupUserDefault.removeObject(forKey: "symbolOffsetCache")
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
        guard let doRemove = await certificateRemoveAlert.open(), doRemove else {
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
