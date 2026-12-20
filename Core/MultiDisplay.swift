// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

// Multi-display overview extracted from Skydive's thumbnail-view design:
// - MultiDisplayLayout orders displays (left/top/right/bottom), marks the display under the
//   pointer and decides which display is shown large.
// - MultiDisplayPlan lays out one large display plus a thumbnail strip.
// - MultiDisplayComposer paints captures into that plan, outlines the active thumbnail and
//   draws per-display labels.
// - MultiDisplayCapture captures every display with ScreenCaptureKit on demand.
//
// Coordinate spaces:
// - Display frames are global Quartz points (top-left origin, +Y down).
// - Plan rectangles are in "canvas points" with a top-left origin, +Y down. The rendered
//   CGImage has canvasSize * renderScale pixels.
// - The plan never changes click coordinates: Skyflare still clicks in global/window points.

enum MultiDisplayError: Error, LocalizedError, Equatable {
  case invalidPlan(String)
  case captureFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidPlan(let reason): return "多屏布局无效：\(reason)"
    case .captureFailed(let reason): return "多屏截图失败：\(reason)"
    }
  }
}

/// Ordered multi-display snapshot plus active/large selection.
struct MultiDisplayLayout: Equatable, Sendable {
  let screen: ScreenLayout
  /// Displays ordered left to right, then top to bottom, then by id.
  let order: [UInt32]
  /// Display under the pointer, or the primary display when the pointer is outside all screens.
  let activeID: UInt32
  /// Display shown in the large view (peek override, otherwise activeID).
  let largeID: UInt32

  init(displays: [DisplayInfo], cursor: CGPoint? = nil, peek: UInt32? = nil) throws {
    let layout = try ScreenLayout(displays: displays)
    self.screen = layout
    self.order = displays.sorted { a, b in
      if a.frame.minX != b.frame.minX { return a.frame.minX < b.frame.minX }
      if a.frame.minY != b.frame.minY { return a.frame.minY < b.frame.minY }
      return a.id < b.id
    }.map(\.id)
    let pointerDisplay = cursor.flatMap { layout.display(containing: $0) }
    self.activeID = pointerDisplay?.id ?? layout.primary.id
    if let peek, layout.display(withID: peek) != nil {
      self.largeID = peek
    } else {
      self.largeID = self.activeID
    }
  }

  var isMultiDisplay: Bool { screen.displays.count > 1 }
  var orderedDisplays: [DisplayInfo] { order.compactMap { screen.display(withID: $0) } }
  var activeDisplay: DisplayInfo { screen.display(withID: activeID) ?? screen.primary }
  var largeDisplay: DisplayInfo { screen.display(withID: largeID) ?? activeDisplay }
  var thumbnails: [DisplayInfo] { orderedDisplays }

  /// JSON-friendly layout description for the model context. It carries geometry only.
  func contextJSON() -> [String: Any] {
    [
      "activeDisplayID": Int(activeID),
      "largeDisplayID": Int(largeID),
      "thumbnailOrder": order.map { Int($0) },
      "coordinateSpace": "global desktop points, top-left of primary display, +Y down",
      "note": "缩略图按 x、y 排序；activeDisplayID 是鼠标所在屏，largeDisplayID 是大视图显示的屏。",
      "displays": orderedDisplays.map { display in
        [
          "id": Int(display.id),
          "name": display.name,
          "bounds": [
            Double(display.frame.minX), Double(display.frame.minY), Double(display.frame.width),
            Double(display.frame.height),
          ],
          "scale": Double(display.scale),
          "primary": display.isPrimary,
        ] as [String: Any]
      },
    ]
  }

  /// Builds a layout from the current NSScreen arrangement. AppKit's bottom-left screen
  /// frames are flipped into global Quartz top-left coordinates using the primary height.
  @MainActor
  static func current(cursor: CGPoint? = nil, peek: UInt32? = nil) throws -> MultiDisplayLayout {
    let screens = NSScreen.screens
    guard !screens.isEmpty else { throw CoordinateMappingError.invalidLayout("没有可用显示器") }
    let primaryScreen = screens.first(where: { $0.frame.origin == .zero }) ?? screens[0]
    let primaryHeight = primaryScreen.frame.height
    var displays = [DisplayInfo]()
    displays.reserveCapacity(screens.count)
    var usedIDs = Set<UInt32>()
    for (index, screen) in screens.enumerated() {
      let frame = CGRect(
        x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width,
        height: screen.frame.height)
      var id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint32Value ?? UInt32(index + 1)
      if usedIDs.contains(id) { id = UInt32(0xFFFF_0000 + index) }
      usedIDs.insert(id)
      let info = try DisplayInfo(
        id: id, name: screen.localizedName, frame: frame, scale: max(0.5, screen.backingScaleFactor),
        isPrimary: screen === primaryScreen)
      displays.append(info)
    }
    return try MultiDisplayLayout(displays: displays, cursor: cursor, peek: peek)
  }
}

/// Geometry of the Skydive-style overview: one large view on top and a thumbnail strip below.
struct MultiDisplayPlan: Equatable, Sendable {
  let layout: MultiDisplayLayout
  let canvasSize: CGSize
  let largeRect: CGRect
  let thumbnailRects: [UInt32: CGRect]
  let thumbnailOrder: [UInt32]
  let largeDisplayID: UInt32
  let activeDisplayID: UInt32
  let thumbnailHeight: CGFloat

  init(
    layout: MultiDisplayLayout, maxLargeSize: CGSize = CGSize(width: 1280, height: 800),
    preferredThumbnailHeight: CGFloat = 112, gap: CGFloat = 12, padding: CGFloat = 14
  ) throws {
    guard maxLargeSize.width.isFinite, maxLargeSize.height.isFinite,
      maxLargeSize.width >= 160, maxLargeSize.height >= 120
    else { throw MultiDisplayError.invalidPlan("大视图尺寸过小或无效") }
    guard preferredThumbnailHeight.isFinite, preferredThumbnailHeight >= 24,
      preferredThumbnailHeight <= 360
    else { throw MultiDisplayError.invalidPlan("缩略图高度无效") }
    guard gap.isFinite, gap >= 0, padding.isFinite, padding >= 0 else {
      throw MultiDisplayError.invalidPlan("间距无效")
    }
    self.layout = layout
    self.largeDisplayID = layout.largeID
    self.activeDisplayID = layout.activeID
    self.thumbnailOrder = layout.order

    let largeFrame = layout.largeDisplay.frame
    let largeAspect = largeFrame.width / largeFrame.height
    var largeWidth = maxLargeSize.width
    var largeHeight = largeWidth / largeAspect
    if largeHeight > maxLargeSize.height {
      largeHeight = maxLargeSize.height
      largeWidth = largeHeight * largeAspect
    }

    let aspects = layout.orderedDisplays.map { $0.frame.width / $0.frame.height }
    let gapTotal = gap * CGFloat(max(0, aspects.count - 1))
    let available = max(1, maxLargeSize.width - gapTotal)
    let aspectTotal = max(0.001, aspects.reduce(0, +))
    let fitHeight = available / aspectTotal
    let thumbHeight = min(preferredThumbnailHeight, fitHeight)
    let widths = aspects.map { $0 * thumbHeight }
    let stripWidth = widths.reduce(0, +) + gapTotal
    let contentWidth = max(largeWidth, stripWidth)
    self.thumbnailHeight = thumbHeight
    self.canvasSize = CGSize(
      width: contentWidth + padding * 2,
      height: padding + largeHeight + gap + thumbHeight + padding)
    self.largeRect = CGRect(
      x: padding + (contentWidth - largeWidth) / 2, y: padding, width: largeWidth,
      height: largeHeight)
    var rects = [UInt32: CGRect]()
    var x = padding + (contentWidth - stripWidth) / 2
    let stripY = padding + largeHeight + gap
    for (display, width) in zip(layout.orderedDisplays, widths) {
      rects[display.id] = CGRect(x: x, y: stripY, width: width, height: thumbHeight)
      x += width + gap
    }
    self.thumbnailRects = rects
  }

  /// The thumbnail (or large display) under a canvas point, used for "peek" interactions.
  func displayID(atCanvasPoint point: CGPoint) -> UInt32? {
    guard point.x.isFinite, point.y.isFinite else { return nil }
    for id in thumbnailOrder {
      if thumbnailRects[id]?.contains(point) == true { return id }
    }
    return largeRect.contains(point) ? largeDisplayID : nil
  }

  /// Maps a point in the large view (canvas coordinates) to global desktop points.
  func globalPoint(forLargeViewCanvasPoint point: CGPoint) throws -> CGPoint {
    guard largeRect.contains(point) else { throw CoordinateMappingError.pointOutsideBounds }
    let mapper = CoordinateMapper(layout: layout.screen)
    let normalized = CGPoint(
      x: (point.x - largeRect.minX) / largeRect.width,
      y: (point.y - largeRect.minY) / largeRect.height)
    return try mapper.normalizedToGlobal(normalized, in: layout.largeDisplay.frame)
  }

  /// Maps a global desktop point on the large display into canvas coordinates. Points on
  /// another display return nil.
  func largeViewCanvasPoint(forGlobalPoint point: CGPoint) -> CGPoint? {
    let frame = layout.largeDisplay.frame
    guard frame.contains(point) else { return nil }
    return CGPoint(
      x: largeRect.minX + (point.x - frame.minX) / frame.width * largeRect.width,
      y: largeRect.minY + (point.y - frame.minY) / frame.height * largeRect.height)
  }

  /// Maps a canvas point inside a thumbnail to normalized (0...1) coordinates of that
  /// display's own picture. Returns nil outside every thumbnail.
  func normalizedPoint(inThumbnailAtCanvasPoint point: CGPoint) -> (displayID: UInt32, point: CGPoint)? {
    for id in thumbnailOrder {
      guard let rect = thumbnailRects[id], rect.contains(point) else { continue }
      return (
        id,
        CGPoint(
          x: (point.x - rect.minX) / rect.width, y: (point.y - rect.minY) / rect.height)
      )
    }
    return nil
  }
}

/// One captured display picture. The image may be larger than the plan rectangle; the
/// composer always aspect-fills it into the assigned rectangle.
struct CapturedDisplay {
  let displayID: UInt32
  let image: CGImage
}

struct MultiDisplayOverview {
  let layout: MultiDisplayLayout
  let plan: MultiDisplayPlan
  let image: CGImage

  func jpegDataURL(quality: CGFloat = 0.72) throws -> String {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw MultiDisplayError.captureFailed("无法创建多屏截图编码器") }
    let q = min(1, max(0.1, quality))
    CGImageDestinationAddImage(
      destination, image,
      [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw MultiDisplayError.captureFailed("多屏截图压缩失败")
    }
    return "data:image/jpeg;base64," + (data as Data).base64EncodedString()
  }
}

enum MultiDisplayComposer {
  /// Paints the large view and thumbnails into a new sRGB image. The active thumbnail gets
  /// a red outline; every tile gets a dark label pill with the display name and id.
  static func compose(
    plan: MultiDisplayPlan, images: [UInt32: CGImage], renderScale: CGFloat = 1
  ) throws -> CGImage {
    let scale = renderScale.isFinite && renderScale > 0 ? renderScale : 1
    let width = max(1, Int((plan.canvasSize.width * scale).rounded(.up)))
    let height = max(1, Int((plan.canvasSize.height * scale).rounded(.up)))
    guard
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw MultiDisplayError.captureFailed("无法创建合成画布") }
    context.scaleBy(x: scale, y: scale)
    context.interpolationQuality = .medium
    context.setFillColor(CGColor(red: 0.043, green: 0.071, blue: 0.125, alpha: 1))
    context.fill(CGRect(origin: .zero, size: plan.canvasSize))

    // CoreGraphics uses a bottom-left origin; plan rectangles are top-left.
    func cgRect(_ rect: CGRect) -> CGRect {
      CGRect(
        x: rect.minX, y: plan.canvasSize.height - rect.maxY, width: rect.width, height: rect.height)
    }

    func drawImage(_ image: CGImage, in topLeftRect: CGRect) {
      let target = cgRect(topLeftRect)
      context.saveGState()
      context.clip(to: target)
      // Aspect-fill within target rather than stretching.
      let imageAspect = CGFloat(image.width) / CGFloat(max(1, image.height))
      let targetAspect = target.width / max(1, target.height)
      var drawRect = target
      if imageAspect > targetAspect {
        let newWidth = target.height * imageAspect
        drawRect = CGRect(
          x: target.midX - newWidth / 2, y: target.minY, width: newWidth, height: target.height)
      } else if imageAspect < targetAspect {
        let newHeight = target.width / imageAspect
        drawRect = CGRect(
          x: target.minX, y: target.midY - newHeight / 2, width: target.width, height: newHeight)
      }
      context.draw(image, in: drawRect)
      context.restoreGState()
    }

    if let image = images[plan.largeDisplayID] {
      drawImage(image, in: plan.largeRect)
    } else {
      let target = cgRect(plan.largeRect)
      context.setFillColor(CGColor(red: 0.09, green: 0.13, blue: 0.2, alpha: 1))
      context.fill(target)
    }

    let labelAttributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
      .foregroundColor: NSColor.white,
    ]
    for id in plan.thumbnailOrder {
      guard let rect = plan.thumbnailRects[id] else { continue }
      let target = cgRect(rect)
      context.saveGState()
      context.addPath(CGPath(roundedRect: target, cornerWidth: 6, cornerHeight: 6, transform: nil))
      context.clip()
      if let image = images[id] {
        drawImage(image, in: rect)
      } else {
        context.setFillColor(CGColor(red: 0.11, green: 0.16, blue: 0.24, alpha: 1))
        context.fill(target)
      }
      context.restoreGState()
      // Label pill at the bottom-left of each thumbnail.
      let display = plan.layout.screen.display(withID: id)
      let labelString = "\(id)·\(display?.name ?? "Display")"
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(string: labelString, attributes: labelAttributes))
      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      var leading: CGFloat = 0
      let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
      let pillHeight = ceil(ascent + descent) + 6
      let pill = CGRect(
        x: target.minX + 5, y: target.minY + 5, width: min(target.width - 10, textWidth + 12),
        height: pillHeight)
      context.setFillColor(CGColor(red: 0.02, green: 0.05, blue: 0.1, alpha: 0.78))
      context.addPath(
        CGPath(roundedRect: pill, cornerWidth: pillHeight / 2, cornerHeight: pillHeight / 2, transform: nil))
      context.fillPath()
      context.textPosition = CGPoint(x: pill.minX + 6, y: pill.minY + 3 + descent)
      CTLineDraw(line, context)
      // Red outline marks the display that currently contains the physical pointer.
      if id == plan.activeDisplayID {
        let inset = target.insetBy(dx: 1.8, dy: 1.8)
        context.setStrokeColor(CGColor(red: 1, green: 0.25, blue: 0.2, alpha: 1))
        context.setLineWidth(3)
        context.addPath(
          CGPath(roundedRect: inset, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.strokePath()
      }
    }
    guard let result = context.makeImage() else {
      throw MultiDisplayError.captureFailed("无法生成多屏总览图像")
    }
    return result
  }
}

@MainActor
enum MultiDisplayCapture {
  /// Captures all current displays and returns a composed overview. Returns nil when there is
  /// only one display (the single-display path keeps using the existing window frame).
  static func currentOverview(
    cursor: CGPoint? = nil, peek: UInt32? = nil) async throws -> MultiDisplayOverview? {
    let layout = try MultiDisplayLayout.current(cursor: cursor, peek: peek)
    guard layout.isMultiDisplay else { return nil }
    let captures = try await capture(layout: layout, maxEdge: 1600)
    let plan = try MultiDisplayPlan(layout: layout)
    let image = try MultiDisplayComposer.compose(plan: plan, images: captures)
    return MultiDisplayOverview(layout: layout, plan: plan, image: image)
  }

  /// Captures every display in the layout using ScreenCaptureKit. Skyflare's own running
  /// application windows are excluded so the HUD/annotation layer does not appear in the
  /// overview. Task cancellation is checked between displays.
  static func capture(layout: MultiDisplayLayout, maxEdge: Int = 1600) async throws -> [UInt32: CGImage] {
    let content: SCShareableContent
    do {
      content = try await SCShareableContent.excludingDesktopWindows(
        false, onScreenWindowsOnly: true)
    } catch {
      throw MultiDisplayError.captureFailed(
        (error as? LocalizedError)?.errorDescription ?? "无法访问屏幕内容")
    }
    let ownPID = ProcessInfo.processInfo.processIdentifier
    let ownApps = content.applications.filter { $0.processID == ownPID }
    let edge = max(320, min(4096, maxEdge))
    var results = [UInt32: CGImage]()
    for display in layout.orderedDisplays {
      try Task.checkCancellation()
      guard let scDisplay = content.displays.first(where: { $0.displayID == display.id }) else {
        throw MultiDisplayError.captureFailed("找不到显示器 \(display.name)")
      }
      let filter = SCContentFilter(
        display: scDisplay, excludingApplications: ownApps, exceptingWindows: [])
      let config = SCStreamConfiguration()
      let aspect = display.frame.width / max(1, display.frame.height)
      let backingWidth = Int((display.frame.width * max(1, display.scale)).rounded(.up))
      config.width = max(2, min(edge, backingWidth))
      config.height = max(2, Int((CGFloat(config.width) / aspect).rounded()))
      config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
      config.queueDepth = 1
      config.showsCursor = true
      config.capturesAudio = false
      do {
        let image = try await SCScreenshotManager.captureImage(
          contentFilter: filter, configuration: config)
        results[display.id] = image
      } catch {
        if error is CancellationError { throw error }
        throw MultiDisplayError.captureFailed(
          "\(display.name): " + ((error as? LocalizedError)?.errorDescription ?? "截屏失败"))
      }
    }
    return results
  }
}
