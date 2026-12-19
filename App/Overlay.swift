// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

private let glacier = NSColor(srgbRed: 0.12, green: 0.49, blue: 0.98, alpha: 1)
private let midnight = NSColor(srgbRed: 0.03, green: 0.10, blue: 0.21, alpha: 0.94)

/// Coordinates are global Quartz points, origin at the primary display's upper-left.
@MainActor final class Overlay {
  private var panels = [NSPanel]()
  private var canvases: [CanvasView] { panels.compactMap { $0.contentView as? CanvasView } }
  private var expiry = [UUID: Task<Void, Never>]()
  private var fade: Task<Void, Never>?
  private var cursor: CGPoint?
  var compactStatus = false
  private var running = false
  private(set) var manualAnnotate = false
  private var generation = UUID()
  private var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  private func install() {
    guard panels.isEmpty else { return }
    let height = CGDisplayBounds(CGMainDisplayID()).height
    for screen in NSScreen.screens {
      let frame = screen.frame
      let panel = NSPanel(
        contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false, screen: screen)
      panel.setFrame(frame, display: false)
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = false
      panel.ignoresMouseEvents = !manualAnnotate
      panel.hidesOnDeactivate = false
      panel.isReleasedWhenClosed = false
      panel.level = .statusBar
      panel.collectionBehavior = [
        .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary,
      ]
      let view = CanvasView(frame: NSRect(origin: .zero, size: frame.size))
      view.offset = CGPoint(x: frame.minX, y: height - frame.maxY)
      view.primary = screen == NSScreen.main
      view.bottomInset = screen.visibleFrame.minY - frame.minY
      view.manual = manualAnnotate
      view.onStroke = { [weak self] points in
        self?.drawInk(points: points, color: glacier, stroke: 4, seconds: 18)
      }
      panel.contentView = view
      panels.append(panel)
      panel.orderFrontRegardless()
    }
  }
  func begin() {
    let keepManual = manualAnnotate
    reset()
    manualAnnotate = keepManual
    running = true
    install()
    if let screen = canvases.first(where: { $0.primary }) ?? canvases.first {
      let point = CGPoint(x: screen.globalBounds.midX, y: screen.globalBounds.midY)
      cursor = point
      screen.position(point, tool: .move_mouse, arrived: false)
    }
  }
  func reset() {
    generation = UUID()
    running = false
    manualAnnotate = false
    fade?.cancel()
    fade = nil
    clearMarks()
    panels.forEach {
      $0.ignoresMouseEvents = true
      $0.orderOut(nil)
    }
    panels.removeAll()
    cursor = nil
  }
  private func retireIfIdle() {
    if !running && !manualAnnotate && expiry.isEmpty { reset() }
  }
  func end(success: Bool) {
    guard success else {
      reset()
      return
    }
    for view in canvases { view.pointer.isHidden = true }
    fade?.cancel()
    fade = Task { [weak self] in
      do { try await pause(2300) } catch { return }
      guard let self else { return }
      for view in self.canvases {
        view.banner?.removeFromSuperview()
        view.banner = nil
      }
      self.running = false
      self.retireIfIdle()
    }
  }
  func setManualAnnotate(_ enabled: Bool) {
    manualAnnotate = enabled
    if enabled { install() }
    for panel in panels {
      panel.ignoresMouseEvents = !enabled
      if let canvas = panel.contentView as? CanvasView {
        canvas.manual = enabled
        if !enabled { canvas.finishStroke() }
        panel.invalidateCursorRects(for: canvas)
      }
    }
    retireIfIdle()
  }
  private func clearMarks() {
    expiry.values.forEach { $0.cancel() }
    expiry.removeAll()
    for canvas in canvases { canvas.removeAllMarks() }
  }
  private func expire(_ id: UUID, after seconds: TimeInterval) {
    let fadeMS = reduced ? 0 : 350
    let delay = max(0, Int(min(120, max(0.4, seconds)) * 1000) - fadeMS)
    expiry[id] = Task { [weak self] in
      do {
        try await pause(delay)
        if fadeMS > 0 {
          await NSAnimationContext.runAnimationGroup { context in
            context.duration = Double(fadeMS) / 1000
            for canvas in self?.canvases ?? [] { canvas.marks[id]?.animator().alphaValue = 0 }
          }
          try Task.checkCancellation()
        }
      } catch { return }
      guard let self else { return }
      for canvas in self.canvases { canvas.marks.removeValue(forKey: id)?.removeFromSuperview() }
      self.expiry[id] = nil
      self.retireIfIdle()
    }
  }
  func drawInk(points: [CGPoint], color: NSColor, stroke: CGFloat, seconds: TimeInterval) {
    guard !points.isEmpty, stroke.isFinite, seconds.isFinite, expiry.count < 80,
      points.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
    else { return }
    install()
    let id = UUID()
    let path = InkPath.make(points)
    let width = min(32, max(1, stroke))
    let area = path.boundingBoxOfPath.insetBy(dx: -width - 14, dy: -width - 14)
    for canvas in canvases where canvas.globalBounds.intersects(area) {
      let clip = canvas.globalBounds.intersection(area)
      let frame = clip.offsetBy(dx: -canvas.offset.x, dy: -canvas.offset.y)
      var shift = CGAffineTransform(translationX: -clip.minX, y: -clip.minY)
      let mark = Drawing(frame: frame)
      mark.ink = path.copy(using: &shift)
      mark.color = color
      mark.stroke = width
      canvas.add(mark, id: id)
    }
    expire(id, after: seconds)
  }
  func show(_ event: VisualEvent) async throws {
    try Task.checkCancellation()
    guard !panels.isEmpty else { throw CancellationError() }
    switch event {
    case .status(let title, let body):
      for canvas in canvases {
        canvas.pointer.arrived = false
        canvas.pointer.needsDisplay = true
        if canvas.primary && !compactStatus { canvas.status(title, body) }
      }
    case .clear: clearMarks()
    case .mark(let c):
      guard let x = Int(c["x"]), let y = Int(c["y"]), let w = Int(c["width"]),
        let h = Int(c["height"]),
        w > 0, h > 0, w <= 32000, h <= 32000, let duration = Double(c["seconds"]),
        duration.isFinite,
        let line = Double(c["stroke"]), line.isFinite,
        let hex = Int(c["color"].dropFirst(), radix: 16)
      else { throw Failure("标记参数不完整") }
      let rect = CGRect(x: x, y: y, width: w, height: h)
      guard expiry.count < 80, canvases.contains(where: { $0.globalBounds.intersects(rect) }) else {
        throw Failure("标记不在屏幕内或已达数量上限")
      }
      let color = NSColor(
        srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: 1)
      let id = UUID()
      var needsLabel = true
      for canvas in canvases where canvas.globalBounds.intersects(rect) {
        let local = rect.offsetBy(dx: -canvas.offset.x, dy: -canvas.offset.y)
        let frame = local.insetBy(dx: -360, dy: -80).intersection(canvas.bounds)
        let mark = Drawing(frame: frame)
        mark.shape = local.offsetBy(dx: -frame.minX, dy: -frame.minY)
        mark.style = c["style"]
        mark.color = color
        mark.stroke = min(20, max(1, line))
        canvas.add(mark, id: id)
        if needsLabel && !c["label"].isEmpty {
          mark.callout(c["label"], canvas: canvas.bounds)
          needsLabel = false
        }
      }
      expire(id, after: duration)
    case .pointer(let point, let tool):
      let epoch = generation
      let from = cursor ?? CGEvent(source: nil)?.location ?? point
      let delta = CGPoint(x: point.x - from.x, y: point.y - from.y)
      let distance = hypot(delta.x, delta.y)
      let bend = min(100, distance * 0.17)
      let control = CGPoint(
        x: (from.x + point.x) / 2 + delta.y / max(1, distance) * bend,
        y: (from.y + point.y) / 2 - abs(delta.x) / max(1, distance) * bend)
      let duration = reduced ? 0 : min(0.5, 0.17 + distance / 3600)
      let start = tick()
      repeat {
        try Task.checkCancellation()
        guard epoch == generation else { throw CancellationError() }
        let t = duration == 0 ? 1 : min(1, (tick() - start) / duration)
        let u = t * t * (3 - 2 * t)
        let pos = CGPoint(
          x: (1 - u) * (1 - u) * from.x + 2 * u * (1 - u) * control.x + u * u * point.x,
          y: (1 - u) * (1 - u) * from.y + 2 * u * (1 - u) * control.y + u * u * point.y)
        for view in canvases { view.position(pos, tool: tool, arrived: t == 1) }
        if t >= 1 { break }
        try await pause(8)
      } while true
      cursor = point
      if [.click_element, .click_coordinate, .type_text].contains(tool) {
        for canvas in canvases where canvas.globalBounds.contains(point) {
          canvas.pulse(point, reduced: reduced)
        }
      }
      try await pause(reduced ? 60 : 110)
      guard epoch == generation else { throw CancellationError() }
    }
  }
}

private enum InkPath {
  static func make(_ points: [CGPoint]) -> CGPath {
    let p = CGMutablePath()
    guard let start = points.first else { return p }
    p.move(to: start)
    if points.count == 1 {
      p.addLine(to: CGPoint(x: start.x + 0.1, y: start.y))
      return p
    }
    for i in 1..<points.count {
      let a = points[i - 1]
      let b = points[i]
      p.addQuadCurve(to: CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), control: a)
    }
    p.addLine(to: points[points.count - 1])
    return p
  }
}

private final class CanvasView: NSView {
  override var isFlipped: Bool { true }
  var offset = CGPoint.zero, primary = false, bottomInset: CGFloat = 0
  var globalBounds: CGRect { bounds.offsetBy(dx: offset.x, dy: offset.y) }
  var manual = false
  var onStroke: (([CGPoint]) -> Void)?
  private var trail = [CGPoint]()
  private var activeStroke: Drawing?
  let pointer = PointerView(frame: CGRect(x: 0, y: 0, width: 220, height: 110))
  var marks = [UUID: Drawing]()
  var banner: GlassNote?
  override init(frame: NSRect) {
    super.init(frame: frame)
    pointer.isHidden = true
    addSubview(pointer)
  }
  required init?(coder: NSCoder) { nil }
  override func hitTest(_ point: NSPoint) -> NSView? { manual ? self : nil }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { manual }
  override func resetCursorRects() { if manual { addCursorRect(bounds, cursor: .crosshair) } }
  override func mouseDown(with event: NSEvent) {
    guard manual else { return }
    finishStroke()
    let drawing = Drawing(frame: bounds)
    drawing.color = glacier
    drawing.stroke = 4
    addSubview(drawing, positioned: .below, relativeTo: pointer)
    activeStroke = drawing
    append(event)
  }
  override func mouseDragged(with event: NSEvent) { append(event) }
  override func mouseUp(with event: NSEvent) {
    append(event)
    finishStroke()
  }
  private func append(_ event: NSEvent) {
    guard let activeStroke, manual else { return }
    let point = convert(event.locationInWindow, from: nil)
    if let last = trail.last, hypot(point.x - last.x, point.y - last.y) < 1.3 { return }
    trail.append(point)
    activeStroke.ink = InkPath.make(trail)
    activeStroke.needsDisplay = true
    if trail.count >= 2048 {
      finishStroke()
      mouseDown(with: event)
    }
  }
  func finishStroke() {
    activeStroke?.removeFromSuperview()
    activeStroke = nil
    let global = trail.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
    trail.removeAll(keepingCapacity: true)
    if !global.isEmpty { onStroke?(global) }
  }
  func add(_ drawing: Drawing, id: UUID) {
    marks[id] = drawing
    addSubview(drawing, positioned: .below, relativeTo: pointer)
  }
  func removeAllMarks() {
    marks.values.forEach { $0.removeFromSuperview() }
    marks.removeAll()
    activeStroke?.removeFromSuperview()
    activeStroke = nil
    trail = []
  }
  func status(_ title: String, _ detail: String) {
    let width = min(510, bounds.width - 28)
    if banner == nil {
      let note = GlassNote(
        frame: CGRect(
          x: (bounds.width - width) / 2, y: bounds.height - bottomInset - 86, width: width,
          height: 68))
      addSubview(note, positioned: .below, relativeTo: pointer)
      banner = note
    }
    banner?.update(title, detail: detail, color: glacier)
  }
  func position(_ point: CGPoint, tool: Tool, arrived: Bool) {
    pointer.isHidden = !globalBounds.contains(point)
    guard !pointer.isHidden else { return }
    let x = point.x - offset.x
    let y = point.y - offset.y
    pointer.tip = CGPoint(x: x > bounds.width - 146 ? 170 : 35, y: y > bounds.height - 84 ? 65 : 22)
    pointer.setFrameOrigin(CGPoint(x: x - pointer.tip.x, y: y - pointer.tip.y))
    pointer.action = tool
    pointer.arrived = arrived
    pointer.needsDisplay = true
  }
  func pulse(_ point: CGPoint, reduced: Bool) {
    guard !reduced else { return }
    let ring = NSView(
      frame: CGRect(x: point.x - offset.x - 32, y: point.y - offset.y - 32, width: 64, height: 64))
    ring.wantsLayer = true
    ring.layer?.cornerRadius = 32
    ring.layer?.borderWidth = 2
    ring.layer?.borderColor = glacier.cgColor
    ring.layer?.backgroundColor = glacier.withAlphaComponent(0.13).cgColor
    addSubview(ring, positioned: .below, relativeTo: pointer)
    let scale = CABasicAnimation(keyPath: "transform.scale")
    scale.fromValue = 0.18
    scale.toValue = 1.0
    scale.duration = 0.43
    scale.timingFunction = CAMediaTimingFunction(name: .easeOut)
    ring.layer?.add(scale, forKey: "pulse")
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = 0.45
        ring.animator().alphaValue = 0
      }, completionHandler: { [weak ring] in ring?.removeFromSuperview() })
  }
}

private final class GlassNote: NSVisualEffectView {
  private let accent = NSView(), heading = NSTextField(labelWithString: ""),
    sub = NSTextField(labelWithString: "")
  override init(frame: NSRect) {
    super.init(frame: frame)
    material = .popover
    blendingMode = .behindWindow
    state = .active
    wantsLayer = true
    layer?.cornerRadius = min(17, frame.height / 2)
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    layer?.borderWidth = 0.8
    layer?.borderColor = NSColor.white.withAlphaComponent(0.65).cgColor
    accent.wantsLayer = true
    accent.layer?.cornerRadius = 1.5
    addSubview(accent)
    for label in [heading, sub] {
      label.lineBreakMode = .byTruncatingTail
      label.maximumNumberOfLines = 1
      addSubview(label)
    }
    heading.font = .systemFont(ofSize: 13, weight: .semibold)
    sub.font = .systemFont(ofSize: 13)
    heading.textColor = .labelColor
    sub.textColor = .labelColor
  }
  required init?(coder: NSCoder) { nil }
  func update(_ title: String, detail: String? = nil, color: NSColor) {
    let pad: CGFloat = detail == nil ? 10 : 16
    accent.frame = CGRect(x: pad, y: bounds.height * 0.3, width: 3, height: bounds.height * 0.4)
    accent.layer?.backgroundColor = color.cgColor
    heading.stringValue = title
    heading.frame = CGRect(
      x: pad + 9, y: detail == nil ? (bounds.height - 18) / 2 : 37,
      width: bounds.width - 2 * pad - 9, height: 18)
    sub.isHidden = detail == nil
    sub.stringValue = detail?.replacingOccurrences(of: "\n", with: " ") ?? ""
    sub.frame = CGRect(x: pad + 9, y: 12, width: bounds.width - 2 * pad - 9, height: 19)
  }
}

private final class Drawing: NSView {
  override var isFlipped: Bool { true }
  var ink: CGPath?
  var shape = CGRect.zero
  var style = "", color = glacier, stroke: CGFloat = 3
  func callout(_ value: String, canvas: CGRect) {
    let width = min(
      canvas.width - 12, 340,
      ceil(
        (value as NSString).size(withAttributes: [
          .font: NSFont.systemFont(ofSize: 13, weight: .semibold)
        ]).width) + 38)
    let x = shape.minX + frame.minX
    let y = shape.minY + frame.minY
    let top = style == "label" ? y : (y > 46 ? y - 40 : frame.minY + shape.maxY + 6)
    let note = GlassNote(
      frame: CGRect(
        x: max(6, min(x, canvas.width - width - 6)) - frame.minX,
        y: max(6, min(top, canvas.height - 40)) - frame.minY, width: width, height: 32))
    note.update(value, color: color)
    addSubview(note)
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.saveGState()
    defer { c.restoreGState() }
    c.setLineCap(.round)
    c.setLineJoin(.round)
    let path = CGMutablePath()
    if let ink {
      path.addPath(ink)
    } else {
      let r = shape
      let radius = min(15, min(r.width, r.height) / 2)
      switch style {
      case "ellipse": path.addEllipse(in: r)
      case "rectangle", "highlight":
        path.addRoundedRect(in: r, cornerWidth: radius, cornerHeight: radius)
        c.addPath(path)
        c.setFillColor(color.withAlphaComponent(style == "highlight" ? 0.28 : 0.06).cgColor)
        c.fillPath()
      case "underline":
        path.move(to: CGPoint(x: r.minX, y: r.maxY))
        path.addQuadCurve(
          to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.maxY - 6))
      case "arrow":
        let end = CGPoint(x: r.maxX, y: r.maxY)
        let control = CGPoint(x: r.minX + r.width * 0.8, y: r.minY + r.height * 0.09)
        path.move(to: r.origin)
        path.addQuadCurve(to: end, control: control)
        let angle = atan2(end.y - control.y, end.x - control.x)
        let length = min(hypot(r.width, r.height) * 0.4, 12 + stroke * 1.8)
        for a in [angle - 0.48, angle + 0.48] {
          path.move(to: end)
          path.addLine(to: CGPoint(x: end.x - length * cos(a), y: end.y - length * sin(a)))
        }
      default: return
      }
    }
    let line = style == "highlight" ? min(1, stroke) : stroke
    c.setShadow(
      offset: .zero, blur: ink == nil ? 7 : 10, color: color.withAlphaComponent(0.7).cgColor)
    c.addPath(path)
    c.setLineWidth(line + 1.7)
    c.setStrokeColor(NSColor.white.withAlphaComponent(0.68).cgColor)
    c.strokePath()
    c.setShadow(offset: .zero, blur: 0, color: nil)
    c.addPath(path)
    c.setLineWidth(line)
    c.setStrokeColor(color.withAlphaComponent(style == "highlight" ? 0.55 : 1).cgColor)
    c.strokePath()
    if style == "rectangle" {
      c.addPath(path)
      c.setLineWidth(0.8)
      c.setStrokeColor(NSColor.white.withAlphaComponent(0.65).cgColor)
      c.strokePath()
    }
  }
}

private final class PointerView: NSView {
  override var isFlipped: Bool { true }
  var tip = CGPoint.zero, action: Tool = .move_mouse, arrived = false
  private var label: String {
    switch action {
    case .click_element, .click_coordinate: return "点击"
    case .type_text: return "输入文字"
    case .find_element: return "定位控件"
    case .scroll: return "滚动"
    case .press_key: return "快捷键"
    default: return "移动指针"
    }
  }
  override func draw(_ rect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.clear(rect)
    c.saveGState()
    c.translateBy(x: tip.x, y: tip.y)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: -2, y: 1))
    path.addCurve(
      to: CGPoint(x: 1, y: -2), control1: CGPoint(x: -2.8, y: -1.5),
      control2: CGPoint(x: -1, y: -2.8))
    path.addLine(to: CGPoint(x: 11, y: 1.6))
    path.addQuadCurve(to: CGPoint(x: 11, y: 6.8), control: CGPoint(x: 15.2, y: 4.5))
    path.addQuadCurve(to: CGPoint(x: 6.7, y: 11.3), control: CGPoint(x: 7, y: 7.3))
    path.addQuadCurve(to: CGPoint(x: 1.5, y: 11.3), control: CGPoint(x: 4.2, y: 15.6))
    path.closeSubpath()
    c.setLineJoin(.round)
    c.setShadow(
      offset: CGSize(width: 0, height: -1.4), blur: 2.6,
      color: NSColor.black.withAlphaComponent(0.48).cgColor)
    c.addPath(path)
    c.setLineWidth(1.35)
    c.setStrokeColor(NSColor.white.cgColor)
    c.setFillColor(NSColor.black.cgColor)
    c.drawPath(using: .fillStroke)
    c.restoreGState()
    if arrived {
      let x = tip.x > 100 ? tip.x - 86 : tip.x + 23
      let y = tip.y > 55 ? tip.y - 31 : tip.y + 32
      let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
      ]
      let w = (label as NSString).size(withAttributes: attrs).width
      let box = CGRect(x: x, y: y, width: w + 22, height: 25)
      midnight.setFill()
      NSBezierPath(roundedRect: box, xRadius: 12.5, yRadius: 12.5).fill()
      (label as NSString).draw(at: CGPoint(x: x + 11, y: y + 5), withAttributes: attrs)
    }
  }
}
