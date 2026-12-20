// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

@main struct Lite: App {
  @StateObject private var control = Control()
  @Environment(\.openWindow) private var openWindow
  var body: some Scene {
    Window("Skyflare", id: "main") {
      RootView(c: control)
    }
    .defaultSize(width: 900, height: 620)
    .windowResizability(.contentSize)
    Window("关于 \(AppBranding.displayName)", id: "about") {
      AboutView()
        .frame(width: 480, height: 460)
    }
    .windowResizability(.contentSize)
    .commands {
      CommandGroup(replacing: .appInfo) {
        Button("关于 \(AppBranding.displayName)") {
          openWindow(id: "about")
        }
      }
    }
  }
}

/// Shows the permission onboarding until Accessibility and the real ScreenCaptureKit check
/// both pass, then switches to the sidebar main window and mounts the HUD.
struct RootView: View {
  @ObservedObject var c: Control
  @AppStorage("skyflare.intro.finished") private var finished = false
  private var ready: Bool { finished && c.permissionsReady }

  var body: some View {
    Group {
      if ready {
        SettingsViews(c: c)
      } else {
        OnboardingView(c: c)
      }
    }
    .task { c.refreshPermissions() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      c.refreshPermissions()
    }
    .onReceive(NotificationCenter.default.publisher(for: .toggleHUD)) { _ in if ready { c.hud?.toggle() } }
    .onReceive(NotificationCenter.default.publisher(for: .emergency)) { _ in c.stop() }
    .onReceive(NotificationCenter.default.publisher(for: .pauseTask)) { _ in c.pause() }
    .onReceive(NotificationCenter.default.publisher(for: .resumeTask)) { _ in c.resume() }
    .onChange(of: ready, initial: true) { _, ready in
      if ready {
        c.mountHUD {
          NSApp.activate(ignoringOtherApps: true)
          NSApp.windows.first(where: { $0.title == "Skyflare" && $0.canBecomeMain })?
            .makeKeyAndOrderFront(nil)
        }
      } else if c.hud?.isVisible == true {
        c.hud?.hide()
      }
    }
    .onChange(of: c.snapshot, initial: true) { _, value in c.hud?.update(value) }
  }
}
