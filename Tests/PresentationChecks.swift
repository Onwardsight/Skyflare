// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only
// Run on a Mac with a display. Uses only app-owned views and synthetic instructions.
import SwiftUI
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

@main struct PresentationChecks {
  @MainActor static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let screen = NSScreen.main!
    let bounds = CGRect(x: 0, y: 0, width: 900, height: 600)
    let target = CGRect(x: 830, y: 490, width: 60, height: 42)
    let size = CGSize(width: 260, height: 90)
    let a = AnnotationEngine.place(size, by: target, in: bounds, avoiding: [])
    let b = AnnotationEngine.place(size, by: target, in: bounds, avoiding: [a])
    precondition(bounds.contains(a) && bounds.contains(b) && !a.intersects(target) && !a.intersects(b))
    // Oversized note and long code are clamped inside the display and capped in lines.
    let oversized = AnnotationEngine.place(CGSize(width: 5000, height: 5000), by: target, in: bounds, avoiding: [])
    precondition(oversized.width <= bounds.width && oversized.height <= bounds.height && bounds.contains(oversized))
    let longCode = "func build() {\n" + (0..<40).map { "  let value\($0) = compute(\($0), with: [1, 2, 3])" }.joined(separator: "\n") + "\n}"
    let wrapped = AnnotationEngine.wrapCode(longCode, columns: 46, maxLines: 12)
    precondition(wrapped.truncated && wrapped.text.split(separator: "\n").count == 12)
    precondition(wrapped.text.split(separator: "\n").allSatisfy { $0.count <= 46 })
    let longLabel = "**Save a copy**\n```\n" + longCode + "\n```\nThis keeps the original file and writes the changes to a new copy."
    let noteHost = NSHostingView(rootView: AnnotationText(value: longLabel, accent: SkyMotion.lime).frame(width: 320))
    let noteSize = noteHost.fittingSize
    // At 320 pt, several logical lines wrap again. The visual cap must still fit the card.
    precondition(noteSize.width <= 321 && noteSize.height < 400 && noteSize.height > 60)

    let panel = HUDPanel()
    panel.show()
    defer { panel.orderOut(nil) }
    func pump(_ seconds: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }
    if let movie = OnboardingMedia.url("SkydiveWelcome", "mov") {
      let host = PlayerHostView()
      var failed = false
      let markFailed = { DispatchQueue.main.async { failed = true } }
      host.configure(url: movie, failure: markFailed)
      let missing = movie.deletingLastPathComponent().appendingPathComponent("missing-fixture.mov")
      NotificationCenter.default.post(
        name: AVPlayerItem.failedToPlayToEndTimeNotification, object: AVPlayerItem(url: missing))
      pump(0.1)
      precondition(!failed, "An unrelated player must not trigger welcome fallback")
      host.stop()
      host.configure(url: missing, failure: markFailed)
      let deadline = Date(timeIntervalSinceNow: 3)
      while !failed && Date() < deadline { pump(0.05) }
      precondition(failed, "A failed load must trigger welcome fallback")
      host.stop()
      print("PASS welcome failure isolation and load fallback")
    }
    let clock = SkyFrames()
    var stamps: [Double] = []
    clock.start(on: screen) { stamp in stamps.append(stamp); return stamps.count < 12 }
    pump(0.6)
    guard !stamps.isEmpty else {
      print("SKIP no display refresh available")
      return
    }
    precondition(stamps.count == 12 && zip(stamps, stamps.dropFirst()).allSatisfy { $0 < $1 })
    print("DisplayLink 12 ticks", stamps.last! - stamps.first!, "s")
    var stale = false
    clock.start(on: screen) { _ in stale = true; return true }
    clock.stop()
    pump(0.1)
    precondition(!stale)
    let states: [(ComposerPhase,String)] = [
      (.idle,"就绪"), (.composing,"就绪"), (.listening,"正在聆听"), (.observing,"正在观察屏幕"),
      (.thinking,"正在思考"), (.executing,"正在打开 Safari"), (.awaitingApproval,"等待确认"),
      (.paused,"已暂停"), (.completed,"已完成"), (.interrupted,"已让权"), (.error,"未完成")]
    let top = panel.frame.maxY
    for (phase,status) in states {
      let active = [ComposerPhase.thinking,.observing,.executing,.awaitingApproval,.paused].contains(phase)
      let snapshot = HUDStateSnapshot(input: phase == .composing ? "帮我打开 Safari，查找今天的天气" : "",
        status: status, running: active, paused: phase == .paused, listening: phase == .listening,
        manualAnnotate: false, mode: .drive, logs: [status], awaitingApproval: phase == .awaitingApproval)
      panel.update(snapshot)
      pump(0.38)
      precondition(panel.viewModel.phase == phase && abs(panel.frame.maxY - top) <= 1)
      if CommandLine.arguments.count == 2 && [.composing,.executing,.paused].contains(phase) {
        let view = panel.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(phase).png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
      }
    }
    panel.orderOut(nil)
    if CommandLine.arguments.count == 2 {
      let dir = URL(fileURLWithPath: CommandLine.arguments[1])
      func record(_ view: NSView, name: String) throws -> Data {
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = rep.representation(using: .png, properties: [:])!
        try data.write(to: dir.appendingPathComponent(name + ".png"))
        return data
      }
      let host = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 600, height: 620),
                         styleMask: [.nonactivatingPanel, .titled], backing: .buffered, defer: false)
      host.isReleasedWhenClosed = false
      host.title = "Skyflare · UI Test"
      host.center()
      let welcome = NSHostingView(rootView: FlareWelcome(begin: {}, preview: {}, waitsForVisibleActivation: false).frame(width: 600, height: 620))
      host.contentView = welcome
      host.appearance = NSAppearance(named: .aqua)
      host.orderFrontRegardless()
      // Capture this app-owned NSView only. Preserve actual frame spacing during export.
      let start = CACurrentMediaTime()
      var frames: [(Double, CGImage)] = []
      while CACurrentMediaTime() - start < 1.95 {
        pump(1.0 / 30.0)
        let rep = welcome.bitmapImageRepForCachingDisplay(in: welcome.bounds)!
        welcome.cacheDisplay(in: welcome.bounds, to: rep)
        frames.append((CACurrentMediaTime() - start, rep.cgImage!))
      }
      let output = dir.appendingPathComponent("welcome.gif")
      let gif = CGImageDestinationCreateWithURL(output as CFURL, UTType.gif.identifier as CFString,
                                                frames.count, nil)!
      CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary:
        [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
      for (index, frame) in frames.enumerated() {
        let delay = index + 1 == frames.count ? 1.5 : frames[index+1].0 - frame.0
        CGImageDestinationAddImage(gif, frame.1, [kCGImagePropertyGIFDictionary:
          [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
      }
      precondition(CGImageDestinationFinalize(gif))
      print("Captured welcome", frames.count, "frames in", frames.last!.0, "seconds")
      _ = try record(welcome, name: "welcome")
      host.appearance = NSAppearance(named: .darkAqua)
      pump(0.25)
      _ = try record(welcome, name: "welcome-dark")
      let first = frames.first!.1, last = frames.last!.1
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        precondition(!CFEqual(first.dataProvider!.data!, last.dataProvider!.data!), "opening sequence should animate")
      }
      let control = Control()
      let console = NSHostingView(rootView: SettingsViews(c: control).frame(width: 960, height: 640))
      host.setContentSize(NSSize(width: 960, height: 640))
      host.contentView = console
      host.center()
      for dark in [false, true] {
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        pump(0.55)
        _ = try record(console, name: dark ? "workspace-dark" : "workspace-light")
      }

      // Annotation with a long code block: bounded width and capped lines.
      let noteView = NSHostingView(rootView:
        ZStack {
          LinearGradient(colors: [Color(red: 0.08, green: 0.11, blue: 0.24), Color(red: 0.3, green: 0.28, blue: 0.52)], startPoint: .top, endPoint: .bottom)
          AnnotationText(value: longLabel, accent: SkyMotion.lime).frame(width: 320)
        }.frame(width: 460, height: 520).environment(\.colorScheme, .dark))
      host.appearance = NSAppearance(named: .darkAqua)
      host.setContentSize(NSSize(width: 460, height: 520))
      host.contentView = noteView
      host.center()
      pump(0.4)
      _ = try record(noteView, name: "annotation-long-code")

      // Onboarding pages (all local; permissions/microphone are never triggered by renders).
      func page<Content: View>(_ content: Content) -> AnyView {
        AnyView(
          ZStack {
            OnboardingSky()
            content
          }
          .frame(width: 900, height: 680)
          .environment(\.colorScheme, .dark))
      }
      let pages: [(String, AnyView, Double)] = [
        ("onboarding-welcome", page(OnboardingWelcomePage(begin: {}, preview: {})), 0.9),
        ("onboarding-shortcut", page(KeyboardShortcutPage(c: control).padding(18)), 0.5),
        ("onboarding-account", page(OnboardingAccountPage(c: control).padding(16)), 0.7),
        ("onboarding-microphone", page(OnboardingMicrophonePage(continueWithoutVoice: {}).padding(22)), 0.4),
        ("onboarding-finish", page(OnboardingFinishPage(c: control, open: {})), 0.9),
        ("onboarding-opening", page(OpeningLauncherPage()), 0.8),
        ("onboarding-expense", page(ExpenseFormPracticeView(done: .constant(false)).padding(16)), 0.4),
        ("onboarding-calendar", page(ScheduleMeetingPracticeView(done: .constant(false)).padding(16)), 0.4),
        ("onboarding-podcast", page(PodcastTrimPracticeView(done: .constant(false)).padding(16)), 0.8),
        ("onboarding-duplicates", page(RemoveDuplicatesPracticeView(done: .constant(false)).padding(16)), 0.4),
      ]
      host.appearance = NSAppearance(named: .darkAqua)
      host.setContentSize(NSSize(width: 900, height: 680))
      for (name, view, wait) in pages {
        let hosting = NSHostingView(rootView: view)
        host.contentView = hosting
        host.center()
        pump(wait)
        _ = try record(hosting, name: name)
      }
      host.orderOut(nil)
      print("Captured \(pages.count) onboarding pages and long annotation")
    }
    print("PASS 11 phases, top anchor, annotation layout, long code bounds, display clock, cancellation")
  }
}
