// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa
import SwiftUI

private let glacier = SkyMotion.lime
private let midnight = NSColor(srgbRed: 0.03, green: 0.10, blue: 0.21, alpha: 0.94)

/// Coordinates are global Quartz points, origin at the primary display's upper-left.
@MainActor final class Overlay {
  private var panels = [NSPanel]()
  private var canvases: [CanvasView] { panels.compactMap { $0.contentView as? CanvasView } }
  private var expiry = [UUID: Task<Void, Never>]()
  private var fade: Task<Void, Never>?
  private let frames = SkyFrames()
  private var followers = [UUID: AnnotationAnchor]()
  private var cursor: CGPoint?
  private var motion: CursorMotion?
  private var pendingFinish: (() -> Void)?
  var compactStatus = false
  /// Behavior preferences (pointer animation on/off and speed). Optional for standalone use.
  var preferences: AgentPreferences?
  private var running = false
  private(set) var manualAnnotate = false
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
        self?.drawInk(points: points, color: glacier, stroke: 5, seconds: 18)
      }
      view.onErase = { [weak self] points in
        for point in points { self?.erase(at: point) }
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
      motion = CursorMotion(at: point)
      screen.position(
        CursorMotionFrame(
          position: point, velocity: .zero, acceleration: .zero, gesture: .pointing,
          inFlight: false, target: point),
        tool: .move_mouse, arrived: false, still: true)
    }
  }
  func reset() {
    frames.stop()
    pendingFinish = nil
    motion = nil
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
    fade?.cancel()
    let finish: () -> Void = { [weak self] in
      guard let self else { return }
      self.frames.stop()
      for view in self.canvases { view.pointer.isHidden = true; view.fadeInkTrail() }
      self.fade = Task { [weak self] in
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
    // A task can finish before the cursor's short visual flight ends. Let the current flight
    // settle (at most its remaining ~0.5 s) before hiding the pointer; stop/cancel still
    // clears immediately through reset().
    if motion?.inFlight == true && frames.isActive {
      pendingFinish = finish
    } else {
      finish()
    }
  }
  func setManualAnnotate(_ enabled: Bool) {
    manualAnnotate = enabled
    if enabled { install() }
    for panel in panels {
      panel.ignoresMouseEvents = !enabled
      if let canvas = panel.contentView as? CanvasView {
        canvas.manual = enabled
        if enabled {
          canvas.clearInkTrail()
        } else {
          canvas.finishStroke()
        }
        panel.invalidateCursorRects(for: canvas)
      }
    }
    retireIfIdle()
  }
  private func clearMarks() {
    expiry.values.forEach { $0.cancel() }
    expiry.removeAll()
    followers.removeAll()
    for canvas in canvases {
      canvas.removeAllMarks()
      canvas.clearInkTrail()
    }
  }
  /// Erases every mark under a global point (manual right-drag eraser).
  private func erase(at globalPoint: CGPoint) {
    var removed = Set<UUID>()
    for canvas in canvases where canvas.globalBounds.contains(globalPoint) {
      let local = CGPoint(x: globalPoint.x - canvas.offset.x, y: globalPoint.y - canvas.offset.y)
      for (id, mark) in canvas.marks {
        // Views may start at a non-zero frame origin (clip region); drawing bounds are local
        // to the mark view, so translate the canvas point into the mark's own coordinates.
        let pointInMark = CGPoint(x: local.x - mark.frame.minX, y: local.y - mark.frame.minY)
        if mark.contains(localPoint: pointInMark) { removed.insert(id) }
      }
    }
    guard !removed.isEmpty else { return }
    for id in removed { removeMark(id) }
    retireIfIdle()
  }
  /// Removes one annotation (manual right-click erase, expiry, or its window going away).
  private func removeMark(_ id: UUID) {
    followers[id] = nil
    expiry[id]?.cancel()
    expiry[id] = nil
    for canvas in canvases { canvas.marks.removeValue(forKey: id)?.removeFromSuperview() }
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
      self.followers[id] = nil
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
    let width = min(32, max(1, stroke))
    let path = InkRibbon.outline(for: points, baseWidth: width, profile: .pen)
    let area = path.boundingBoxOfPath.insetBy(dx: -width - 14, dy: -width - 14)
    for canvas in canvases where canvas.globalBounds.intersects(area) {
      let clip = canvas.globalBounds.intersection(area)
      let frame = clip.offsetBy(dx: -canvas.offset.x, dy: -canvas.offset.y)
      var shift = CGAffineTransform(translationX: -clip.minX, y: -clip.minY)
      let mark = Drawing(frame: frame)
      mark.ink = path.copy(using: &shift)
      mark.inkIsFilled = true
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
    case .guide: break
    case .clear: clearMarks()
    case .mark(let c, let window):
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
      let paint: (CGRect) -> Void = { [weak self] rect in
        guard let self else { return }
        let canvases = self.canvases
        for canvas in canvases { canvas.marks.removeValue(forKey: id)?.removeFromSuperview() }
        let intersecting = canvases.filter { $0.globalBounds.intersects(rect) }
        for canvas in intersecting {
          let local = rect.offsetBy(dx: -canvas.offset.x, dy: -canvas.offset.y)
          let frame = local.insetBy(dx: -440, dy: -600).intersection(canvas.bounds)
          let mark = Drawing(frame: frame)
          mark.shape = local.offsetBy(dx: -frame.minX, dy: -frame.minY)
          mark.style = c["style"]
          mark.color = color
          mark.stroke = min(20, max(1, line))
          canvas.add(mark, id: id)
        }
        // Place the note once, on the display showing the largest part of the target,
        // avoiding notes that live on every display.
        let primary = intersecting.max { a, b in
          let ra = a.globalBounds.intersection(rect)
          let rb = b.globalBounds.intersection(rect)
          return ra.width * ra.height < rb.width * rb.height
        }
        if let primary, !c["label"].isEmpty, let mark = primary.marks[id] {
          let avoiding = canvases.flatMap { canvas in
            canvas.marks.compactMap { key, value -> CGRect? in
              guard key != id, let note = value.noteFrame else { return nil }
              let global = note.offsetBy(dx: canvas.offset.x, dy: canvas.offset.y)
              return global.offsetBy(dx: -primary.offset.x, dy: -primary.offset.y)
            }
          }
          mark.callout(c["label"], canvas: primary, avoiding: avoiding)
        }
      }
      paint(rect)
      if let window, let bounds = window.bounds, bounds.intersects(rect) {
        let relative = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        followers[id] = AnnotationAnchor(
          window: window,
          onChange: { [weak self] frame in
            paint(relative.offsetBy(dx: frame.minX, dy: frame.minY))
          },
          onGone: { [weak self] in
            // Defer so the AX callback returns before its observer is released.
            DispatchQueue.main.async { [weak self] in
              guard let self else { return }
              self.removeMark(id)
              self.retireIfIdle()
            }
          })
      }
      expire(id, after: duration)
    case .pointer(let point, let tool):
      frames.stop()
      let start = CACurrentMediaTime()
      if motion == nil { motion = CursorMotion(at: cursor ?? point) }
      let animated = !reduced && (preferences?.pointerAnimation ?? true)
      let from = motion?.position ?? point
      let distance = hypot(point.x - from.x, point.y - from.y)
      let duration = animated ? min(0.55, (0.13 + distance / 4200) * (preferences?.pointerSpeed.durationMultiplier ?? 1)) : 0
      // Retarget from the live position/velocity, so a mid-flight change of destination
      // curves into the new target instead of stopping and restarting.
      motion?.retarget(to: point, at: start, duration: duration)
      let render: (TimeInterval) -> Bool = { [weak self] time in
        guard let self, var active = self.motion else { return false }
        let previous = self.cursor ?? active.position
        let frame = active.step(to: max(time, start))
        self.motion = active
        let done = !frame.inFlight
        self.cursor = frame.position
        for view in self.canvases {
          view.position(frame, tool: tool, arrived: done, still: !animated || self.reduced)
          guard !view.manual, animated, !self.reduced else { continue }
          view.appendInkTrail(globalPoint: frame.position, at: tick(), gesture: frame.gesture)
          if done || !view.globalBounds.contains(frame.position) {
            if !done && !view.globalBounds.contains(previous) { continue }
            view.fadeInkTrail()
          }
          if done && [.click_element, .click_coordinate, .type_text].contains(tool)
            && view.globalBounds.contains(point) { view.pulse(point, reduced: false) }
        }
        if done {
          if let finish = self.pendingFinish {
            self.pendingFinish = nil
            finish()
          }
        }
        return !done
      }
      if motion?.inFlight == false { _ = render(start) }
      else { frames.start(on: panels.first(where: { ($0.contentView as? CanvasView)?.globalBounds.contains(point) == true })?.screen, render: render) }
    }
  }
}

private final class CanvasView: NSView {
  override var isFlipped: Bool { true }
  var offset = CGPoint.zero, primary = false, bottomInset: CGFloat = 0
  var globalBounds: CGRect { bounds.offsetBy(dx: offset.x, dy: offset.y) }
  var manual = false
  var onStroke: (([CGPoint]) -> Void)?
  var onErase: (([CGPoint]) -> Void)?
  private var trail = [CGPoint]()
  private var activeStroke: Drawing?
  private var erasing = false
  private var inkTrail = InkTrail(capacity: 36, lifetime: 0.34)
  private var trailFade: Task<Void, Never>?
  let trailView = InkTrailView(frame: .zero)
  let pointer = PointerView(frame: CGRect(x: 0, y: 0, width: 220, height: 110))
  var marks = [UUID: Drawing]()
  var banner: GlassNote?
  override init(frame: NSRect) {
    super.init(frame: frame)
    trailView.frame = bounds
    trailView.autoresizingMask = [.width, .height]
    addSubview(trailView)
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
    clearInkTrail()
    let drawing = Drawing(frame: bounds)
    drawing.color = glacier
    drawing.stroke = 5.2
    drawing.inkIsFilled = true
    addSubview(drawing, positioned: .below, relativeTo: pointer)
    activeStroke = drawing
    append(event)
  }
  override func mouseDragged(with event: NSEvent) { append(event) }
  override func mouseUp(with event: NSEvent) {
    append(event)
    finishStroke()
  }
  override func rightMouseDown(with event: NSEvent) {
    guard manual else { return }
    finishStroke()
    erasing = true
    eraseStroke(event)
  }
  override func rightMouseDragged(with event: NSEvent) {
    guard manual, erasing else { return }
    eraseStroke(event)
  }
  override func rightMouseUp(with event: NSEvent) {
    guard manual, erasing else { return }
    eraseStroke(event)
    erasing = false
  }
  private func eraseStroke(_ event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    onErase?([CGPoint(x: point.x + offset.x, y: point.y + offset.y)])
  }
  private func append(_ event: NSEvent) {
    guard let activeStroke, manual else { return }
    let point = convert(event.locationInWindow, from: nil)
    if let last = trail.last, hypot(point.x - last.x, point.y - last.y) < 1.3 { return }
    trail.append(point)
    activeStroke.ink = InkRibbon.outline(for: trail, baseWidth: 5.2, profile: .pen)
    activeStroke.needsDisplay = true
    if trail.count >= 2048 {
      finishStroke()
      mouseDown(with: event)
    }
  }
  func finishStroke() {
    activeStroke?.removeFromSuperview()
    activeStroke = nil
    erasing = false
    let global = trail.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
    trail.removeAll(keepingCapacity: true)
    if !global.isEmpty { onStroke?(global) }
  }
  /// Adds a point to the live agent-cursor ink trail (local rendering only).
  func appendInkTrail(globalPoint: CGPoint, at time: TimeInterval, gesture: CursorGesture = .pointing) {
    let local = CGPoint(x: globalPoint.x - offset.x, y: globalPoint.y - offset.y)
    guard bounds.contains(local) else { return }
    trailFade?.cancel()
    trailFade = nil
    trailView.baseWidth = gesture == .dragging ? 14 : 10
    if inkTrail.append(local, at: time) {
      trailView.update(points: inkTrail.points(at: time))
    }
  }
  func fadeInkTrail() {
    trailFade?.cancel()
    guard !inkTrail.isEmpty else {
      trailView.clear()
      return
    }
    trailFade = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let now = tick()
        self.inkTrail.prune(now: now)
        let points = self.inkTrail.points(at: now)
        self.trailView.update(points: points)
        if points.isEmpty {
          self.trailFade = nil
          return
        }
        do { try await pause(16) } catch { return }
      }
    }
  }
  func clearInkTrail() {
    trailFade?.cancel()
    trailFade = nil
    inkTrail.clear()
    trailView.clear()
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
    erasing = false
    clearInkTrail()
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
  func position(_ frame: CursorMotionFrame, tool: Tool, arrived: Bool, still: Bool) {
    let point = frame.position
    pointer.isHidden = !globalBounds.contains(point)
    guard !pointer.isHidden else { return }
    let x = point.x - offset.x
    let y = point.y - offset.y
    pointer.tip = CGPoint(x: x > bounds.width - 146 ? 170 : 35, y: y > bounds.height - 84 ? 65 : 22)
    pointer.setFrameOrigin(CGPoint(x: x - pointer.tip.x, y: y - pointer.tip.y))
    pointer.action = tool
    pointer.arrived = arrived
    pointer.update(frame, still: still)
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
  var inkIsFilled = false
  var shape = CGRect.zero
  var style = "", color = glacier, stroke: CGFloat = 3
  /// Hit test in the drawing view's local coordinates, used by the right-drag eraser.
  func contains(localPoint point: CGPoint) -> Bool {
    if let noteFrame, noteFrame.contains(CGPoint(x: point.x + frame.minX, y: point.y + frame.minY)) { return true }
    if let ink {
      return ink.boundingBoxOfPath.insetBy(dx: -8, dy: -8).contains(point)
    }
    let area = shape.isEmpty ? bounds : shape
    return area.insetBy(dx: -10, dy: -10).contains(point)
  }
  var noteFrame: CGRect?
  func callout(_ value: String, canvas: CanvasView, avoiding: [CGRect] = []) {
    let width = min(canvas.bounds.width - 24, max(118, min(350, CGFloat(value.count * 15 + 36))))
    let note = NSHostingView(rootView: AnnotationText(value: value, accent: color).frame(width: width))
    let target = shape.offsetBy(dx: frame.minX, dy: frame.minY)
    let box = AnnotationEngine.place(note.fittingSize, by: target, in: canvas.bounds,
      avoiding: avoiding + canvas.marks.values.compactMap { $0.noteFrame })
    noteFrame = box
    note.frame = box.offsetBy(dx: -frame.minX, dy: -frame.minY)
    addSubview(note)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      note.alphaValue = 0
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        note.animator().alphaValue = 1
      }
    }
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
      if inkIsFilled {
        c.addPath(path)
        c.setShadow(offset: .zero, blur: 9, color: color.withAlphaComponent(0.5).cgColor)
        c.setFillColor(color.cgColor)
        c.fillPath()
        c.setShadow(offset: .zero, blur: 0, color: nil)
        c.addPath(path)
        c.setLineWidth(1.1)
        c.setStrokeColor(NSColor.white.withAlphaComponent(0.5).cgColor)
        c.strokePath()
        return
      }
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

/// Renders the transient tapered ink ribbon behind the agent cursor.
private final class InkTrailView: NSView {
  override var isFlipped: Bool { true }
  var baseWidth: CGFloat = 10 {
    didSet { if oldValue != baseWidth { needsDisplay = true } }
  }
  private var points = [CGPoint]()

  func update(points: [CGPoint]) {
    guard points != self.points else { return }
    self.points = points
    needsDisplay = true
  }
  func clear() {
    guard !points.isEmpty else { return }
    points.removeAll(keepingCapacity: true)
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    guard points.count > 1, let c = NSGraphicsContext.current?.cgContext else { return }
    let path = InkRibbon.outline(for: points, baseWidth: baseWidth, profile: .trail)
    guard !path.isEmpty else { return }
    c.saveGState()
    defer { c.restoreGState() }
    c.setLineJoin(.round)
    c.addPath(path)
    c.setShadow(offset: .zero, blur: 12, color: glacier.withAlphaComponent(0.55).cgColor)
    c.setFillColor(glacier.withAlphaComponent(0.9).cgColor)
    c.fillPath()
    c.setShadow(offset: .zero, blur: 0, color: nil)
    c.addPath(path)
    c.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
    c.setLineWidth(1.1)
    c.strokePath()
  }
}

private final class PointerView: NSView {
  override var isFlipped: Bool { true }
  var tip = CGPoint.zero, action: Tool = .move_mouse, arrived = false
  private var heading: CGFloat = 0
  private var blur: CGFloat = 0
  private var gesture: CursorGesture = .pointing
  // Keep a fixed arrow and align its visible tip to the actual event coordinates.
  // The local prototype carries the 28 pt sprite. Other builds use AppKit's arrow.
  private static let sprite: (image: NSImage, hotSpot: CGPoint) = {
    if let url = Bundle.main.url(forResource: "CUACursor", withExtension: "tiff"),
      let image = NSImage(contentsOf: url) {
      return (image, CGPoint(x: 4, y: 5))
    }
    return (NSCursor.arrow.image, NSCursor.arrow.hotSpot)
  }()

  func update(_ frame: CursorMotionFrame, still: Bool) {
    gesture = frame.gesture
    let speed = frame.speed
    if still || speed < 0.5 {
      if still { heading = 0 }
      blur = still ? 0 : max(0, blur * 0.72)
    } else {
      let next = atan2(frame.velocity.y, frame.velocity.x) + .pi
      let delta = atan2(sin(next - heading), cos(next - heading))
      heading += delta * 0.7
      blur = min(1, speed / 1500)
    }
    needsDisplay = true
  }
  private var label: String {
    if gesture == .dragging { return "拖拽" }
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
    let sprite = Self.sprite
    let scale: CGFloat = gesture == .pressing ? 0.92 : (gesture == .dragging ? 1.04 : 1)
    c.scaleBy(x: scale, y: scale)
    let bounds = CGRect(origin: CGPoint(x: -sprite.hotSpot.x, y: -sprite.hotSpot.y), size: sprite.image.size)
    if blur > 0.02 {
      for step in stride(from: 3, through: 1, by: -1) {
        let offset = CGFloat(step) * (2.5 + 4.5 * blur)
        sprite.image.draw(in: bounds.offsetBy(dx: cos(heading) * offset, dy: sin(heading) * offset),
          from: .zero, operation: .sourceOver, fraction: 0.1 * blur, respectFlipped: true, hints: nil)
      }
    }
    if gesture == .dragging {
      c.setLineWidth(2.2)
      c.setStrokeColor(glacier.withAlphaComponent(0.75).cgColor)
      c.strokeEllipse(in: CGRect(x: -9, y: -9, width: 18, height: 18))
    }
    sprite.image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1,
      respectFlipped: true, hints: nil)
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
