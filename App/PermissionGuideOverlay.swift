// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

enum PermissionKind: String, Hashable {
  case accessibility, screenCapture

  var shortTitle: String { self == .accessibility ? "辅助功能" : "屏幕录制" }
  var settingsTitle: String { self == .accessibility ? "辅助功能" : "录屏与系统录音" }
}

struct PermissionAnnotation: Identifiable, Equatable {
  let id: String
  var title: String
  var lines: [String]
  var card: CGRect
  var arrowStart: CGPoint
  var arrowEnd: CGPoint
  var bend: CGFloat
  var hasArrow: Bool = true
}

@MainActor final class PermissionAnnotationModel: ObservableObject {
  @Published var annotations: [PermissionAnnotation] = []
}

/// Skydive-style annotation overlay: pure black rounded callouts with bold white text and
/// cyan curved arrows that draw themselves, anchored to real controls (the onboarding
/// "打开设置" buttons or the System Settings window) and kept floating above other apps.
struct PermissionAnnotationOverlay: View {
  @Environment(\.accessibilityReduceMotion) var still
  @ObservedObject var model: PermissionAnnotationModel

  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .topLeading) {
        Color.clear
        ForEach(model.annotations) { annotation in
          AnnotationLayer(annotation: annotation, canvas: geo.size)
            .transition(.opacity)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
      .animation(still ? nil : SkyMotion.settle, value: model.annotations)
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
  }
}

private let annotationAccent = Color(nsColor: SkyMotion.lime)

private struct AnnotationLayer: View {
  let annotation: PermissionAnnotation
  let canvas: CGSize
  @Environment(\.accessibilityReduceMotion) var still
  @State private var appeared = false

  var body: some View {
    ZStack(alignment: .topLeading) {
      if annotation.hasArrow {
        CurvedArrowShape(start: annotation.arrowStart, end: annotation.arrowEnd, bend: annotation.bend)
          .trim(from: 0, to: appeared ? 1 : 0)
          .stroke(annotationAccent, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
          .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
        ArrowHeadShape(start: annotation.arrowStart, end: annotation.arrowEnd, bend: annotation.bend)
          .fill(annotationAccent)
          .opacity(appeared ? 1 : 0)
          .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
      }
      AnnotationCard(annotation: annotation)
        .frame(width: annotation.card.width, height: annotation.card.height, alignment: .leading)
        .position(x: annotation.card.midX, y: annotation.card.midY)
        .scaleEffect(appeared ? 1 : 0.86, anchor: anchorUnit)
        .opacity(appeared ? 1 : 0)
    }
    .onAppear {
      withAnimation(still ? nil : SkyMotion.settle) { appeared = true }
    }
  }

  private var anchorUnit: UnitPoint {
    if annotation.arrowStart.x >= annotation.card.midX { return .trailing }
    if annotation.arrowStart.x <= annotation.card.minX { return .leading }
    return annotation.arrowStart.y >= annotation.card.midY ? .bottom : .top
  }
}

private struct AnnotationCard: View {
  let annotation: PermissionAnnotation

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(annotation.title)
        .font(.system(size: 22, weight: .bold))
      ForEach(Array(annotation.lines.enumerated()), id: \.offset) { _, line in
        Text(line)
          .font(.system(size: 18, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .foregroundStyle(.primary)
    .padding(.horizontal, 18)
    .padding(.vertical, 14)
    .frame(width: annotation.card.width, height: annotation.card.height, alignment: .leading)
    .modifier(Frost(radius: 18))
  }
}

fileprivate func arrowControlPoints(start: CGPoint, end: CGPoint, bend: CGFloat) -> (CGPoint, CGPoint) {
  let dx = end.x - start.x
  let dy = end.y - start.y
  let length = max(hypot(dx, dy), 1)
  let nx = -dy / length
  let ny = dx / length
  let c1 = CGPoint(x: start.x + dx * 0.34 + nx * bend, y: start.y + dy * 0.34 + ny * bend)
  let c2 = CGPoint(x: start.x + dx * 0.72 + nx * bend, y: start.y + dy * 0.72 + ny * bend)
  return (c1, c2)
}

private struct CurvedArrowShape: Shape {
  var start: CGPoint
  var end: CGPoint
  var bend: CGFloat

  func path(in rect: CGRect) -> Path {
    let (c1, c2) = arrowControlPoints(start: start, end: end, bend: bend)
    var path = Path()
    path.move(to: start)
    path.addCurve(to: end, control1: c1, control2: c2)
    return path
  }
}

private struct ArrowHeadShape: Shape {
  var start: CGPoint
  var end: CGPoint
  var bend: CGFloat

  func path(in rect: CGRect) -> Path {
    let (_, c2) = arrowControlPoints(start: start, end: end, bend: bend)
    let dx = end.x - c2.x
    let dy = end.y - c2.y
    let length = max(hypot(dx, dy), 0.001)
    let ux = dx / length
    let uy = dy / length
    let base = CGPoint(x: end.x - ux * 13, y: end.y - uy * 13)
    let px = -uy
    let py = ux
    var path = Path()
    path.move(to: end)
    path.addLine(to: CGPoint(x: base.x + px * 6, y: base.y + py * 6))
    path.addLine(to: CGPoint(x: base.x - px * 6, y: base.y - py * 6))
    path.closeSubpath()
    return path
  }
}

/// Owns the full-screen click-through annotation window. All cards/arrows follow the real
/// windows on screen; nothing is interactive in the overlay itself.
@MainActor final class PermissionGuideWindow: NSObject {
  static let shared = PermissionGuideWindow()

  private let model = PermissionAnnotationModel()
  private var overlay: NSPanel?
  private var timer: Timer?
  private weak var control: Control?
  private var enabled = false
  private var activeKind: PermissionKind = .screenCapture
  private var anchors: [PermissionKind: CGRect] = [:]

  /// Called when a button opens System Settings so annotations describe the right pane.
  func noteOpened(_ kind: PermissionKind) {
    activeKind = kind
  }

  /// Button frames inside the onboarding content, in content top-left coordinates.
  func updateAnchors(_ new: [PermissionKind: CGRect]) {
    anchors = new
  }

  func update(control: Control, visible: Bool) {
    self.control = control
    if !visible {
      enabled = false
      stopTimer()
      overlay?.orderOut(nil)
      setAnnotations([])
      return
    }
    enabled = true
    ensureOverlay()
    startTimer()
    refresh()
  }

  private func ensureOverlay() {
    if overlay != nil { return }
    guard let screen = NSScreen.main else { return }
    let panel = NSPanel(
      contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.title = "Skyflare Annotations"
    let host = NSHostingView(rootView: PermissionAnnotationOverlay(model: model))
    host.frame = NSRect(origin: .zero, size: screen.frame.size)
    panel.contentView = host
    panel.orderFrontRegardless()
    overlay = panel
  }

  private func startTimer() {
    guard timer == nil else { return }
    let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  private func stopTimer() {
    timer?.invalidate()
    timer = nil
  }

  private func setAnnotations(_ new: [PermissionAnnotation]) {
    if new == model.annotations { return }
    model.annotations = new
  }

  private func refresh() {
    guard enabled, let control else { return }
    let axOK = control.ax
    let screenOK = control.screenCaptureStatus.ok
    if axOK && screenOK {
      setAnnotations([])
      overlay?.orderOut(nil)
      return
    }
    ensureOverlay()
    guard let screen = NSScreen.main else { return }
    let screenSize = screen.frame.size
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screenSize.height
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    let frames = targetFrames()
    var result: [PermissionAnnotation] = []

    if front == "com.apple.systempreferences", let cg = frames.settings {
      let rect = localRect(cg, screen: screen, primaryHeight: primaryHeight)
      let kind: PermissionKind = {
        if (kindMissing(activeKind, axOK: axOK, screenOK: screenOK)) { return activeKind }
        return axOK ? .screenCapture : .accessibility
      }()
      result = annotationsForSettings(kind: kind, window: rect, screenSize: screenSize)
    }

    setAnnotations(result)
    if result.isEmpty {
      overlay?.orderOut(nil)
    } else {
      overlay?.orderFrontRegardless()
    }
  }

  private func kindMissing(_ kind: PermissionKind, axOK: Bool, screenOK: Bool) -> Bool {
    kind == .accessibility ? !axOK : !screenOK
  }

  private func annotationsForSettings(
    kind: PermissionKind, window: CGRect, screenSize: CGSize
  ) -> [PermissionAnnotation] {
    var lines = ["打开 Skyflare 的开关", "没有条目时点 “+” 添加"]
    var target = CGPoint(
      x: window.minX + window.width * 0.62,
      y: window.minY + min(window.height * 0.30, 230))
    if let found = settingsControlTarget(kind: kind) {
      target = found.point
      lines = found.lines
    }
    var reserved: [CGRect] = []
    let size = CGSize(width: 380, height: cardHeight(lineCount: lines.count))
    let card = placeCard(
      target: target, window: window, screenSize: screenSize, size: size, reserved: &reserved)
    return [
      annotation(
        id: "settings-\(kind.rawValue)", title: kind.settingsTitle, lines: lines, card: card,
        target: target, hasArrow: true)
    ]
  }

  /// When Accessibility is already granted, read System Settings' own AX tree to point at the
  /// real "+" button or the Skyflare toggle instead of a generic list position.
  private func settingsControlTarget(
    kind: PermissionKind
  ) -> (point: CGPoint, lines: [String])? {
    guard AXIsProcessTrusted(),
      let app = NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.apple.systempreferences").first
    else { return nil }
    let appRef = AXUIElementCreateApplication(app.processIdentifier)
    guard let rawWindow = appRef.read("AXFocusedWindow"), CFGetTypeID(rawWindow) == AXUIElementGetTypeID()
    else { return nil }
    let focused = rawWindow as! AXUIElement
    var stack: [(AXUIElement, Int)] = [(focused, 0)]
    var visited = 0
    var toggle: CGRect?
    var addButton: CGRect?
    while !stack.isEmpty, visited < 600 {
      let (element, depth) = stack.removeLast()
      visited += 1
      let role = element.str("AXRole")
      let labels =
        element.str("AXTitle") + " " + element.str("AXDescription") + " "
        + element.str("AXIdentifier")
      if role == "AXCheckBox" || role == "AXSwitch" {
        if labels.localizedCaseInsensitiveContains("skyflare"), let rect = axFrame(element) {
          toggle = rect
        }
      }
      if role == "AXButton" {
        let t = element.str("AXTitle") + " " + element.str("AXDescription")
        if (t.contains("添加") || t.contains("Add") || t.hasSuffix("+")), let rect = axFrame(element) {
          if addButton == nil { addButton = rect }
        }
      }
      if depth < 9, let children = element.read("AXChildren") as? [AXUIElement] {
        for child in children { stack.append((child, depth + 1)) }
      }
    }
    if let toggle {
      return (
        CGPoint(x: toggle.midX, y: toggle.midY),
        ["打开 Skyflare 的开关", "打开后回到 Skyflare 重新检测"]
      )
    }
    if let addButton {
      return (
        CGPoint(x: addButton.midX, y: addButton.midY),
        ["点 “+” 添加当前 Skyflare", "然后打开它的开关"]
      )
    }
    return nil
  }

  private func axFrame(_ element: AXUIElement) -> CGRect? {
    guard let position = element.read("AXPosition"), CFGetTypeID(position) == AXValueGetTypeID(),
      let size = element.read("AXSize"), CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var value = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
      AXValueGetValue(size as! AXValue, .cgSize, &value), value.width > 0, value.height > 0
    else { return nil }
    return CGRect(origin: point, size: value)
  }

  private func annotation(
    id: String, title: String, lines: [String], card: CGRect, target: CGPoint,
    hasArrow: Bool = true
  ) -> PermissionAnnotation {
    let start = arrowStart(card: card, target: target)
    let dx = target.x - start.x
    let dy = target.y - start.y
    let bend: CGFloat = abs(dx) > abs(dy) ? (dy >= 0 ? 42 : -42) : (dx >= 0 ? 42 : -42)
    return PermissionAnnotation(
      id: id, title: title, lines: lines, card: card, arrowStart: start, arrowEnd: target,
      bend: bend, hasArrow: hasArrow)
  }

  private func cardHeight(lineCount: Int) -> CGFloat {
    62 + CGFloat(lineCount) * 26
  }

  private func arrowStart(card: CGRect, target: CGPoint) -> CGPoint {
    if target.x >= card.maxX { return CGPoint(x: card.maxX, y: card.midY) }
    if target.x <= card.minX { return CGPoint(x: card.minX, y: card.midY) }
    if target.y >= card.maxY { return CGPoint(x: card.midX, y: card.maxY) }
    return CGPoint(x: card.midX, y: card.minY)
  }

  private func placeCard(
    target: CGPoint, window: CGRect, screenSize: CGSize, size: CGSize, reserved: inout [CGRect]
  ) -> CGRect {
    let margin: CGFloat = 12
    let gap: CGFloat = 28
    var x: CGFloat
    if screenSize.width - window.maxX >= size.width + gap + margin {
      x = window.maxX + gap
    } else if window.minX >= size.width + gap + margin {
      x = window.minX - gap - size.width
    } else {
      x = min(max(target.x - size.width / 2, margin), screenSize.width - size.width - margin)
    }
    var y = min(max(target.y - size.height / 2, margin), screenSize.height - size.height - margin)
    var card = CGRect(x: x, y: y, width: size.width, height: size.height)
    for _ in 0..<8 {
      if let hit = reserved.first(where: { $0.insetBy(dx: -8, dy: -8).intersects(card) }) {
        y = hit.maxY + 12
        if y + size.height > screenSize.height - margin { y = hit.minY - size.height - 12 }
        y = min(max(y, margin), screenSize.height - size.height - margin)
        card.origin.y = y
      } else {
        break
      }
    }
    reserved.append(card)
    return card
  }

  private func targetFrames() -> (onboarding: CGRect?, settings: CGRect?) {
    guard
      let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return (nil, nil) }
    let myPID = ProcessInfo.processInfo.processIdentifier
    let settingsPIDs = Set(
      NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
        .map { $0.processIdentifier })
    var onboarding: CGRect?
    var settings: CGRect?
    for window in list {
      guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
        let pid = window[kCGWindowOwnerPID as String] as? pid_t,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds)
      else { continue }
      if pid == myPID {
        let number = window[kCGWindowNumber as String] as? Int ?? -1
        if number == overlay?.windowNumber { continue }
        if rect.width >= 520, rect.width <= 700, rect.height >= 580, rect.height <= 760 {
          if onboarding == nil || rect.width < onboarding!.width { onboarding = rect }
        }
      } else if settingsPIDs.contains(pid) {
        if rect.width >= 500, rect.height >= 400 {
          if settings == nil || rect.width * rect.height > settings!.width * settings!.height {
            settings = rect
          }
        }
      }
    }
    return (onboarding, settings)
  }

  /// CGWindowList bounds are top-left global coordinates; overlay SwiftUI coordinates are
  /// top-left within the main screen, so convert through Cocoa's bottom-left space.
  private func localRect(_ cg: CGRect, screen: NSScreen, primaryHeight: CGFloat) -> CGRect {
    let cocoaY = primaryHeight - cg.origin.y - cg.height
    let topCocoa = cocoaY + cg.height
    return CGRect(
      x: cg.origin.x - screen.frame.minX,
      y: screen.frame.maxY - topCocoa,
      width: cg.width, height: cg.height)
  }
}


/// Guide-mode annotation presenter. Shows one Skydive-style black callout + cyan arrow at a
/// time while AgentCore walks the user through a task in Guide mode.
@MainActor final class GuideAnnotationPresenter {
  static let shared = GuideAnnotationPresenter()

  private let model = PermissionAnnotationModel()
  private var overlay: NSPanel?

  func show(_ cue: GuideCue) {
    guard let screen = NSScreen.main else { return }
    ensureOverlay(screen: screen)
    guard let overlay else { return }
    let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
    let screenSize = screen.frame.size
    let localTarget: CGPoint? = cue.target.map { target in
      CGPoint(
        x: target.x - screen.frame.minX,
        y: target.y - screen.frame.maxY + primaryHeight)
    }
    let size = CGSize(width: 380, height: 62 + CGFloat(cue.lines.count) * 26)
    let margin: CGFloat = 14
    var card: CGRect
    if let target = localTarget {
      let gap: CGFloat = 40
      var x = target.x + gap
      if x + size.width > screenSize.width - margin { x = target.x - gap - size.width }
      x = min(max(x, margin), screenSize.width - size.width - margin)
      var y = target.y - size.height / 2
      if y + size.height > screenSize.height - margin { y = target.y - size.height - gap }
      y = min(max(y, 44), screenSize.height - size.height - margin)
      card = CGRect(x: x, y: y, width: size.width, height: size.height)
    } else {
      card = CGRect(
        x: (screenSize.width - size.width) / 2, y: 150, width: size.width, height: size.height)
    }
    var annotation = PermissionAnnotation(
      id: UUID().uuidString, title: cue.title, lines: cue.lines, card: card, arrowStart: .zero,
      arrowEnd: .zero, bend: 0, hasArrow: false)
    if let target = localTarget {
      let start: CGPoint
      if target.x >= card.maxX {
        start = CGPoint(x: card.maxX, y: card.midY)
      } else if target.x <= card.minX {
        start = CGPoint(x: card.minX, y: card.midY)
      } else if target.y >= card.maxY {
        start = CGPoint(x: card.midX, y: card.maxY)
      } else {
        start = CGPoint(x: card.midX, y: card.minY)
      }
      let dx = target.x - start.x
      let dy = target.y - start.y
      let bend: CGFloat = abs(dx) > abs(dy) ? (dy >= 0 ? 42 : -42) : (dx >= 0 ? 42 : -42)
      annotation = PermissionAnnotation(
        id: annotation.id, title: cue.title, lines: cue.lines, card: card, arrowStart: start,
        arrowEnd: target, bend: bend, hasArrow: true)
    }
    withAnimation(.spring(response: 0.38, dampingFraction: 0.8)) {
      model.annotations = [annotation]
    }
    annotationLog(
      "guide \(cue.title) target=\(String(describing: localTarget)) card=\(Int(card.minX)),\(Int(card.minY)),\(Int(card.width)),\(Int(card.height)) screen=\(Int(screenSize.width))x\(Int(screenSize.height))")
    overlay.orderFrontRegardless()
  }

  func clear() {
    guard !model.annotations.isEmpty || overlay?.isVisible == true else { return }
    model.annotations = []
    overlay?.orderOut(nil)
  }

  private func ensureOverlay(screen: NSScreen) {
    if overlay != nil { return }
    let panel = NSPanel(
      contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.title = "Skyflare Guide"
    let host = NSHostingView(rootView: PermissionAnnotationOverlay(model: model))
    host.frame = NSRect(origin: .zero, size: screen.frame.size)
    panel.contentView = host
    panel.orderFrontRegardless()
    overlay = panel
  }
}


/// Local debug breadcrumbs for annotation positioning; appended to the same persistent log
/// that 专业模式 shows, so "arrow points at the wrong place" can be diagnosed from logs.
@MainActor func annotationLog(_ text: String) {
  let formatter = DateFormatter()
  formatter.dateFormat = "HH:mm:ss.SSS"
  let line = formatter.string(from: Date()) + " [批注] " + text + "\n"
  guard let data = line.data(using: .utf8) else { return }
  let url = Control.logFileURL
  if let handle = try? FileHandle(forWritingTo: url) {
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: data)
    try? handle.close()
  } else {
    try? data.write(to: url, options: .atomic)
  }
}
