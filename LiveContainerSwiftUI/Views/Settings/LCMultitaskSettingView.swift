//
//  LCMultitaskSettingView.swift
//  LiveContainer
//
//  Created by s s on 2026/3/21.
//
//  Multitask page in the enhanced build's style: a large title, a
//  "search settings" field on top, and rounded cards whose rows each
//  carry a white SF Symbol on a coloured circle (same shared UI as
//  LCSettingsView). The rows follow the enhanced build's multitask
//  page, in the same order.
//
//  New rows that upstream did not have only store a setting for now
//  (their behaviour is a later step): collapse the dock when a
//  window is maximised, hide the dock, remember window position,
//  adaptive / default window scale. The minimise auto-close rows
//  ARE wired: minimising records a timestamp, and
//  MultitaskDockManager closes windows left minimised longer than
//  the chosen time (Picture-in-Picture windows and keep-alive apps
//  are exempt). The gesture-control sub-page is
//  LCMultitaskGestureView.
//

import SwiftUI

struct LCMultitaskSettingView: View {
    @AppStorage("LCMultitaskMode", store: LCUtils.appGroupUserDefault) var multitaskMode: MultitaskMode = .virtualWindow
    @AppStorage("LCLaunchInMultitaskMode") var launchInMultitaskMode = true
    @AppStorage("LCLaunchMultitaskMaximized") var launchMultitaskMaximized = true
    @AppStorage("LCMultitaskBottomWindowBar", store: LCUtils.appGroupUserDefault) var bottomWindowBar = false
    @AppStorage("LCStageShowWindowBar", store: LCUtils.appGroupUserDefault) var stageShowWindowBar = false
    @AppStorage("LCAutoEndPiP", store: LCUtils.appGroupUserDefault) var autoEndPiP = false
    @AppStorage("LCSkipTerminatedScreen", store: LCUtils.appGroupUserDefault) var skipTerminatedScreen = false
    @AppStorage("LCRestartTerminatedApp", store: LCUtils.appGroupUserDefault) var restartTerminatedApp = false
    @AppStorage("LCMaxOneAppOnStage", store: LCUtils.appGroupUserDefault) var onlyOneAppOnStage = false
    @AppStorage("LCDockWidth", store: LCUtils.appGroupUserDefault) var dockWidth: Double = 20
    // Taskbar width (v14, E): Zoe's default 64 pt, adjustable 64-120 pt.
    @AppStorage("LCTaskbarWidth", store: LCUtils.appGroupUserDefault) var taskbarWidth: Double = 64
    @AppStorage("LCRedirectURLToHost", store: LCUtils.appGroupUserDefault) var redirectURLToHost = false

    // Minimised apps are not kept alive while this is on (v2).
    @AppStorage("LCMinimizePowerSaving", store: LCUtils.appGroupUserDefault) var minimizePowerSaving = true

    // New in this build (defaults follow the enhanced build's page).
    // Collapse the dock / hide the dock / remember window position /
    // window scale only store a setting for now; see the header note.
    @AppStorage("LCMaximizeCollapseDock", store: LCUtils.appGroupUserDefault) var collapseDockWhenMaximized = true
    @AppStorage("LCHideDock", store: LCUtils.appGroupUserDefault) var hideDock = false
    @AppStorage("LCRememberWindowPosition", store: LCUtils.appGroupUserDefault) var rememberWindowPosition = true
    @AppStorage("LCAdaptiveWindowScale", store: LCUtils.appGroupUserDefault) var adaptiveScale = true
    @AppStorage("LCDefaultWindowScale", store: LCUtils.appGroupUserDefault) var defaultScale: Double = 100
    // Minimise auto-close: wired (see MultitaskDockManager).
    @AppStorage("LCMinAutoCloseEnabled", store: LCUtils.appGroupUserDefault) var autoCloseEnabled = true
    @AppStorage("LCMinAutoCloseMinutes", store: LCUtils.appGroupUserDefault) var autoCloseMinutes: Double = 10

    @State private var searchText = ""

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

                launchSection
                dockSection
                windowGestureSection
                scaleSection
                minimizeSection

                Spacer()
                    .frame(height: 24)
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle("lc.appBanner.multitask".loc)
        .navigationBarTitleDisplayMode(.large)
    }

    // MARK: - Sections (one short ViewBuilder each)

    @ViewBuilder
    private var launchSection: some View {
        if matchesAny(["lc.settings.multitaskMode".loc,
                       "lc.settings.autoLaunchInMultitaskMode".loc,
                       "lc.settings.launchMultitaskMaximized".loc,
                       "lc.settings.onlyOneAppOnStage".loc,
                       "lc.settings.autoEndPiP".loc,
                       "lc.settings.skipTerminatedScreen".loc,
                       "lc.settings.restartTerminatedApp".loc,
                       "lc.settings.bottomWindowBar".loc,
                       "lc.settings.stageShowWindowBar".loc,
                       "lc.multitask.collapseDockWhenMaximized".loc,
                       "lc.settings.redirectURLToHost".loc]) {
            SettingsCard {
                if UIApplication.shared.supportsMultipleScenes
                    && matchesTitle("lc.settings.multitaskMode".loc) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "rectangle.on.rectangle", color: .blue)
                        Text("lc.settings.multitaskMode".loc)
                        Spacer()
                        Picker(selection: $multitaskMode) {
                            Text("lc.settings.multitaskMode.virtualWindow".loc).tag(MultitaskMode.virtualWindow)
                            Text("lc.settings.multitaskMode.nativeWindow".loc).tag(MultitaskMode.nativeWindow)
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.menu)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.settings.autoLaunchInMultitaskMode".loc) {
                    toggleRow("lc.settings.autoLaunchInMultitaskMode".loc,
                              icon: "play.fill", color: .green, isOn: $launchInMultitaskMode)
                    if multitaskMode == .virtualWindow {
                        SettingsRowDivider()
                    }
                }
                if multitaskMode == .virtualWindow {
                    if matchesTitle("lc.settings.launchMultitaskMaximized".loc) {
                        toggleRow("lc.settings.launchMultitaskMaximized".loc,
                                  icon: "arrow.up.left.and.arrow.down.right", color: .blue,
                                  isOn: $launchMultitaskMaximized)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.settings.onlyOneAppOnStage".loc) {
                        toggleRow("lc.settings.onlyOneAppOnStage".loc,
                                  icon: "macwindow", color: .purple, isOn: $onlyOneAppOnStage)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.settings.autoEndPiP".loc) {
                        toggleRow("lc.settings.autoEndPiP".loc,
                                  icon: "rectangle.on.rectangle", color: .gray, isOn: $autoEndPiP)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.settings.skipTerminatedScreen".loc) {
                        toggleRow("lc.settings.skipTerminatedScreen".loc,
                                  icon: "forward.fill", color: .gray, isOn: $skipTerminatedScreen)
                        if skipTerminatedScreen {
                            SettingsRowDivider()
                        }
                    }
                    if skipTerminatedScreen
                        && matchesTitle("lc.settings.restartTerminatedApp".loc) {
                        toggleRow("lc.settings.restartTerminatedApp".loc,
                                  icon: "arrow.counterclockwise", color: .gray,
                                  isOn: $restartTerminatedApp)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.settings.bottomWindowBar".loc) {
                        toggleRow("lc.settings.bottomWindowBar".loc,
                                  icon: "rectangle", color: .gray, isOn: $bottomWindowBar)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.settings.stageShowWindowBar".loc) {
                        toggleRow("lc.settings.stageShowWindowBar".loc,
                                  icon: "rectangle.3.group", color: .gray, isOn: $stageShowWindowBar)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.multitask.collapseDockWhenMaximized".loc) {
                        toggleRow("lc.multitask.collapseDockWhenMaximized".loc,
                                  icon: "rectangle.compress.vertical", color: .gray,
                                  isOn: $collapseDockWhenMaximized)
                        SettingsRowDivider()
                    }
                    if matchesTitle("lc.settings.redirectURLToHost".loc) {
                        toggleRow("lc.settings.redirectURLToHost".loc,
                                  icon: "link", color: .blue, isOn: $redirectURLToHost)
                    }
                }
            }
            .padding(.top, 18)
        }
    }

    @ViewBuilder
    private var dockSection: some View {
        if matchesAny(["lc.settings.dockWidth".loc,
                       "lc.settings.taskbarWidth".loc,
                       "lc.multitask.hideDock".loc]) {
            SettingsCard {
                if matchesTitle("lc.settings.dockWidth".loc) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "rectangle", color: .blue)
                            Text("lc.settings.dockWidth".loc)
                            Spacer()
                            Text("\(Int(dockWidth))px")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $dockWidth, in: 20...120) {
                            Text("lc.settings.dockWidth".loc)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    SettingsRowDivider()
                }
                // Taskbar width (v14): same slider pattern as the
                // Dock width above; slim default 80 pt, range 64-120.
                if matchesTitle("lc.settings.taskbarWidth".loc) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "sidebar.right", color: .blue)
                            Text("lc.settings.taskbarWidth".loc)
                            Spacer()
                            Text("\(Int(taskbarWidth))px")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $taskbarWidth, in: 64...120) {
                            Text("lc.settings.taskbarWidth".loc)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.multitask.hideDock".loc) {
                    toggleRow("lc.multitask.hideDock".loc,
                              icon: "eye.slash", color: .red, isOn: $hideDock)
                }
            }
            SettingsSectionFooter(text: "lc.settings.taskbarWidthFooter".loc)
            .padding(.top, 18)
        }
    }

    @ViewBuilder
    private var windowGestureSection: some View {
        if matchesAny(["lc.multitask.rememberWindowPosition".loc,
                       "lc.multitask.gestureControl".loc]) {
            SettingsSectionHeader(text: "lc.multitask.windowAndGestures".loc)
            SettingsCard {
                if matchesTitle("lc.multitask.rememberWindowPosition".loc) {
                    toggleRow("lc.multitask.rememberWindowPosition".loc,
                              icon: "clock.fill", color: .orange, isOn: $rememberWindowPosition)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.multitask.gestureControl".loc) {
                    NavigationLink {
                        LCMultitaskGestureView()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "hand.raised.fill", color: .blue)
                            Text("lc.multitask.gestureControl".loc)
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
            SettingsSectionFooter(text: "lc.multitask.windowGestureFooter".loc)
        }
    }

    @ViewBuilder
    private var scaleSection: some View {
        if matchesAny(["lc.multitask.adaptiveScale".loc,
                       "lc.multitask.defaultScale".loc]) {
            SettingsSectionHeader(text: "lc.multitask.scale".loc)
            SettingsCard {
                if matchesTitle("lc.multitask.adaptiveScale".loc) {
                    toggleRow("lc.multitask.adaptiveScale".loc,
                              icon: "rectangle.expand.vertical", color: .purple,
                              isOn: $adaptiveScale)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.multitask.defaultScale".loc) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 12) {
                            SettingsIcon(systemName: "magnifyingglass", color: .gray)
                            Text("lc.multitask.defaultScale".loc)
                            Spacer()
                            Text("\(Int(defaultScale))%")
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $defaultScale, in: 50...200, step: 5) {
                            Text("lc.multitask.defaultScale".loc)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }
            SettingsSectionFooter(text: "lc.multitask.scaleFooter".loc)
        }
    }

    @ViewBuilder
    private var minimizeSection: some View {
        if matchesAny(["lc.multitask.minimizeToBackground".loc,
                       "lc.multitask.autoCloseEnabled".loc,
                       "lc.multitask.autoCloseMinutes".loc]) {
            SettingsSectionHeader(text: "lc.multitask.minimizePowerSaving".loc)
            SettingsCard {
                if matchesTitle("lc.multitask.minimizeToBackground".loc) {
                    toggleRow("lc.multitask.minimizeToBackground".loc,
                              icon: "moon.fill", color: .purple, isOn: $minimizePowerSaving)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.multitask.autoCloseEnabled".loc) {
                    toggleRow("lc.multitask.autoCloseEnabled".loc,
                              icon: "timer", color: .red, isOn: $autoCloseEnabled)
                    SettingsRowDivider()
                }
                if matchesTitle("lc.multitask.autoCloseMinutes".loc) {
                    HStack(spacing: 12) {
                        SettingsIcon(systemName: "clock.fill", color: .orange)
                        Text("lc.multitask.autoCloseMinutes".loc)
                        Spacer()
                        Picker(selection: $autoCloseMinutes) {
                            ForEach([10.0, 30.0, 60.0], id: \.self) { minutes in
                                Text("lc.multitask.minutes %lld".localizeWithFormat(Int(minutes)))
                                    .tag(minutes)
                            }
                        } label: {
                            EmptyView()
                        }
                        .pickerStyle(.menu)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
            }
            SettingsSectionFooter(text: "lc.multitask.minimizeFooter".loc)
        }
    }

    // MARK: - Row helpers

    private func toggleRow(_ title: String, icon: String, color: Color,
                           isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            SettingsIcon(systemName: icon, color: color)
            Text(title)
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
