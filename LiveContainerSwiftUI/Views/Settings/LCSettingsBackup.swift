//
//  LCSettingsBackup.swift
//  LiveContainerSwiftUI
//
//  Back up / restore the settings added in v2 (gestures, keep-alive,
//  keychain bridge, notifications, power saving, pinned apps, source
//  refresh, signing app). Only those keys are touched: no certificates,
//  no keychain contents, no app data, and no other @AppStorage keys.
//
//  The file format is a plain JSON dictionary, one entry per key:
//  { "key": <bool | number | string | [string]>, ... }.
//  Restore ignores unknown keys and entries of the wrong type, so a
//  hand-edited or older backup cannot corrupt unrelated settings.
//

import Foundation

enum LCSettingsBackup {
    // Keys are split by the UserDefaults suite they live in.
    private static let boolKeysStandard: [String] = [
        "LCEdgeSwipeLeftHanded",
        "LCEdgeSwipeEnabled",
        "LCEdgeGesturesEnabled",
        "LCAutoRefreshSources",
        // v14: windows open maximised by default (standard suite,
        // like the other @AppStorage keys without a store).
        "LCLaunchMultitaskMaximized",
    ]
    private static let boolKeysAppGroup: [String] = [
        "LCKeepAliveEnabled",
        "LCKeychainBridgeEnabled",
        "LCForwardGuestNotifications",
        "LCMinimizePowerSaving",
        "LCHideDock",
        "LCMaximizeCollapseDock",
        "LCRememberWindowPosition",
        "LCAdaptiveWindowScale",
    ]
    private static let doubleKeysStandard: [String] = [
        "LCEdgeSwipeThreshold",
    ]
    private static let doubleKeysAppGroup: [String] = [
        "LCDefaultWindowScale",
        // v14: taskbar width (App Group suite).
        "LCTaskbarWidth",
    ]
    private static let stringKeysStandard: [String] = [
        "LCEdgeSwipeVerticalZone",
        // v28: Dock-edge presentation (cards / taskbar).
        "LCEdgeDockGestureStyle",
    ]
    private static let stringKeysAppGroup: [String] = [
        "LCSigningApp",
    ]
    private static let stringArrayKeysAppGroup: [String] = [
        "LCPinnedApps",
    ]

    static let backupFileName = "LiveContainer-Settings-Backup.json"

    private static func readAll() -> [String: Any] {
        var out: [String: Any] = [:]
        for key in boolKeysStandard {
            if UserDefaults.standard.object(forKey: key) != nil {
                out[key] = UserDefaults.standard.bool(forKey: key)
            }
        }
        for key in boolKeysAppGroup {
            if LCUtils.appGroupUserDefault.object(forKey: key) != nil {
                out[key] = LCUtils.appGroupUserDefault.bool(forKey: key)
            }
        }
        for key in doubleKeysStandard {
            if UserDefaults.standard.object(forKey: key) != nil {
                out[key] = UserDefaults.standard.double(forKey: key)
            }
        }
        for key in doubleKeysAppGroup {
            if LCUtils.appGroupUserDefault.object(forKey: key) != nil {
                out[key] = LCUtils.appGroupUserDefault.double(forKey: key)
            }
        }
        for key in stringKeysStandard {
            if let value = UserDefaults.standard.string(forKey: key) {
                out[key] = value
            }
        }
        for key in stringKeysAppGroup {
            if let value = LCUtils.appGroupUserDefault.string(forKey: key) {
                out[key] = value
            }
        }
        for key in stringArrayKeysAppGroup {
            if let value = LCUtils.appGroupUserDefault.array(forKey: key) as? [String] {
                out[key] = value
            }
        }
        return out
    }

    /// Writes the backup JSON to Documents and returns its URL, or nil.
    static func writeBackup() -> URL? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: readAll(), options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        guard let documentsURL = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        let url = documentsURL.appendingPathComponent(backupFileName)
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Reads a backup file and writes its known keys back. Unknown keys
    /// and wrongly typed values are skipped. Returns the number of keys
    /// applied, or throws when the file is not a valid backup.
    @discardableResult
    static func applyBackup(from url: URL) throws -> Int {
        let data = try Data(contentsOf: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "LCSettingsBackup", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Not a settings backup"])
        }
        var applied = 0
        for key in boolKeysStandard {
            if let value = json[key] as? Bool {
                UserDefaults.standard.set(value, forKey: key)
                applied += 1
            }
        }
        for key in boolKeysAppGroup {
            if let value = json[key] as? Bool {
                LCUtils.appGroupUserDefault.set(value, forKey: key)
                applied += 1
            }
        }
        for key in doubleKeysStandard {
            if let value = json[key] as? Double {
                UserDefaults.standard.set(value, forKey: key)
                applied += 1
            }
        }
        for key in doubleKeysAppGroup {
            if let value = json[key] as? Double {
                LCUtils.appGroupUserDefault.set(value, forKey: key)
                applied += 1
            }
        }
        for key in stringKeysStandard {
            if let value = json[key] as? String {
                UserDefaults.standard.set(value, forKey: key)
                applied += 1
            }
        }
        for key in stringKeysAppGroup {
            if let value = json[key] as? String {
                LCUtils.appGroupUserDefault.set(value, forKey: key)
                applied += 1
            }
        }
        for key in stringArrayKeysAppGroup {
            if let value = json[key] as? [String] {
                LCUtils.appGroupUserDefault.set(value, forKey: key)
                applied += 1
            }
        }
        return applied
    }
}
