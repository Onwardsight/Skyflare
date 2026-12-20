// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import QuartzCore

/// Minimize/restore animation modelled on Skydive's Dock transition: the HUD's elements
/// (brand mark, input capsule, mic, stop dot) split apart and fly into the Dock icon in an
/// arc, while the Dock tile itself becomes a custom animated tile that "splits" its pieces
/// and keeps a small badge while the HUD is parked in the Dock.
@MainActor final class HUDMinimizeAnimator {
  static let shared = HUDMinimizeAnimator()

  private var overlay: NSWindow?
  private var tileTimer: Timer?

  private func reduceMotion() -> Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  func animateMinimize(from hud: HUDPanel) -> Bool {
    guard hud.isVisible, !reduceMotion(), let screen = screen(for: hud) else { return false }
    guard let dock = dockIconRect() else { return false }
    overlay?.orderOut(nil)
    overlay = nil
    let pieces = makePieces(hud: hud, screen: screen)
    guard !pieces.isEmpty else { return false }
    hud.orderOut(nil)
    run(
      pieces: pieces, screen: screen, dock: dock,
      fromHUDToDock: true,
      hud: hud)
    return true
  }

  func animateRestore(to hud: HUDPanel) -> Bool {
    guard !hud.isVisible, !reduceMotion(), let screen = screen(for: hud) else { return false }
    guard let dock = dockIconRect() else { return false }
    overlay?.orderOut(nil)
    overlay = nil
    hud.alphaValue = 0
    hud.orderFrontRegardless()
    let pieces = makePieces(hud: hud, screen: screen)
    guard !pieces.isEmpty else {
      hud.alphaValue = 1
      return true
    }
    run(
      pieces: pieces, screen: screen, dock: dock,
      fromHUDToDock: false,
      hud: hud)
    return true
  }

  private func screen(for hud: HUDPanel) -> NSScreen? {
    NSScreen.screens.first(where: { $0.frame.intersects(hud.frame) }) ?? NSScreen.main
  }

  private struct Piece {
    let identifier: String
    let size: CGSize
    let start: CGPoint
    let end: CGPoint
    let bend: CGFloat
    let makeLayer: () -> CALayer
  }

  private func makePieces(hud: HUDPanel, screen: NSScreen) -> [Piece] {
    guard let dock = dockIconRect() else { return [] }
    let origin = screen.frame.origin
    let frame = hud.frame.offsetBy(dx: -origin.x, dy: -origin.y)
    let dockLocal = dock.offsetBy(dx: -origin.x, dy: -origin.y)
    guard frame.width > 0, frame.height > 0 else { return [] }
    let center = CGPoint(x: frame.midX, y: frame.midY)
    let end = CGPoint(x: dockLocal.midX, y: dockLocal.midY)

    func start(_ offset: CGPoint) -> CGPoint {
      CGPoint(x: center.x + offset.x, y: center.y + offset.y)
    }

    let brand = Piece(
      identifier: "brand", size: CGSize(width: 28, height: 28),
      start: start(CGPoint(x: -min(210, frame.width * 0.38), y: 0)), end: end, bend: -54
    ) {
      let layer = CALayer()
      layer.contents = NSImage(named: "BrandIcon")?.cgImage(
        forProposedRect: nil, context: nil, hints: nil)
      layer.contentsGravity = .resizeAspect
      layer.cornerRadius = 7
      layer.masksToBounds = true
      return layer
    }

    let pillSize = CGSize(width: min(240, max(130, frame.width * 0.46)), height: 32)
    let pill = Piece(
      identifier: "pill", size: pillSize,
      start: start(CGPoint(x: 0, y: 0)), end: end, bend: 22
    ) {
      let layer = CALayer()
      layer.backgroundColor = NSColor.white.withAlphaComponent(0.24).cgColor
      layer.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
      layer.borderWidth = 0.8
      layer.cornerRadius = 16
      layer.cornerCurve = .continuous
      let text = CATextLayer()
      text.string = "输入任务…"
      text.font = CTFontCreateWithName("PingFangSC-Medium" as CFString, 11, nil)
      text.fontSize = 11
      text.foregroundColor = NSColor.white.withAlphaComponent(0.92).cgColor
      text.alignmentMode = .left
      text.frame = CGRect(x: 14, y: 8, width: 160, height: 16)
      layer.addSublayer(text)
      return layer
    }

    let mic = Piece(
      identifier: "mic", size: CGSize(width: 26, height: 26),
      start: start(CGPoint(x: min(190, frame.width * 0.34), y: 0)), end: end, bend: 58
    ) { Self.micLayer() }

    var result = [brand, pill, mic]
    if hud.viewModel.running || hud.viewModel.paused {
      result.append(
        Piece(
          identifier: "stop", size: CGSize(width: 22, height: 22),
          start: start(CGPoint(x: min(224, frame.width * 0.40), y: 0)), end: end, bend: 76
        ) { Self.stopLayer() })
    }
    return result
  }

  private func run(
    pieces: [Piece], screen: NSScreen, dock: CGRect, fromHUDToDock: Bool, hud: HUDPanel
  ) {
    let panel = NSPanel(
      contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.isFloatingPanel = true
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    panel.title = "Skyflare Transition"
    let host = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    host.wantsLayer = true
    host.layer?.backgroundColor = NSColor.clear.cgColor
    panel.contentView = host
    panel.orderFrontRegardless()
    overlay = panel

    let now = CACurrentMediaTime()
    var finish: Double = 0
    for (index, piece) in pieces.enumerated() {
      let layer = piece.makeLayer()
      layer.bounds = CGRect(origin: .zero, size: piece.size)
      layer.position = fromHUDToDock ? piece.start : piece.end
      layer.opacity = fromHUDToDock ? 1 : 0
      host.layer?.addSublayer(layer)

      let delay = Double(index) * 0.028
      let duration = SkyMotion.dockDuration
      let begin = now + delay + (fromHUDToDock ? 0 : 0.05)
      finish = max(finish, delay + duration + 0.12)

      let a = fromHUDToDock ? piece.start : piece.end
      let b = fromHUDToDock ? piece.end : piece.start
      let dx = b.x - a.x
      let dy = b.y - a.y
      let length = max(hypot(dx, dy), 1)
      let nx = -dy / length
      let ny = dx / length
      // A short outward "split" first, then a curved flight into (or out of) the Dock tile.
      let split = CGPoint(x: nx * piece.bend * 0.34, y: ny * piece.bend * 0.34)
      let splitPoint = CGPoint(x: a.x + dx * 0.10 + split.x, y: a.y + dy * 0.10 + split.y)
      let control1 = CGPoint(x: a.x + dx * 0.42 + nx * piece.bend, y: a.y + dy * 0.42 + ny * piece.bend)
      let path = CGMutablePath()
      path.move(to: a)
      path.addQuadCurve(to: splitPoint, control: CGPoint(x: a.x + dx * 0.04 - nx * piece.bend * 0.3, y: a.y + dy * 0.04 + ny * piece.bend * 0.3))
      path.addQuadCurve(to: b, control: control1)

      let position = CAKeyframeAnimation(keyPath: "position")
      position.path = path
      position.duration = duration
      position.beginTime = 0
      position.fillMode = .forwards
      position.isRemovedOnCompletion = false
      position.timingFunction = SkyMotion.flight

      let scale = CABasicAnimation(keyPath: "transform.scale")
      scale.fromValue = fromHUDToDock ? 1.0 : 0.18
      scale.toValue = fromHUDToDock ? 0.18 : 1.0
      scale.duration = duration
      scale.beginTime = 0
      scale.fillMode = .forwards
      scale.isRemovedOnCompletion = false
      scale.timingFunction = SkyMotion.flight

      let opacity = CAKeyframeAnimation(keyPath: "opacity")
      opacity.values = fromHUDToDock ? [1, 1, 0] : [0, 1, 1]
      opacity.keyTimes = [0, 0.72, 1]
      opacity.duration = duration
      opacity.beginTime = 0
      opacity.fillMode = .forwards
      opacity.isRemovedOnCompletion = false

      let group = CAAnimationGroup()
      group.animations = [position, scale, opacity]
      group.duration = duration
      group.beginTime = begin
      group.fillMode = .both
      group.isRemovedOnCompletion = false
      layer.add(group, forKey: "skyflare.dock")
    }

    animateDockTile(minimize: fromHUDToDock)

    if !fromHUDToDock {
      // Reveal the real HUD once the pieces are almost home.
      let delay = max(0, finish - 0.28)
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak hud] in
        guard self.overlay === panel, let hud else { return }
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.2
          hud.animator().alphaValue = 1
        }
      }
    } else {
      hud.alphaValue = 1
    }

    let cleanup = max(0.25, finish)
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(Int(cleanup * 1000) + 120))
      guard let self, self.overlay === panel else { return }
      if !fromHUDToDock { hud.alphaValue = 1 }
      self.overlay?.orderOut(nil)
      self.overlay = nil
    }
  }

  private static func micLayer() -> CALayer {
    let size = NSSize(width: 26, height: 26)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor(srgbRed: 0.34, green: 0.56, blue: 0.99, alpha: 0.96).setFill()
      NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
      let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
      if let symbol = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
      {
        let s = symbol.size
        symbol.draw(
          in: NSRect(
            x: (rect.width - s.width) / 2, y: (rect.height - s.height) / 2, width: s.width,
            height: s.height))
      }
      return true
    }
    let layer = CALayer()
    layer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    layer.contentsGravity = .resizeAspect
    return layer
  }

  private static func stopLayer() -> CALayer {
    let size = NSSize(width: 22, height: 22)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(ovalIn: rect).fill()
      NSColor.white.setFill()
      NSBezierPath(
        roundedRect: rect.insetBy(dx: 7, dy: 7), xRadius: 1.6, yRadius: 1.6
      ).fill()
      return true
    }
    let layer = CALayer()
    layer.contents = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    layer.contentsGravity = .resizeAspect
    return layer
  }

  // MARK: Dock tile

  private func animateDockTile(minimize: Bool) {
    let view: HUDDockTileView
    if let existing = NSApp.dockTile.contentView as? HUDDockTileView {
      view = existing
    } else {
      view = HUDDockTileView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
      NSApp.dockTile.contentView = view
    }
    view.minimized = minimize
    view.animating = true
    view.outward = !minimize
    view.progress = 0
    NSApp.dockTile.display()
    tileTimer?.invalidate()
    let begin = CACurrentMediaTime()
    let duration = SkyMotion.dockDuration
    let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak view] timer in
      Task { @MainActor in
        guard let view else { timer.invalidate(); return }
        let t = min(1.0, (CACurrentMediaTime() - begin) / duration)
        view.progress = CGFloat(t)
        NSApp.dockTile.display()
        if t >= 1 {
          timer.invalidate()
          view.animating = false
          if minimize {
            view.minimized = true
          } else {
            NSApp.dockTile.contentView = nil
          }
          NSApp.dockTile.display()
        }
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    tileTimer = timer
  }

  // MARK: Dock icon frame (Accessibility) + fallback

  private func dockIconRect() -> CGRect? {
    guard AXIsProcessTrusted(),
      let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
        .first
    else { return nil }
    let app = AXUIElementCreateApplication(dock.processIdentifier)
    var stack: [(AXUIElement, Int)] = [(app, 0)]
    var visited = 0
    let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 982
    while !stack.isEmpty, visited < 700 {
      let (element, depth) = stack.removeLast()
      visited += 1
      let role = element.str("AXRole")
      let label =
        element.str("AXTitle") + " " + element.str("AXDescription") + " "
        + element.str("AXIdentifier")
      if role == "AXButton" || role == "AXApplicationDockItem" {
        if label.localizedCaseInsensitiveContains("Skyflare"), let ax = axFrame(element) {
          return CGRect(
            x: ax.minX, y: primaryHeight - ax.maxY, width: ax.width, height: ax.height)
        }
      }
      if depth < 8, let children = element.read("AXChildren") as? [AXUIElement] {
        for child in children { stack.append((child, depth + 1)) }
      }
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
}

/// Custom dock tile content: the Skyflare icon with splitting glass pieces and a persistent
/// "minimized input bar" badge while the HUD is parked in the Dock.
@MainActor final class HUDDockTileView: NSView {
  var minimized = false
  var animating = false
  var outward = false
  var progress: CGFloat = 0

  override var isFlipped: Bool { false }

  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.saveGState()
    defer { ctx.restoreGState() }
    let bounds = self.bounds
    let pulse = animating ? sin(Double(progress) * .pi) : 0
    let scale = 1.0 + CGFloat(pulse) * 0.16
    let side = min(bounds.width, bounds.height) * 0.80 * scale
    let iconRect = CGRect(
      x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    if let icon = NSImage(named: "BrandIcon") ?? NSApp.applicationIconImage {
      icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1.0)
    }

    if animating {
      let radius = (outward ? progress : 1 - progress) * side * 0.42
      let alpha = animating ? max(0.0, 1 - progress) : 0
      if radius > 0.5, alpha > 0.02 {
        let colors: [NSColor] = [
          SkyMotion.lime.withAlphaComponent(alpha),
          NSColor(srgbRed: 0.65, green: 0.86, blue: 0.42, alpha: alpha),
          NSColor(white: 1, alpha: alpha * 0.92),
        ]
        for (index, color) in colors.enumerated() {
          let angle = CGFloat.pi * (0.12 + CGFloat(index) * 0.36) * (outward ? 1 : -1)
          let point = CGPoint(
            x: bounds.midX + cos(angle) * radius, y: bounds.midY + sin(angle) * radius)
          let size = side * (index == 2 ? 0.10 : 0.14)
          color.setFill()
          NSBezierPath(ovalIn: CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)).fill()
        }
      }
    } else if minimized {
      // A small glass input capsule + blue mic dot stays on the Dock icon while the HUD is
      // parked in the Dock.
      let pill = CGRect(
        x: iconRect.minX + side * 0.20, y: iconRect.minY + side * 0.10, width: side * 0.52,
        height: side * 0.20)
      NSColor.white.withAlphaComponent(0.92).setFill()
      NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
      let dotSize = side * 0.18
      let dot = CGRect(
        x: iconRect.maxX - dotSize * 0.86, y: iconRect.minY + side * 0.04, width: dotSize,
        height: dotSize)
      NSColor(srgbRed: 0.34, green: 0.56, blue: 0.99, alpha: 1).setFill()
      NSBezierPath(ovalIn: dot).fill()
    }
  }
}
