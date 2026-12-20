// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation

// Pure coordinate conversion math (D04). No window server, screen or event access.
//
// Conventions:
// - Global / Quartz coordinates: origin at the primary display's upper-left corner,
//   +X right, +Y down, measured in points. Display and window frames use this space.
//   Displays placed left of or above the primary display have negative coordinates.
// - Normalized coordinates: unit square, origin at the top-left, +X right, +Y down
//   (range 0...1, edges inclusive). This matches OCRLocator's output.
// - OCR (Vision) coordinates: unit square, origin at the bottom-left, +Y up. They are
//   converted with the ocr* functions.
// - AppKit screen coordinates: origin at the primary display's bottom-left, +Y up.
// - Every conversion validates its inputs and throws CoordinateMappingError instead of
//   silently clamping genuinely invalid values. Values within 1e-9 of a boundary are
//   accepted and snapped to the boundary to absorb floating-point round-off.
//
// The caller supplies display frames already converted to global points (top-left
// origin); AppKit's NSScreen.frame (bottom-left origin) must be flipped first with
// appKitToGlobal(_:) or an equivalent transform.

enum CoordinateMappingError: Error, LocalizedError, Equatable {
  case nonFinite
  case emptySize
  case pointOutsideBounds
  case rectOutsideBounds
  case invalidScale
  case unknownDisplay(UInt32)
  case invalidLayout(String)

  var errorDescription: String? {
    switch self {
    case .nonFinite: return "坐标或尺寸包含无效数值"
    case .emptySize: return "尺寸必须大于 0"
    case .pointOutsideBounds: return "坐标超出有效范围"
    case .rectOutsideBounds: return "矩形超出有效范围或尺寸为负"
    case .invalidScale: return "缩放比例无效"
    case .unknownDisplay(let id): return "未知显示器：\(id)"
    case .invalidLayout(let reason): return "显示器布局无效：\(reason)"
    }
  }
}

/// One display in global (Quartz) point coordinates with its backing scale factor.
struct DisplayInfo: Equatable, Sendable {
  let id: UInt32
  let name: String
  /// Frame in global points, top-left origin, +Y down. The primary display starts at (0, 0).
  let frame: CGRect
  /// Backing scale factor in pixels per point (1.0 non-Retina, 2.0 Retina, fractional allowed).
  let scale: CGFloat
  let isPrimary: Bool

  init(id: UInt32, name: String = "", frame: CGRect, scale: CGFloat = 1, isPrimary: Bool = false)
    throws
  {
    guard frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite,
      frame.height.isFinite
    else { throw CoordinateMappingError.nonFinite }
    guard frame.size.width > 0, frame.size.height > 0 else {
      throw CoordinateMappingError.emptySize
    }
    guard scale.isFinite, scale > 0 else { throw CoordinateMappingError.invalidScale }
    if isPrimary, frame.origin != .zero {
      throw CoordinateMappingError.invalidLayout("主屏幕左上角必须位于 (0, 0)")
    }
    self.id = id
    self.name = name
    self.frame = frame
    self.scale = scale
    self.isPrimary = isPrimary
  }

  var size: CGSize { frame.size }
  var pixelsPerPoint: CGFloat { scale }
  /// Pixel bounds relative to this display's top-left corner.
  var pixelSize: CGSize { CGSize(width: frame.width * scale, height: frame.height * scale) }
  func contains(_ globalPoint: CGPoint) -> Bool { frame.contains(globalPoint) }
}

/// Display arrangement. Exactly one primary display, anchored at global origin (0, 0).
struct ScreenLayout: Equatable, Sendable {
  let displays: [DisplayInfo]
  let primary: DisplayInfo

  init(displays: [DisplayInfo]) throws {
    guard !displays.isEmpty else {
      throw CoordinateMappingError.invalidLayout("至少需要一个显示器")
    }
    guard Set(displays.map(\.id)).count == displays.count else {
      throw CoordinateMappingError.invalidLayout("显示器 ID 重复")
    }
    let primaries = displays.filter(\.isPrimary)
    guard primaries.count == 1 else {
      throw CoordinateMappingError.invalidLayout("必须且只能有一个主显示器")
    }
    guard primaries[0].frame.origin == .zero else {
      throw CoordinateMappingError.invalidLayout("主屏幕左上角必须位于 (0, 0)")
    }
    self.displays = displays
    self.primary = primaries[0]
  }

  static func single(width: CGFloat, height: CGFloat, scale: CGFloat = 2, name: String = "Primary")
    throws -> ScreenLayout
  {
    try ScreenLayout(displays: [
      DisplayInfo(
        id: 1, name: name, frame: CGRect(x: 0, y: 0, width: width, height: height), scale: scale,
        isPrimary: true)
    ])
  }

  /// Height of the primary display in points, used to flip between AppKit and Quartz Y axes.
  var primaryHeight: CGFloat { primary.frame.height }

  /// Union of all display frames (may include gaps between displays).
  var boundingBox: CGRect {
    displays.dropFirst().reduce(displays[0].frame) { $0.union($1.frame) }
  }

  func display(withID id: UInt32) -> DisplayInfo? { displays.first { $0.id == id } }

  /// Display whose frame contains the global point (CGRect half-open hit testing; the
  /// first display in the layout wins if mirrored frames overlap).
  func display(containing globalPoint: CGPoint) -> DisplayInfo? {
    guard globalPoint.x.isFinite, globalPoint.y.isFinite else { return nil }
    return displays.first { $0.frame.contains(globalPoint) }
  }

  func isOnAnyDisplay(_ globalPoint: CGPoint) -> Bool { display(containing: globalPoint) != nil }

  /// True when the whole rect area lies inside a single display. Zero-size rects count.
  func isRectInsideAnyDisplay(_ rect: CGRect) -> Bool {
    guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite,
      rect.size.height.isFinite, rect.size.width >= 0, rect.size.height >= 0
    else { return false }
    return displays.contains { display in
      rect.minX >= display.frame.minX
        && rect.maxX <= display.frame.maxX
        && rect.minY >= display.frame.minY
        && rect.maxY <= display.frame.maxY
    }
  }
}

/// Image geometry: pixel dimensions plus the global point rectangle the image depicts.
/// For a Retina window screenshot of a 800x600 pt window, pixelSize is 1600x1200 and
/// region is the window's 800x600 pt frame, giving 2.0 pixels per point.
struct ImageGeometry: Equatable, Sendable {
  let pixelSize: CGSize
  let region: CGRect

  init(pixelSize: CGSize, region: CGRect) throws {
    guard pixelSize.width.isFinite, pixelSize.height.isFinite, region.origin.x.isFinite,
      region.origin.y.isFinite, region.width.isFinite, region.height.isFinite
    else { throw CoordinateMappingError.nonFinite }
    guard pixelSize.width > 0, pixelSize.height > 0, region.size.width > 0,
      region.size.height > 0
    else {
      throw CoordinateMappingError.emptySize
    }
    self.pixelSize = pixelSize
    self.region = region
  }

  var pixelsPerPointX: CGFloat { pixelSize.width / region.width }
  var pixelsPerPointY: CGFloat { pixelSize.height / region.height }

  /// Nominal uniform scale when both axes agree within 1e-9 relative; nil for anisotropic images.
  var uniformScale: CGFloat? {
    let x = pixelsPerPointX
    let y = pixelsPerPointY
    let tolerance = 1e-9 * max(1, abs(x), abs(y))
    return abs(x - y) <= tolerance ? x : nil
  }
}

/// Pure coordinate mapper. One instance wraps a ScreenLayout; all math is side-effect free.
struct CoordinateMapper: Equatable, Sendable {
  /// Absolute tolerance used only at inclusive boundaries.
  static let boundaryTolerance: CGFloat = 1e-9
  static let unitRect = CGRect(x: 0, y: 0, width: 1, height: 1)

  let layout: ScreenLayout

  init(layout: ScreenLayout) { self.layout = layout }

  init(displays: [DisplayInfo]) throws { self.layout = try ScreenLayout(displays: displays) }

  init(singleWidth: CGFloat, singleHeight: CGFloat, scale: CGFloat = 2) throws {
    self.layout = try ScreenLayout.single(width: singleWidth, height: singleHeight, scale: scale)
  }

  // MARK: - Image pixels <-> normalized (top-left)

  func imagePixelToNormalized(_ point: CGPoint, image: ImageGeometry) throws -> CGPoint {
    let p = try Self.bounded(point, in: CGRect(origin: .zero, size: image.pixelSize))
    return CGPoint(x: p.x / image.pixelSize.width, y: p.y / image.pixelSize.height)
  }

  func normalizedToImagePixel(_ point: CGPoint, image: ImageGeometry) throws -> CGPoint {
    let p = try Self.bounded(point, in: Self.unitRect)
    return CGPoint(x: p.x * image.pixelSize.width, y: p.y * image.pixelSize.height)
  }

  // MARK: - Normalized <-> global

  func normalizedToGlobal(_ point: CGPoint, in region: CGRect) throws -> CGPoint {
    let size = try Self.validSize(of: region)
    let p = try Self.bounded(point, in: Self.unitRect)
    return CGPoint(x: region.minX + p.x * size.width, y: region.minY + p.y * size.height)
  }

  func globalToNormalized(_ point: CGPoint, in region: CGRect) throws -> CGPoint {
    _ = try Self.validSize(of: region)
    let p = try Self.bounded(point, in: region)
    return CGPoint(x: (p.x - region.minX) / region.width, y: (p.y - region.minY) / region.height)
  }

  // MARK: - Image pixels <-> global

  func imagePixelToGlobal(_ point: CGPoint, image: ImageGeometry) throws -> CGPoint {
    let normalized = try imagePixelToNormalized(point, image: image)
    return try normalizedToGlobal(normalized, in: image.region)
  }

  func globalToImagePixel(_ point: CGPoint, image: ImageGeometry) throws -> CGPoint {
    let normalized = try globalToNormalized(point, in: image.region)
    return try normalizedToImagePixel(normalized, image: image)
  }

  // MARK: - Rectangles

  func normalizedRectToGlobal(_ rect: CGRect, in region: CGRect) throws -> CGRect {
    let size = try Self.validSize(of: region)
    let r = try Self.boundedRect(rect, in: Self.unitRect)
    return CGRect(
      x: region.minX + r.minX * size.width, y: region.minY + r.minY * size.height,
      width: r.width * size.width, height: r.height * size.height)
  }

  func globalRectToNormalized(_ rect: CGRect, in region: CGRect) throws -> CGRect {
    _ = try Self.validSize(of: region)
    let r = try Self.boundedRect(rect, in: region)
    return CGRect(
      x: (r.minX - region.minX) / region.width, y: (r.minY - region.minY) / region.height,
      width: r.width / region.width, height: r.height / region.height)
  }

  // MARK: - Window-relative points

  func windowToGlobal(_ point: CGPoint, windowFrame: CGRect) throws -> CGPoint {
    let size = try Self.validSize(of: windowFrame)
    let p = try Self.bounded(point, in: CGRect(origin: .zero, size: size))
    return CGPoint(x: windowFrame.minX + p.x, y: windowFrame.minY + p.y)
  }

  func globalToWindow(_ point: CGPoint, windowFrame: CGRect) throws -> CGPoint {
    _ = try Self.validSize(of: windowFrame)
    let p = try Self.bounded(point, in: windowFrame)
    return CGPoint(x: p.x - windowFrame.minX, y: p.y - windowFrame.minY)
  }

  /// Window-relative point -> image pixel through global coordinates. Works for cropped
  /// images too: both the window and the image region bound the point.
  func windowToImagePixel(_ point: CGPoint, windowFrame: CGRect, image: ImageGeometry) throws
    -> CGPoint
  {
    try globalToImagePixel(try windowToGlobal(point, windowFrame: windowFrame), image: image)
  }

  /// Image pixel -> window-relative point through global coordinates.
  func imagePixelToWindow(_ point: CGPoint, image: ImageGeometry, windowFrame: CGRect) throws
    -> CGPoint
  {
    try globalToWindow(try imagePixelToGlobal(point, image: image), windowFrame: windowFrame)
  }

  // MARK: - OCR (Vision, bottom-left normalized) coordinates

  /// Vision normalized point (bottom-left origin) -> top-left normalized point.
  static func normalizedPoint(fromOCR point: CGPoint) throws -> CGPoint {
    let p = try bounded(point, in: unitRect)
    return CGPoint(x: p.x, y: 1 - p.y)
  }

  /// Top-left normalized point -> Vision normalized point (bottom-left origin).
  static func ocrPoint(fromNormalized point: CGPoint) throws -> CGPoint {
    let p = try bounded(point, in: unitRect)
    return CGPoint(x: p.x, y: 1 - p.y)
  }

  /// Vision normalized rect (bottom-left origin) -> top-left normalized rect.
  static func normalizedRect(fromOCR rect: CGRect) throws -> CGRect {
    let r = try boundedRect(rect, in: unitRect)
    return CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
  }

  /// Top-left normalized rect -> Vision normalized rect (bottom-left origin).
  static func ocrRect(fromNormalized rect: CGRect) throws -> CGRect {
    let r = try boundedRect(rect, in: unitRect)
    return CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
  }

  func ocrPointToGlobal(_ point: CGPoint, in region: CGRect) throws -> CGPoint {
    try normalizedToGlobal(try Self.normalizedPoint(fromOCR: point), in: region)
  }

  func globalPointToOCR(_ point: CGPoint, in region: CGRect) throws -> CGPoint {
    try Self.ocrPoint(fromNormalized: try globalToNormalized(point, in: region))
  }

  func ocrRectToGlobal(_ rect: CGRect, in region: CGRect) throws -> CGRect {
    try normalizedRectToGlobal(try Self.normalizedRect(fromOCR: rect), in: region)
  }

  func globalRectToOCR(_ rect: CGRect, in region: CGRect) throws -> CGRect {
    try Self.ocrRect(fromNormalized: try globalRectToNormalized(rect, in: region))
  }

  // MARK: - Displays and multi-display conversion

  /// Display containing the global point, or nil when the point is off every display / invalid.
  func display(containing point: CGPoint) -> DisplayInfo? {
    layout.display(containing: point)
  }

  func display(withID id: UInt32) -> DisplayInfo? { layout.display(withID: id) }

  /// Global point -> point relative to a display's top-left corner. Accepts negative
  /// global coordinates for displays placed left of or above the primary display.
  func globalToDisplayLocal(_ point: CGPoint, displayID: UInt32) throws -> CGPoint {
    guard let display = layout.display(withID: displayID) else {
      throw CoordinateMappingError.unknownDisplay(displayID)
    }
    let p = try Self.bounded(point, in: display.frame)
    return CGPoint(x: p.x - display.frame.minX, y: p.y - display.frame.minY)
  }

  /// Display-local point -> global point.
  func displayLocalToGlobal(_ point: CGPoint, displayID: UInt32) throws -> CGPoint {
    guard let display = layout.display(withID: displayID) else {
      throw CoordinateMappingError.unknownDisplay(displayID)
    }
    let size = try Self.validSize(of: display.frame)
    let p = try Self.bounded(point, in: CGRect(origin: .zero, size: size))
    return CGPoint(x: display.frame.minX + p.x, y: display.frame.minY + p.y)
  }

  /// Display-local point -> display-local pixel using that display's backing scale.
  func displayLocalToPixel(_ point: CGPoint, displayID: UInt32) throws -> CGPoint {
    guard let display = layout.display(withID: displayID) else {
      throw CoordinateMappingError.unknownDisplay(displayID)
    }
    let size = try Self.validSize(of: display.frame)
    let p = try Self.bounded(point, in: CGRect(origin: .zero, size: size))
    return CGPoint(x: p.x * display.scale, y: p.y * display.scale)
  }

  /// A retina-aware image of the whole display, for OCRLocator + CoordinateMapper.
  func displayImageGeometry(displayID: UInt32) throws -> ImageGeometry {
    guard let display = layout.display(withID: displayID) else {
      throw CoordinateMappingError.unknownDisplay(displayID)
    }
    return try ImageGeometry(pixelSize: display.pixelSize, region: display.frame)
  }

  // MARK: - Retina scaling helpers

  func pointToPixel(_ point: CGPoint, scale: CGFloat) throws -> CGPoint {
    _ = try Self.validScale(scale)
    try Self.validateFinite(point)
    return CGPoint(x: point.x * scale, y: point.y * scale)
  }

  func pixelToPoint(_ point: CGPoint, scale: CGFloat) throws -> CGPoint {
    _ = try Self.validScale(scale)
    try Self.validateFinite(point)
    return CGPoint(x: point.x / scale, y: point.y / scale)
  }

  // MARK: - AppKit (bottom-left) <-> Quartz (top-left) global flips

  func appKitToGlobal(_ point: CGPoint) throws -> CGPoint {
    try Self.validateFinite(point)
    return CGPoint(x: point.x, y: layout.primaryHeight - point.y)
  }

  func globalToAppKit(_ point: CGPoint) throws -> CGPoint {
    try Self.validateFinite(point)
    return CGPoint(x: point.x, y: layout.primaryHeight - point.y)
  }

  func appKitToGlobal(_ rect: CGRect) throws -> CGRect {
    let r = try Self.validRectShape(rect)
    return CGRect(
      x: r.minX, y: layout.primaryHeight - r.maxY, width: r.width, height: r.height)
  }

  func globalToAppKit(_ rect: CGRect) throws -> CGRect {
    let r = try Self.validRectShape(rect)
    return CGRect(
      x: r.minX, y: layout.primaryHeight - r.maxY, width: r.width, height: r.height)
  }

  // MARK: - Validation helpers

  private static func validateFinite(_ point: CGPoint) throws {
    guard point.x.isFinite, point.y.isFinite else { throw CoordinateMappingError.nonFinite }
  }

  private static func validScale(_ scale: CGFloat) throws -> CGFloat {
    guard scale.isFinite, scale > 0 else { throw CoordinateMappingError.invalidScale }
    return scale
  }

  /// Validates a non-empty region with finite origin and size.
  @discardableResult
  private static func validSize(of rect: CGRect) throws -> CGSize {
    guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite,
      rect.size.height.isFinite
    else { throw CoordinateMappingError.nonFinite }
    guard rect.size.width > 0, rect.size.height > 0 else {
      throw CoordinateMappingError.emptySize
    }
    return rect.size
  }

  /// Validates finite, non-negative width/height.
  private static func validRectShape(_ rect: CGRect) throws -> CGRect {
    guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.size.width.isFinite,
      rect.size.height.isFinite
    else { throw CoordinateMappingError.nonFinite }
    // CGRect.width/height return absolute values; only size keeps the sign.
    guard rect.size.width >= 0, rect.size.height >= 0 else {
      throw CoordinateMappingError.rectOutsideBounds
    }
    return rect
  }

  /// Validates a point within [min, max] on both axes (edges inclusive with tolerance)
  /// and snaps it to the bounds.
  private static func bounded(_ point: CGPoint, in rect: CGRect) throws -> CGPoint {
    try validateFinite(point)
    let t = boundaryTolerance
    guard point.x >= rect.minX - t, point.x <= rect.maxX + t, point.y >= rect.minY - t,
      point.y <= rect.maxY + t
    else { throw CoordinateMappingError.pointOutsideBounds }
    return CGPoint(
      x: min(max(point.x, rect.minX), rect.maxX), y: min(max(point.y, rect.minY), rect.maxY))
  }

  /// Validates a non-negative rect contained in bounds (edges inclusive with tolerance)
  /// and snaps it to the bounds.
  private static func boundedRect(_ rect: CGRect, in bounds: CGRect) throws -> CGRect {
    let r = try validRectShape(rect)
    let t = boundaryTolerance
    guard r.minX >= bounds.minX - t, r.minY >= bounds.minY - t, r.maxX <= bounds.maxX + t,
      r.maxY <= bounds.maxY + t
    else { throw CoordinateMappingError.rectOutsideBounds }
    let minX = min(max(r.minX, bounds.minX), bounds.maxX)
    let minY = min(max(r.minY, bounds.minY), bounds.maxY)
    let maxX = min(max(r.maxX, bounds.minX), bounds.maxX)
    let maxY = min(max(r.maxY, bounds.minY), bounds.maxY)
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }
}
