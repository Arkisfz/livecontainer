//
//  LCAppBackup.swift
//  LiveContainerSwiftUI
//
//  Back up / restore installed apps' DATA folders (not the app
//  bundles themselves, and never certificates or keychain contents).
//  A backup is one folder per app under
//  Documents/LiveContainer-App-Backups, each holding the app's data
//  containers plus a manifest.json describing where they belong, so
//  restore can put shared containers back in the app-group data
//  folder and private ones back in the private data folder.
//
//  Implementation is plain FileManager copying, using the same
//  container URLs the data-management page already uses
//  (LCContainer.containerURL). No new dependency, no TweakLoader
//  involvement.
//

import Foundation
import SwiftUI

enum LCAppBackup {
    static let backupRootName = "LiveContainer-App-Backups"

    struct BackedUpFolder: Codable {
        let folderName: String
        let isShared: Bool
    }

    struct Manifest: Codable {
        let bundleID: String
        let displayName: String
        let date: TimeInterval
        let folders: [BackedUpFolder]
    }

    struct BackupInfo: Identifiable {
        let id: String          // backup folder name
        let displayName: String
        let bundleID: String
        let date: Date
        let folders: [BackedUpFolder]
        let url: URL
    }

    static func backupRootURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent(backupRootName)
    }

    private static func sanitized(_ string: String) -> String {
        String(string.map { c in
            c.isLetter || c.isNumber || c == "." || c == "-" || c == "_" ? c : "-"
        })
    }

    /// Backs up the data containers of the given apps. Returns how many
    /// apps were backed up and the display names of the ones that
    /// failed (one bad app does not stop the rest). An app with no data
    /// containers on disk is skipped, not counted as failed.
    static func backupApps(_ apps: [LCAppModel]) -> (backedUp: Int, failed: [String]) {
        let fm = FileManager.default
        guard let root = backupRootURL() else {
            return (0, apps.map { $0.appInfo.displayName() ?? $0.appInfo.bundleIdentifier() ?? "unknown" })
        }
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            return (0, apps.map { $0.appInfo.displayName() ?? $0.appInfo.bundleIdentifier() ?? "unknown" })
        }

        let stamp = backupFolderDateFormatter.string(from: Date())
        var backedUp = 0
        var failed: [String] = []

        for app in apps {
            let bundleID = app.appInfo.bundleIdentifier() ?? "unknown"
            // displayName() is unaudited ObjC (NSString*), so Swift sees
            // String? — unwrap here once so the Manifest init and the
            // failed-names list below (both need plain String) compile.
            let displayName = app.appInfo.displayName() ?? bundleID
            let folderName = "\(stamp)-\(sanitized(bundleID))"
            let destDir = root.appendingPathComponent(folderName)

            var folders: [BackedUpFolder] = []
            var copiedAny = false
            var appFailed = false
            do {
                try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
                for container in app.uiContainers {
                    let source = container.containerURL
                    guard fm.fileExists(atPath: source.path) else { continue }
                    do {
                        try fm.copyItem(at: source, to: destDir.appendingPathComponent(container.folderName))
                        folders.append(BackedUpFolder(folderName: container.folderName, isShared: container.isShared))
                        copiedAny = true
                    } catch {
                        appFailed = true
                    }
                }
                if !copiedAny {
                    // Nothing on disk to back up; drop the empty folder.
                    try? fm.removeItem(at: destDir)
                    continue
                }
                let manifest = Manifest(bundleID: bundleID, displayName: displayName,
                                        date: Date().timeIntervalSince1970, folders: folders)
                let data = try JSONEncoder().encode(manifest)
                try data.write(to: destDir.appendingPathComponent("manifest.json"), options: .atomic)
                if appFailed {
                    failed.append(displayName)
                } else {
                    backedUp += 1
                }
            } catch {
                try? fm.removeItem(at: destDir)
                failed.append(displayName)
            }
        }
        return (backedUp, failed)
    }

    /// All backups found under Documents, newest first.
    static func listBackups() -> [BackupInfo] {
        let fm = FileManager.default
        guard let root = backupRootURL(),
              let names = try? fm.contentsOfDirectory(atPath: root.path) else {
            return []
        }
        var out: [BackupInfo] = []
        for name in names {
            let dir = root.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
                  let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
                continue
            }
            out.append(BackupInfo(id: name, displayName: manifest.displayName,
                                  bundleID: manifest.bundleID,
                                  date: Date(timeIntervalSince1970: manifest.date),
                                  folders: manifest.folders, url: dir))
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Copies a backup's containers back to their data folders,
    /// replacing whatever is there now. Throws on the first failure;
    /// folders already restored before the failure stay restored.
    static func restore(_ backup: BackupInfo) throws {
        let fm = FileManager.default
        for folder in backup.folders {
            let source = backup.url.appendingPathComponent(folder.folderName)
            let dest = (folder.isShared ? LCPath.lcGroupDataPath : LCPath.dataPath)
                .appendingPathComponent(folder.folderName)
            if fm.fileExists(atPath: dest.path) {
                try fm.removeItem(at: dest)
            }
            try fm.copyItem(at: source, to: dest)
        }
    }

    static func deleteBackup(_ backup: BackupInfo) throws {
        try FileManager.default.removeItem(at: backup.url)
    }

    private static let backupFolderDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static let displayDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}

// MARK: - Pick apps, then back them up

struct LCAppBackupSelectionView: View {
    @EnvironmentObject private var sharedModel: SharedModel
    @State private var selected: Set<String> = []
    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var successShow = false
    @State private var successInfo = ""

    private var allApps: [LCAppModel] {
        sharedModel.apps + sharedModel.hiddenApps
    }

    private func identity(of app: LCAppModel) -> String {
        "\(app.appInfo.bundleIdentifier() ?? "")|\(app.appInfo.relativeBundlePath ?? "")"
    }

    var body: some View {
        List {
            Section {
                Button {
                    if selected.count == allApps.count {
                        selected.removeAll()
                    } else {
                        selected = Set(allApps.map { identity(of: $0) })
                    }
                } label: {
                    Text(selected.count == allApps.count
                         ? "lc.common.deselectAll".loc
                         : "lc.common.selectAll".loc)
                }
                Button {
                    backupSelected()
                } label: {
                    Text("lc.settings.startBackup".loc)
                }
                .disabled(selected.isEmpty)
            }
            Section {
                ForEach(allApps, id: \.self) { app in
                    let id = identity(of: app)
                    Button {
                        if selected.contains(id) {
                            selected.remove(id)
                        } else {
                            selected.insert(id)
                        }
                    } label: {
                        HStack {
                            Text(app.appInfo.displayName())
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected.contains(id) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.blue)
                            } else {
                                Image(systemName: "circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("lc.settings.backupSelectedApps".loc)
        .navigationBarTitleDisplayMode(.inline)
        .alert("lc.common.error".loc, isPresented: $errorShow) {
        } message: {
            Text(errorInfo)
        }
        .alert("lc.common.success".loc, isPresented: $successShow) {
        } message: {
            Text(successInfo)
        }
    }

    private func backupSelected() {
        let apps = allApps.filter { selected.contains(identity(of: $0)) }
        let result = LCAppBackup.backupApps(apps)
        if result.backedUp == 0 {
            errorInfo = "lc.settings.backupAppFailed".loc
            errorShow = true
        } else if result.failed.isEmpty {
            successInfo = "lc.settings.backupAppComplete %lld".localizeWithFormat(result.backedUp)
            successShow = true
        } else {
            successInfo = "lc.settings.backupAppPartial %lld %lld".localizeWithFormat(result.backedUp, result.failed.count)
            successShow = true
        }
    }
}

// MARK: - List backups, restore or delete one

struct LCAppBackupRestoreView: View {
    @State private var backups: [LCAppBackup.BackupInfo] = []
    @State private var pendingRestore: LCAppBackup.BackupInfo?
    @State private var pendingDelete: LCAppBackup.BackupInfo?
    @StateObject private var confirmAlert = YesNoHelper()
    @State private var errorShow = false
    @State private var errorInfo = ""
    @State private var successShow = false
    @State private var successInfo = ""

    var body: some View {
        List {
            if backups.isEmpty {
                Text("lc.settings.noAppBackup".loc)
                    .foregroundStyle(.secondary)
            }
            ForEach(backups) { backup in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(backup.displayName)
                        Text(LCAppBackup.displayDateFormatter.string(from: backup.date))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await askRestore(backup) }
                    } label: {
                        Text("lc.settings.restoreAppBackup".loc)
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) {
                        Task { await askDelete(backup) }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .navigationTitle("lc.settings.restoreAppBackup".loc)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            backups = LCAppBackup.listBackups()
        }
        .alert("lc.common.error".loc, isPresented: $errorShow) {
        } message: {
            Text(errorInfo)
        }
        .alert("lc.common.success".loc, isPresented: $successShow) {
        } message: {
            Text(successInfo)
        }
        .alert("lc.settings.restoreAppBackup".loc, isPresented: $confirmAlert.show) {
            Button(role: .destructive) {
                confirmAlert.close(result: true)
            } label: {
                Text("lc.common.ok".loc)
            }
            Button("lc.common.cancel".loc, role: .cancel) {
                confirmAlert.close(result: false)
            }
        } message: {
            if let backup = pendingRestore {
                Text("lc.settings.restoreAppConfirm %@".localizeWithFormat(backup.displayName))
            } else if let backup = pendingDelete {
                Text("lc.settings.deleteAppBackupConfirm %@".localizeWithFormat(backup.displayName))
            }
        }
    }

    private func askRestore(_ backup: LCAppBackup.BackupInfo) async {
        pendingDelete = nil
        pendingRestore = backup
        guard let ok = await confirmAlert.open(), ok else {
            pendingRestore = nil
            return
        }
        do {
            try LCAppBackup.restore(backup)
            successInfo = "lc.settings.restoreAppComplete".loc
            successShow = true
        } catch {
            errorInfo = "lc.settings.restoreAppFailed".loc
            errorShow = true
        }
        pendingRestore = nil
    }

    private func askDelete(_ backup: LCAppBackup.BackupInfo) async {
        pendingRestore = nil
        pendingDelete = backup
        guard let ok = await confirmAlert.open(), ok else {
            pendingDelete = nil
            return
        }
        do {
            try LCAppBackup.deleteBackup(backup)
            backups = LCAppBackup.listBackups()
        } catch {
            errorInfo = error.localizedDescription
            errorShow = true
        }
        pendingDelete = nil
    }
}
