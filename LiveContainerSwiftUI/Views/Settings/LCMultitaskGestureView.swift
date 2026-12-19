//
//  LCMultitaskGestureView.swift
//  LiveContainerSwiftUI
//
//  The "Gesture Control" sub-page of the multitask settings, in the
//  same card style as the settings pages. Two independent edge
//  gestures, each with its own switch. Sensitivity is a three-level
//  menu (low / medium / high), NOT a slider. Since v10 it REALLY
//  scales the trigger distances (rea report §6.3: the enhanced
//  build's own sensitivity menu is a fake — its engine never reads
//  the stored value; ours does):
//
//    low    = trigger distances x1.5 (hardest to trigger)
//    medium = trigger distances x1.0 (the enhanced build's values)
//    high   = trigger distances x0.75 (easiest to trigger)
//
//  The live trigger distances (before scaling) come from the
//  enhanced build: toggle inward 24 pt / outward 6 pt, taskbar
//  inward 30 pt; the end classifier uses 44 / 8 / 44 pt. The edge
//  zone is 44 pt; the vertical trigger band defaults to y 55%-93%.
//
//  All four directions follow the left-handed mirror: with
//  "left-handed gestures" on, every left/right direction below is
//  swapped, and the footnotes switch to the left-handed wording.
//  The mirror is OUR OWN — the enhanced build has no left-handed
//  mode; its default (left = panels, right = switching) is what
//  we mirror.
//
//  Wiring: both gestures are wired — Show-Desktop toggle and the
//  taskbar (each with its own switch and sensitivity). The
//  Sources-panel gesture and the hide-Dock gesture were removed
//  in v14: the Sources list is still in Settings, and the Dock is
//  hidden only by the direct 隐藏快捷栏 switch (v5 decision).
//
//  v14: the switch edge is no longer previous/next cycling — one
//  swipe minimizes all windows (back to the grid home) and the
//  next restores the last window, like Windows "Show Desktop",
//  with a medium haptic both ways. The old drag-to-edge = next
//  rule is gone with the cycle.
//

import SwiftUI

struct LCMultitaskGestureView: View {
    // Left-handed mirror: every left/right direction on this page
    // follows this switch (same key as the App Settings page).
    @AppStorage("LCEdgeSwipeLeftHanded") var leftHanded = true

    // Master switch (v13, bead-plugin conflict): when OFF, all
    // built-in edge gestures are disabled and the edge belongs to
    // the bead plugin. The three switches below stay as finer
    // controls while this is ON.
    @AppStorage("LCEdgeGesturesEnabled") var builtInGesturesEnabled = true

    // Show-Desktop toggle (v14): wired to the edge swipe (master
    // switch + threshold, shared with the App Settings page). The
    // old previous/next cycle is gone.
    @AppStorage("LCEdgeSwipeEnabled") var switchAppEnabled = true
    @AppStorage("LCEdgeSwipeThreshold") var switchAppThreshold: Double = 40

    // Vertical trigger band for ALL edge gestures (shared setting;
    // the 20 pt edge-origin zone itself is fixed, not a setting).
    @AppStorage("LCEdgeSwipeVerticalZone") var triggerZone = "lower"

    // Dock-edge presentation (v28): system-style cards by default,
    // original taskbar still selectable. Read live by
    // LCEdgeGestureManager and mirrored to guest processes.
    @AppStorage("LCEdgeDockGestureStyle") var dockGestureStyle = "stage"

    // Taskbar (Dock) gesture (v16): the Dock has NO switch and NO
    // sensitivity of its own — it uses the ORIGINAL Dock's edge
    // swipe (UIScreenEdgePanGestureRecognizer, 30 pt of horizontal
    // travel, no band, no sensitivity). The master 内置手势 switch
    // above disables it along with every other built-in edge
    // gesture. (v14: the Sources-panel gesture and the hide-Dock
    // gesture are gone — no settings rows for them any more. The
    // Sources list itself is still in Settings; the Dock is hidden
    // only by the 隐藏快捷栏 switch in the multitask page.)
    // (The old LCPanelGestureApp switch + LCPanelGestureAppSensitivity
    // menu are deleted with the LCPanelView panel in v16 — nothing
    // reads them any more, and a switch nothing reads is a fake
    // switch.)

    @State private var searchText = ""

    private func matchesTitle(_ title: String) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        return title.localizedCaseInsensitiveContains(query)
    }

    private func matchesAny(_ titles: [String]) -> Bool {
        titles.contains { matchesTitle($0) }
    }

    // Sensitivity level <-> travel distance (pt).
    private static func level(for threshold: Double) -> String {
        if threshold >= 80 { return "low" }
        if threshold <= 40 { return "high" }
        return "medium"
    }

    private static func threshold(for level: String) -> Double {
        switch level {
        case "low": return 80
        case "high": return 40
        default: return 60
        }
    }

    private var switchAppLevel: Binding<String> {
        Binding(
            get: { Self.level(for: switchAppThreshold) },
            set: { switchAppThreshold = Self.threshold(for: $0) }
        )
    }

    // Vertical trigger band <-> stored value ("full" / "middle" /
    // "lower"; anything else normalises to "middle").
    private static func zoneLevel(for value: String) -> String {
        switch value {
        case "full", "lower", "quarter": return value
        default: return "middle"
        }
    }

    private var triggerZoneLevel: Binding<String> {
        Binding(
            get: { Self.zoneLevel(for: triggerZone) },
            set: { triggerZone = Self.zoneLevel(for: $0) }
        )
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                SettingsSearchField(text: $searchText)

                masterToggleSection
                directionSection
                triggerZoneSection
                appPanelSection
                switchAppSection

                Spacer()
                    .frame(height: 24)
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle("lc.multitask.gestureControl".loc)
        .navigationBarTitleDisplayMode(.large)
    }

    // MARK: - Sections (one short ViewBuilder each)

    @ViewBuilder
    private var masterToggleSection: some View {
        if matchesTitle("lc.gesture.builtInGestures".loc) {
            SettingsCard {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "hand.draw", color: .blue)
                    Text("lc.gesture.builtInGestures".loc)
                    Spacer()
                    Toggle("", isOn: $builtInGesturesEnabled)
                        .labelsHidden()
                        .onChange(of: builtInGesturesEnabled) { _ in
                            // v13: apply the master switch immediately —
                            // installIfNeeded uninstalls every recognizer
                            // when off, re-installs them when on.
                            LCEdgeGestureManager.shared.installIfNeeded()
                        }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .padding(.top, 18)
            SettingsSectionFooter(text: "lc.gesture.builtInGesturesDesc".loc)
        }
    }

    @ViewBuilder
    private var directionSection: some View {
        if matchesTitle("lc.settings.leftHandedGestures".loc) {
            SettingsCard {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "hand.point.up.left", color: .blue)
                    Text("lc.settings.leftHandedGestures".loc)
                    Spacer()
                    Toggle("", isOn: $leftHanded)
                        .labelsHidden()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
            .padding(.top, 18)
            SettingsSectionFooter(text: "lc.settings.leftHandedGesturesDesc".loc)
        }
    }

    @ViewBuilder
    private var triggerZoneSection: some View {
        if matchesAny(["lc.gesture.triggerZone".loc,
                       "lc.gesture.triggerZoneFull".loc,
                       "lc.gesture.triggerZoneMiddle".loc,
                       "lc.gesture.triggerZoneLower".loc]) {
            SettingsSectionHeader(text: "lc.gesture.triggerZone".loc)
            SettingsCard {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "arrow.left.to.line", color: .gray)
                    Text("lc.gesture.triggerZone".loc)
                    Spacer()
                    Picker(selection: triggerZoneLevel) {
                        Text("lc.gesture.triggerZoneFull".loc).tag("full")
                        Text("lc.gesture.triggerZoneMiddle".loc).tag("middle")
                        Text("lc.gesture.triggerZoneLower".loc).tag("lower")
                        Text("lc.gesture.triggerZoneQuarter".loc).tag("quarter")
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.menu)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            SettingsSectionFooter(text: "lc.gesture.triggerZoneDesc".loc)
        }
    }

    @ViewBuilder
    private var appPanelSection: some View {
        // v28: the Dock edge opens either the system-style card
        // switcher (default) or the original taskbar. The gesture
        // itself still has no sensitivity setting — fixed 30 pt,
        // lower half only — only its presentation is selectable.
        if matchesAny(["lc.gesture.appPanel".loc,
                       "lc.gesture.appPanelStyle".loc,
                       "lc.gesture.appPanelStyleCards".loc,
                       "lc.gesture.appPanelStyleIPad".loc,
                       "lc.gesture.appPanelStyleTaskbar".loc]) {
            SettingsSectionHeader(text: "lc.gesture.appPanel".loc)
            SettingsCard {
                HStack(spacing: 12) {
                    SettingsIcon(systemName: "rectangle.on.rectangle", color: .blue)
                    Text("lc.gesture.appPanelStyle".loc)
                    Spacer()
                    Picker(selection: $dockGestureStyle) {
                        Text("lc.gesture.appPanelStyleCards".loc).tag("cards")
                        Text("lc.gesture.appPanelStyleIPad".loc).tag("stage")
                        Text("lc.gesture.appPanelStyleTaskbar".loc).tag("taskbar")
                    } label: {
                        EmptyView()
                    }
                    .pickerStyle(.menu)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
            SettingsSectionFooter(text: dockGestureStyle == "cards"
                ? (leftHanded
                    ? "lc.gesture.appPanelCardsDescLeft".loc
                    : "lc.gesture.appPanelCardsDesc".loc)
                : dockGestureStyle == "stage"
                ? (leftHanded
                    ? "lc.gesture.appPanelIPadDescLeft".loc
                    : "lc.gesture.appPanelIPadDesc".loc)
                : (leftHanded
                    ? "lc.gesture.appPanelDescLeft".loc
                    : "lc.gesture.appPanelDesc".loc))
        }
    }

    @ViewBuilder
    private var switchAppSection: some View {
        if matchesAny(["lc.gesture.switchApp".loc,
                       "lc.gesture.sensitivity".loc]) {
            SettingsSectionHeader(text: "lc.gesture.switchApp".loc)
            SettingsCard {
                if matchesTitle("lc.gesture.switchApp".loc) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "arrow.left.and.right", color: .green)
                        Text("lc.gesture.switchApp".loc)
                        Spacer()
                        Toggle("", isOn: $switchAppEnabled)
                            .labelsHidden()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.gesture.sensitivity".loc) {
                    sensitivityRow(selection: switchAppLevel)
                }
            }
            SettingsSectionFooter(text: leftHanded
                ? "lc.gesture.switchAppDescLeft".loc
                : "lc.gesture.switchAppDesc".loc)
        }
    }

    // MARK: - Row helpers

    private func sensitivityRow(selection: Binding<String>) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: "slider.horizontal.3", color: .gray)
            Text("lc.gesture.sensitivity".loc)
            Spacer()
            Picker(selection: selection) {
                Text("lc.gesture.sensitivityLow".loc).tag("low")
                Text("lc.gesture.sensitivityMedium".loc).tag("medium")
                Text("lc.gesture.sensitivityHigh".loc).tag("high")
            } label: {
                EmptyView()
            }
            .pickerStyle(.menu)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}
