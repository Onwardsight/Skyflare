// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

@main struct Lite: App {
  @StateObject private var control = Control()
  @Environment(\.openWindow) private var openWindow
  var body: some Scene {
    Window("Skyflare 设置", id: "main") {
      SettingsShell(c: control)
    }
    .defaultSize(width: 540, height: 450)
    .windowResizability(.contentSize)
    Window("关于 \(AppBranding.displayName)", id: "about") {
      AboutView()
        .frame(width: 480, height: 460)
    }
    .windowResizability(.contentSize)
    Settings {
      SettingsViews(c: control)
    }
    .commands {
      CommandGroup(replacing: .appInfo) {
        Button("关于 \(AppBranding.displayName)") {
          openWindow(id: "about")
        }
      }
    }
  }
}

private struct SettingsShell: View {
  @ObservedObject var c: Control

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Label(c.status, systemImage: c.running ? "clock" : "circle.fill")
          .font(.callout)
          .foregroundStyle(c.running ? Color.accentColor : .secondary)
        Spacer()
        Button {
          c.hud?.toggle()
        } label: {
          Label("显示/隐藏悬浮条 (⌃空格)", systemImage: "capsule")
        }
        if c.running {
          Button(role: .destructive) {
            c.stop()
          } label: {
            Label("停止", systemImage: "stop.fill")
          }
        }
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      Divider()
      SettingsViews(c: c)
    }
    .frame(width: 540, height: 440)
    .onAppear {
      c.mountHUD {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first(where: { $0.title == "Skyflare 设置" || $0.canBecomeMain })?
          .makeKeyAndOrderFront(nil)
      }
    }
    .onChange(of: c.snapshot, initial: true) { _, value in c.hud?.update(value) }
    .onReceive(NotificationCenter.default.publisher(for: .toggleHUD)) { _ in c.hud?.toggle() }
    .onReceive(NotificationCenter.default.publisher(for: .emergency)) { _ in c.stop() }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in c.permissions() }
  }
}
