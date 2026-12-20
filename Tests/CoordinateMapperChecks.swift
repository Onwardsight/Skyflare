// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation

// D08 offline checks for Core/CoordinateMapper.swift (pure math, no system access).
//
// Standalone run:
//   swiftc -DCOORDINATE_CHECKS_MAIN Core/CoordinateMapper.swift Tests/CoordinateMapperChecks.swift -o /tmp/sf-coordinate-checks && /tmp/sf-coordinate-checks

enum CoordinateMapperChecks {
  static func run() -> Int32 {
    var count = 0
    var failures: [String] = []

    func check(_ condition: Bool, _ name: String) {
      count += 1
      if !condition {
        failures.append(name)
        print("  FAIL [coordinate] \(name)")
      }
    }

    func expectThrow(
      _ name: String, _ expected: CoordinateMappingError, _ body: () throws -> Void
    ) {
      count += 1
      do {
        try body()
        failures.append(name)
        print("  FAIL [coordinate] \(name) (expected \(expected), no error)")
      } catch {
        guard let mappingError = error as? CoordinateMappingError else {
          failures.append(name)
          print("  FAIL [coordinate] \(name) (unexpected error \(error))")
          return
        }
        if mappingError != expected {
          failures.append(name)
          print("  FAIL [coordinate] \(name) (expected \(expected), got \(mappingError))")
        }
      }
    }

    func expectInvalidLayout(_ name: String, _ body: () throws -> Void) {
      count += 1
      do {
        try body()
        failures.append(name)
        print("  FAIL [coordinate] \(name) (expected invalidLayout, no error)")
      } catch let error as CoordinateMappingError {
        if case .invalidLayout = error { return }
        failures.append(name)
        print("  FAIL [coordinate] \(name) (unexpected error \(error))")
      } catch {
        failures.append(name)
        print("  FAIL [coordinate] \(name) (unexpected error \(error))")
      }
    }

    func close(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 1e-9) -> Bool {
      abs(a - b) <= tolerance * max(1, abs(a), abs(b))
    }
    func close(_ a: CGPoint, _ b: CGPoint) -> Bool { close(a.x, b.x) && close(a.y, b.y) }
    func close(_ a: CGRect, _ b: CGRect) -> Bool {
      close(a.minX, b.minX) && close(a.minY, b.minY) && close(a.width, b.width)
        && close(a.height, b.height)
    }

    // --- Fixtures: primary (0,0 1440x900 @2x), display left/above (negative, 1x), right (@2x) ---

    let primary = try! DisplayInfo(
      id: 1, name: "主屏", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2,
      isPrimary: true)
    let left = try! DisplayInfo(
      id: 2, name: "左屏", frame: CGRect(x: -1280, y: -200, width: 1280, height: 720), scale: 1)
    let right = try! DisplayInfo(
      id: 3, name: "右屏", frame: CGRect(x: 1440, y: 100, width: 1920, height: 1080), scale: 2)
    let mapper = try! CoordinateMapper(displays: [primary, left, right])
    let image = try! ImageGeometry(
      pixelSize: CGSize(width: 1600, height: 1200), region: CGRect(x: 100, y: 50, width: 800, height: 600))
    let region = CGRect(x: 0, y: 0, width: 1000, height: 500)
    let negativeRegion = CGRect(x: -1280, y: -200, width: 1280, height: 720)

    // --- DisplayInfo validation ---

    check(primary.pixelSize == CGSize(width: 2880, height: 1800), "primary pixel size uses scale")
    check(primary.contains(CGPoint(x: 10, y: 10)) && !primary.contains(CGPoint(x: 1440, y: 0)), "display contains uses half-open bounds")
    expectInvalidLayout("primary display must start at origin") {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 10, y: 0, width: 100, height: 100), isPrimary: true)
    }
    expectThrow("display rejects NaN origin", .nonFinite) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: CGFloat.nan, y: 0, width: 100, height: 100))
    }
    expectThrow("display rejects infinite width", .nonFinite) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100))
    }
    expectThrow("display rejects zero width", .emptySize) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 0, height: 100))
    }
    expectThrow("display rejects negative height", .emptySize) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 100, height: -5))
    }
    expectThrow("display rejects zero scale", .invalidScale) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: 0)
    }
    expectThrow("display rejects negative scale", .invalidScale) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: -2)
    }
    expectThrow("display rejects NaN scale", .invalidScale) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: .nan)
    }
    expectThrow("display rejects infinite scale", .invalidScale) {
      _ = try DisplayInfo(id: 9, frame: CGRect(x: 0, y: 0, width: 100, height: 100), scale: .infinity)
    }

    // --- ScreenLayout validation ---

    expectInvalidLayout("layout requires at least one display") { _ = try ScreenLayout(displays: []) }
    expectInvalidLayout("layout requires a primary display") {
      _ = try ScreenLayout(displays: [left])
    }
    let secondPrimary = try! DisplayInfo(
      id: 4, frame: CGRect(x: 0, y: 0, width: 500, height: 500), isPrimary: true)
    expectInvalidLayout("layout rejects two primary displays") {
      _ = try ScreenLayout(displays: [primary, secondPrimary])
    }
    let duplicateID = try! DisplayInfo(
      id: 1, frame: CGRect(x: 1440, y: 0, width: 500, height: 500))
    expectInvalidLayout("layout rejects duplicate display ids") {
      _ = try ScreenLayout(displays: [primary, duplicateID])
    }
    let single = try! ScreenLayout.single(width: 1440, height: 900, scale: 2)
    check(single.boundingBox == CGRect(x: 0, y: 0, width: 1440, height: 900), "single layout bounds")
    check(
      mapper.layout.boundingBox
        == CGRect(x: -1280, y: -200, width: 4640, height: 1380),
      "multi-display bounding box includes negative and positive origins")
    check(mapper.layout.primaryHeight == 900, "primary height exposed for AppKit flips")
    check(
      mapper.layout.display(withID: 3) == right && mapper.layout.display(withID: 42) == nil,
      "display lookup by id")

    // --- ImageGeometry validation ---

    check(image.pixelsPerPointX == 2 && image.pixelsPerPointY == 2, "Retina 2x pixels per point")
    check(image.uniformScale == 2, "uniform Retina scale detected")
    let anisotropic = try! ImageGeometry(
      pixelSize: CGSize(width: 1600, height: 600), region: CGRect(x: 0, y: 0, width: 800, height: 600))
    check(
      anisotropic.pixelsPerPointX == 2 && anisotropic.pixelsPerPointY == 1
        && anisotropic.uniformScale == nil,
      "anisotropic image has no uniform scale")
    expectThrow("image rejects zero pixel width", .emptySize) {
      _ = try ImageGeometry(pixelSize: CGSize(width: 0, height: 10), region: region)
    }
    expectThrow("image rejects negative region width", .emptySize) {
      _ = try ImageGeometry(
        pixelSize: CGSize(width: 10, height: 10),
        region: CGRect(x: 0, y: 0, width: -10, height: 20))
    }
    expectThrow("image rejects NaN region origin", .nonFinite) {
      _ = try ImageGeometry(
        pixelSize: CGSize(width: 10, height: 10),
        region: CGRect(x: CGFloat.nan, y: 0, width: 10, height: 20))
    }
    expectThrow("image rejects infinite pixel height", .nonFinite) {
      _ = try ImageGeometry(
        pixelSize: CGSize(width: 10, height: CGFloat.infinity), region: region)
    }

    // --- Image pixels <-> normalized ---

    check(close(try! mapper.imagePixelToNormalized(.zero, image: image), .zero), "pixel origin normalizes to (0,0)")
    check(
      close(try! mapper.imagePixelToNormalized(CGPoint(x: 800, y: 600), image: image), CGPoint(x: 0.5, y: 0.5)),
      "Retina pixel center normalizes to 0.5")
    check(
      close(try! mapper.imagePixelToNormalized(CGPoint(x: 1600, y: 1200), image: image), CGPoint(x: 1, y: 1)),
      "pixel max corner normalizes to (1,1)")
    check(
      close(try! mapper.imagePixelToNormalized(CGPoint(x: 300, y: 200), image: image), CGPoint(x: 0.1875, y: 1.0 / 6.0)),
      "asymmetric pixel point normalizes correctly")
    expectThrow("pixel x -1 rejected", .pointOutsideBounds) {
      _ = try mapper.imagePixelToNormalized(CGPoint(x: -1, y: 0), image: image)
    }
    expectThrow("pixel x 1601 rejected", .pointOutsideBounds) {
      _ = try mapper.imagePixelToNormalized(CGPoint(x: 1601, y: 0), image: image)
    }
    expectThrow("pixel y 1201 rejected", .pointOutsideBounds) {
      _ = try mapper.imagePixelToNormalized(CGPoint(x: 0, y: 1201), image: image)
    }
    expectThrow("NaN pixel rejected", .nonFinite) {
      _ = try mapper.imagePixelToNormalized(CGPoint(x: CGFloat.nan, y: 0), image: image)
    }
    check(
      close(try! mapper.normalizedToImagePixel(CGPoint(x: 0.25, y: 0.5), image: image), CGPoint(x: 400, y: 600)),
      "normalized (0.25,0.5) maps to pixel (400,600)")
    check(
      (try! mapper.normalizedToImagePixel(CGPoint(x: 1, y: 1), image: image) == CGPoint(x: 1600, y: 1200))
        && (try! mapper.normalizedToImagePixel(.zero, image: image) == .zero),
      "normalized corners map to pixel corners")
    expectThrow("normalized x below 0 rejected", .pointOutsideBounds) {
      _ = try mapper.normalizedToImagePixel(CGPoint(x: -0.001, y: 0.5), image: image)
    }
    expectThrow("normalized y above 1 rejected", .pointOutsideBounds) {
      _ = try mapper.normalizedToImagePixel(CGPoint(x: 0.5, y: 1.001), image: image)
    }
    check(
      close(try! mapper.normalizedToImagePixel(CGPoint(x: 1.0 + 5e-10, y: 0.5), image: image), CGPoint(x: 1600, y: 600)),
      "normalized boundary tolerance snaps to edge")
    expectThrow("normalized 1 + 1e-6 rejected", .pointOutsideBounds) {
      _ = try mapper.normalizedToImagePixel(CGPoint(x: 1.0 + 1e-6, y: 0.5), image: image)
    }

    // --- Normalized <-> global ---

    check(
      try! mapper.normalizedToGlobal(.zero, in: image.region) == CGPoint(x: 100, y: 50),
      "normalized origin maps to region origin")
    check(
      try! mapper.normalizedToGlobal(CGPoint(x: 1, y: 1), in: image.region) == CGPoint(x: 900, y: 650),
      "normalized far corner maps to region far corner")
    check(
      close(try! mapper.normalizedToGlobal(CGPoint(x: 0.25, y: 0.5), in: image.region), CGPoint(x: 300, y: 350)),
      "normalized (0.25,0.5) maps inside region")
    check(
      try! mapper.normalizedToGlobal(CGPoint(x: 0.5, y: 0.5), in: image.region) == CGPoint(x: 500, y: 350),
      "normalized center maps to region center")
    check(
      try! mapper.normalizedToGlobal(.zero, in: negativeRegion) == CGPoint(x: -1280, y: -200),
      "negative region origin maps correctly")
    check(
      try! mapper.normalizedToGlobal(CGPoint(x: 1, y: 1), in: negativeRegion) == CGPoint(x: 0, y: 520),
      "negative region far corner maps to (0,520)")
    check(
      try! mapper.normalizedToGlobal(CGPoint(x: 0.5, y: 0.5), in: negativeRegion) == CGPoint(x: -640, y: 160),
      "negative region center maps correctly")
    check(
      (try! mapper.globalToNormalized(CGPoint(x: 100, y: 50), in: image.region) == .zero)
        && (try! mapper.globalToNormalized(CGPoint(x: 900, y: 650), in: image.region) == CGPoint(x: 1, y: 1))
        && close(try! mapper.globalToNormalized(CGPoint(x: 300, y: 350), in: image.region), CGPoint(x: 0.25, y: 0.5)),
      "global points normalize back correctly")
    expectThrow("global point outside region rejected", .pointOutsideBounds) {
      _ = try mapper.globalToNormalized(CGPoint(x: 99, y: 50), in: image.region)
    }
    expectThrow("NaN global point rejected", .nonFinite) {
      _ = try mapper.globalToNormalized(CGPoint(x: CGFloat.nan, y: 50), in: image.region)
    }
    expectThrow("normalized beyond 1 rejected for region", .pointOutsideBounds) {
      _ = try mapper.normalizedToGlobal(CGPoint(x: 1.2, y: 0.5), in: image.region)
    }
    expectThrow("normalized NaN rejected for region", .nonFinite) {
      _ = try mapper.normalizedToGlobal(CGPoint(x: 0.5, y: CGFloat.nan), in: image.region)
    }
    expectThrow("zero width region rejected", .emptySize) {
      _ = try mapper.normalizedToGlobal(.zero, in: CGRect(x: 0, y: 0, width: 0, height: 10))
    }
    expectThrow("NaN region rejected", .nonFinite) {
      _ = try mapper.normalizedToGlobal(.zero, in: CGRect(x: 0, y: CGFloat.nan, width: 10, height: 10))
    }

    // --- Image pixels <-> global (Retina) ---

    check(
      try! mapper.imagePixelToGlobal(CGPoint(x: 300, y: 200), image: image) == CGPoint(x: 250, y: 150),
      "Retina pixel maps to global point")
    check(
      (try! mapper.imagePixelToGlobal(CGPoint(x: 1600, y: 1200), image: image) == CGPoint(x: 900, y: 650))
        && (try! mapper.imagePixelToGlobal(.zero, image: image) == CGPoint(x: 100, y: 50)),
      "Retina image corners map to region corners")
    check(
      (try! mapper.globalToImagePixel(CGPoint(x: 250, y: 150), image: image) == CGPoint(x: 300, y: 200))
        && (try! mapper.globalToImagePixel(CGPoint(x: 900, y: 650), image: image) == CGPoint(x: 1600, y: 1200))
        && (try! mapper.globalToImagePixel(CGPoint(x: 100, y: 50), image: image) == .zero),
      "global points map back to Retina pixels")
    expectThrow("global point left of image rejected", .pointOutsideBounds) {
      _ = try mapper.globalToImagePixel(CGPoint(x: 99.9, y: 50), image: image)
    }
    let samples = [
      CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0.25, y: 0.5), CGPoint(x: 0.7, y: 0.3),
      CGPoint(x: 0.02, y: 0.98),
    ]
    let roundTrips = samples.allSatisfy { sample in
      guard
        let pixel = try? mapper.normalizedToImagePixel(sample, image: image),
        let global = try? mapper.imagePixelToGlobal(pixel, image: image),
        let backPixel = try? mapper.globalToImagePixel(global, image: image),
        let back = try? mapper.imagePixelToNormalized(backPixel, image: image)
      else { return false }
      return close(back, sample)
    }
    check(roundTrips, "normalized -> pixel -> global -> pixel -> normalized round trip")

    let negativeImage = try! ImageGeometry(
      pixelSize: CGSize(width: 1280, height: 720), region: negativeRegion)
    let negativeGlobal = try! mapper.imagePixelToGlobal(CGPoint(x: 100, y: 200), image: negativeImage)
    check(
      negativeGlobal == CGPoint(x: -1180, y: 0)
        && close(try! mapper.globalToImagePixel(negativeGlobal, image: negativeImage), CGPoint(x: 100, y: 200)),
      "negative-origin Retina-1x image round trips through global points")

    // --- Window-relative points ---

    let window = CGRect(x: 100, y: 50, width: 800, height: 600)
    check(
      try! mapper.windowToGlobal(CGPoint(x: 150, y: 100), windowFrame: window) == CGPoint(x: 250, y: 150),
      "window point maps to global point")
    check(
      (try! mapper.windowToGlobal(.zero, windowFrame: window) == CGPoint(x: 100, y: 50))
        && (try! mapper.windowToGlobal(CGPoint(x: 800, y: 600), windowFrame: window) == CGPoint(x: 900, y: 650)),
      "window corners map to window frame corners")
    expectThrow("window point -1 rejected", .pointOutsideBounds) {
      _ = try mapper.windowToGlobal(CGPoint(x: -1, y: 0), windowFrame: window)
    }
    expectThrow("window point beyond width rejected", .pointOutsideBounds) {
      _ = try mapper.windowToGlobal(CGPoint(x: 601, y: 10), windowFrame: CGRect(x: 0, y: 0, width: 600, height: 400))
    }
    check(
      try! mapper.globalToWindow(CGPoint(x: 250, y: 150), windowFrame: window) == CGPoint(x: 150, y: 100),
      "global point maps to window point")
    expectThrow("global point left of window rejected", .pointOutsideBounds) {
      _ = try mapper.globalToWindow(CGPoint(x: 99, y: 60), windowFrame: window)
    }
    let negativeWindow = CGRect(x: -1280, y: -200, width: 1280, height: 720)
    check(
      (try! mapper.windowToGlobal(.zero, windowFrame: negativeWindow) == CGPoint(x: -1280, y: -200))
        && (try! mapper.globalToWindow(CGPoint(x: -1, y: 520), windowFrame: negativeWindow) == CGPoint(x: 1279, y: 720)),
      "window with negative origin round trips")
    expectThrow("zero-size window rejected", .emptySize) {
      _ = try mapper.windowToGlobal(.zero, windowFrame: CGRect(x: 0, y: 0, width: 0, height: 100))
    }
    expectThrow("NaN window frame rejected", .nonFinite) {
      _ = try mapper.globalToWindow(.zero, windowFrame: CGRect(x: 0, y: 0, width: CGFloat.nan, height: 100))
    }

    // Window <-> image pixel (window and image share the same region, Retina 2x).
    check(
      try! mapper.windowToImagePixel(CGPoint(x: 150, y: 100), windowFrame: window, image: image) == CGPoint(x: 300, y: 200),
      "window point maps to Retina image pixel")
    check(
      try! mapper.imagePixelToWindow(CGPoint(x: 300, y: 200), image: image, windowFrame: window) == CGPoint(x: 150, y: 100),
      "Retina image pixel maps back to window point")
    check(
      try! mapper.windowToImagePixel(CGPoint(x: 640, y: 360), windowFrame: negativeWindow, image: negativeImage) == CGPoint(x: 640, y: 360),
      "negative-origin window maps to its 1x image pixel")
    let cropped = try! ImageGeometry(
      pixelSize: CGSize(width: 800, height: 600), region: CGRect(x: 200, y: 100, width: 400, height: 300))
    check(
      (try! mapper.imagePixelToWindow(.zero, image: cropped, windowFrame: window) == CGPoint(x: 100, y: 50))
        && (try! mapper.imagePixelToWindow(CGPoint(x: 800, y: 600), image: cropped, windowFrame: window) == CGPoint(x: 500, y: 350))
        && (try! mapper.windowToImagePixel(CGPoint(x: 100, y: 50), windowFrame: window, image: cropped) == .zero),
      "cropped image inside a window converts through global coordinates")
    expectThrow("window point outside cropped image rejected", .pointOutsideBounds) {
      _ = try mapper.windowToImagePixel(CGPoint(x: 50, y: 20), windowFrame: window, image: cropped)
    }

    // --- Rects ---

    check(
      close(try! mapper.normalizedRectToGlobal(CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25), in: image.region), CGRect(x: 300, y: 350, width: 400, height: 150)),
      "normalized rect maps to global rect")
    check(
      close(try! mapper.globalRectToNormalized(CGRect(x: 300, y: 350, width: 400, height: 150), in: image.region), CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)),
      "global rect maps back to normalized rect")
    expectThrow("normalized rect exceeding 1 rejected", .rectOutsideBounds) {
      _ = try mapper.normalizedRectToGlobal(CGRect(x: 0.8, y: 0, width: 0.3, height: 0.1), in: image.region)
    }
    expectThrow("normalized rect with negative width rejected", .rectOutsideBounds) {
      _ = try mapper.normalizedRectToGlobal(CGRect(x: 0.5, y: 0, width: -0.1, height: 0.1), in: image.region)
    }
    expectThrow("normalized NaN rect rejected", .nonFinite) {
      _ = try mapper.normalizedRectToGlobal(CGRect(x: CGFloat.nan, y: 0, width: 0.1, height: 0.1), in: image.region)
    }
    expectThrow("global rect outside region rejected", .rectOutsideBounds) {
      _ = try mapper.globalRectToNormalized(CGRect(x: 0, y: 0, width: 2000, height: 100), in: image.region)
    }
    expectThrow("global rect with negative height rejected", .rectOutsideBounds) {
      _ = try mapper.globalRectToNormalized(CGRect(x: 100, y: 100, width: 50, height: -10), in: image.region)
    }
    check(
      close(try! mapper.normalizedRectToGlobal(CGRect(x: 1, y: 1, width: 0, height: 0), in: image.region), CGRect(x: 900, y: 650, width: 0, height: 0)),
      "zero-size normalized rect at corner is accepted")
    check(
      close(try! mapper.normalizedRectToGlobal(CGRect(x: 0, y: 0, width: 1 + 5e-10, height: 0.5), in: image.region), CGRect(x: 100, y: 50, width: 800, height: 300)),
      "normalized rect boundary tolerance snaps to edge")
    expectThrow("normalized rect 1 + 1e-6 rejected", .rectOutsideBounds) {
      _ = try mapper.normalizedRectToGlobal(CGRect(x: 0, y: 0, width: 1 + 1e-6, height: 0.5), in: image.region)
    }

    // --- OCR bottom-left normalized coordinates ---

    check(
      close(try! CoordinateMapper.normalizedPoint(fromOCR: CGPoint(x: 0.2, y: 0.1)), CGPoint(x: 0.2, y: 0.9))
        && close(try! CoordinateMapper.normalizedPoint(fromOCR: CGPoint(x: 0.2, y: 0.9)), CGPoint(x: 0.2, y: 0.1)),
      "OCR bottom-left points flip to top-left normalized")
    check(
      close(try! CoordinateMapper.ocrPoint(fromNormalized: CGPoint(x: 0.3, y: 0.7)), CGPoint(x: 0.3, y: 0.3))
        && (try! CoordinateMapper.ocrPoint(fromNormalized: .zero) == CGPoint(x: 0, y: 1))
        && (try! CoordinateMapper.ocrPoint(fromNormalized: CGPoint(x: 1, y: 1)) == CGPoint(x: 1, y: 0)),
      "top-left normalized points flip back to OCR coordinates")
    check(
      close(try! CoordinateMapper.normalizedRect(fromOCR: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)), CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.4)),
      "OCR rect flips Y to top-left normalized rect")
    check(
      close(try! CoordinateMapper.normalizedRect(fromOCR: CGRect(x: 0, y: 0.9, width: 1, height: 0.1)), CGRect(x: 0, y: 0, width: 1, height: 0.1)),
      "OCR rect near the top becomes a top strip")
    check(
      close(try! CoordinateMapper.ocrRect(fromNormalized: try! CoordinateMapper.normalizedRect(fromOCR: CGRect(x: 0.05, y: 0.25, width: 0.4, height: 0.5))), CGRect(x: 0.05, y: 0.25, width: 0.4, height: 0.5)),
      "OCR rect conversion is an involution")
    expectThrow("OCR point below 0 rejected", .pointOutsideBounds) {
      _ = try CoordinateMapper.normalizedPoint(fromOCR: CGPoint(x: -0.1, y: 0.5))
    }
    expectThrow("OCR point above 1 rejected", .pointOutsideBounds) {
      _ = try CoordinateMapper.ocrPoint(fromNormalized: CGPoint(x: 0.5, y: 1.1))
    }
    expectThrow("OCR NaN point rejected", .nonFinite) {
      _ = try CoordinateMapper.normalizedPoint(fromOCR: CGPoint(x: CGFloat.nan, y: 0.5))
    }
    expectThrow("OCR rect exceeding unit square rejected", .rectOutsideBounds) {
      _ = try CoordinateMapper.normalizedRect(fromOCR: CGRect(x: 0.9, y: 0.5, width: 0.2, height: 0.1))
    }
    expectThrow("OCR rect with negative height rejected", .rectOutsideBounds) {
      _ = try CoordinateMapper.ocrRect(fromNormalized: CGRect(x: 0.2, y: 0.2, width: 0.1, height: -0.1))
    }
    check(
      close(try! mapper.ocrRectToGlobal(CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1), in: region), CGRect(x: 100, y: 50, width: 200, height: 50)),
      "OCR rect converts directly to global rect")
    check(
      close(try! mapper.ocrPointToGlobal(CGPoint(x: 0.2, y: 0.85), in: region), CGPoint(x: 200, y: 75)),
      "OCR centre point converts directly to global point")
    check(
      close(try! mapper.globalRectToOCR(CGRect(x: 100, y: 50, width: 200, height: 50), in: region), CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1)),
      "global rect converts back to OCR rect")
    check(
      close(try! mapper.globalPointToOCR(CGPoint(x: 200, y: 75), in: region), CGPoint(x: 0.2, y: 0.85)),
      "global point converts back to OCR point")
    check(
      close(try! mapper.ocrRectToGlobal(CGRect(x: 0, y: 0.9, width: 1, height: 0.1), in: region), CGRect(x: 0, y: 0, width: 1000, height: 50))
        && close(try! mapper.ocrRectToGlobal(CGRect(x: 0, y: 0, width: 1, height: 0.1), in: region), CGRect(x: 0, y: 450, width: 1000, height: 50)),
      "OCR top strip maps to top of image and bottom strip to bottom")
    let ocrBox = try! CoordinateMapper.normalizedRect(fromOCR: CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1))
    check(
      close(
        try! mapper.normalizedRectToGlobal(ocrBox, in: region),
        try! mapper.ocrRectToGlobal(CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1), in: region)),
      "OCR rect path matches normalized rect path")

    // --- Multi-display hit testing and conversion ---

    check(mapper.display(containing: CGPoint(x: 10, y: 10))?.id == 1, "point on primary display")
    check(mapper.display(containing: CGPoint(x: -1, y: 300))?.id == 2, "negative point on left display")
    check(mapper.display(containing: CGPoint(x: 1439, y: 100))?.id == 1, "last primary point stays on primary")
    check(mapper.display(containing: CGPoint(x: 1440, y: 100))?.id == 3, "half-open edge belongs to the right display")
    check(mapper.display(containing: CGPoint(x: 2000, y: 0)) == nil, "gap above right display has no display")
    check(
      mapper.display(containing: CGPoint(x: -1281, y: 0)) == nil
        && mapper.display(containing: CGPoint(x: CGFloat.nan, y: 0)) == nil,
      "off-display and NaN points return nil")
    check(
      mapper.layout.isOnAnyDisplay(CGPoint(x: -640, y: 160))
        && !mapper.layout.isOnAnyDisplay(CGPoint(x: 1500, y: 0)),
      "isOnAnyDisplay reflects display coverage")
    check(
      mapper.layout.isRectInsideAnyDisplay(CGRect(x: 10, y: 10, width: 100, height: 100))
        && mapper.layout.isRectInsideAnyDisplay(CGRect(x: 10, y: 10, width: 0, height: 0))
        && !mapper.layout.isRectInsideAnyDisplay(CGRect(x: 1400, y: 100, width: 100, height: 100))
        && !mapper.layout.isRectInsideAnyDisplay(CGRect(x: 1500, y: 0, width: 10, height: 10))
        && !mapper.layout.isRectInsideAnyDisplay(CGRect(x: 10, y: 10, width: -1, height: 10))
        && !mapper.layout.isRectInsideAnyDisplay(CGRect(x: CGFloat.nan, y: 10, width: 1, height: 1)),
      "isRectInsideAnyDisplay rejects spanning, gap, negative and NaN rects")

    check(
      (try! mapper.globalToDisplayLocal(CGPoint(x: -1280, y: -200), displayID: 2) == .zero)
        && (try! mapper.globalToDisplayLocal(CGPoint(x: -1, y: 520), displayID: 2) == CGPoint(x: 1279, y: 720))
        && (try! mapper.globalToDisplayLocal(CGPoint(x: -640, y: 160), displayID: 2) == CGPoint(x: 640, y: 360)),
      "negative global points convert to display-local points")
    expectThrow("global point on another display rejected for display-local", .pointOutsideBounds) {
      _ = try mapper.globalToDisplayLocal(CGPoint(x: 10, y: 10), displayID: 2)
    }
    expectThrow("unknown display id rejected", .unknownDisplay(99)) {
      _ = try mapper.globalToDisplayLocal(CGPoint(x: 10, y: 10), displayID: 99)
    }
    check(
      (try! mapper.displayLocalToGlobal(.zero, displayID: 3) == CGPoint(x: 1440, y: 100))
        && (try! mapper.displayLocalToGlobal(CGPoint(x: 1920, y: 1080), displayID: 3) == CGPoint(x: 3360, y: 1180)),
      "display-local corners map to global points")
    expectThrow("display-local point beyond width rejected", .pointOutsideBounds) {
      _ = try mapper.displayLocalToGlobal(CGPoint(x: 1921, y: 0), displayID: 3)
    }
    expectThrow("negative display-local point rejected", .pointOutsideBounds) {
      _ = try mapper.displayLocalToGlobal(CGPoint(x: -1, y: 0), displayID: 3)
    }
    expectThrow("unknown display id rejected for local-to-global", .unknownDisplay(7)) {
      _ = try mapper.displayLocalToGlobal(.zero, displayID: 7)
    }
    check(
      (try! mapper.displayLocalToPixel(CGPoint(x: 100, y: 50), displayID: 1) == CGPoint(x: 200, y: 100))
        && (try! mapper.displayLocalToPixel(CGPoint(x: 100, y: 50), displayID: 2) == CGPoint(x: 100, y: 50))
        && (try! mapper.displayLocalToPixel(CGPoint(x: 100, y: 50), displayID: 3) == CGPoint(x: 200, y: 100)),
      "display-local pixels respect each display's Retina scale")
    expectThrow("display-local pixel conversion bounds check", .pointOutsideBounds) {
      _ = try mapper.displayLocalToPixel(CGPoint(x: 1441, y: 0), displayID: 1)
    }
    let primaryImage = try! mapper.displayImageGeometry(displayID: 1)
    check(
      primaryImage.pixelSize == CGSize(width: 2880, height: 1800)
        && primaryImage.region == CGRect(x: 0, y: 0, width: 1440, height: 900)
        && primaryImage.uniformScale == 2,
      "primary display image geometry is 2x")
    let leftImage = try! mapper.displayImageGeometry(displayID: 2)
    check(
      leftImage.pixelSize == CGSize(width: 1280, height: 720)
        && leftImage.region == CGRect(x: -1280, y: -200, width: 1280, height: 720)
        && leftImage.uniformScale == 1,
      "left display image geometry keeps negative origin and 1x scale")
    expectThrow("display image for unknown id rejected", .unknownDisplay(5)) {
      _ = try mapper.displayImageGeometry(displayID: 5)
    }
    check(
      (try! mapper.imagePixelToGlobal(CGPoint(x: 960, y: 540), image: primaryImage) == CGPoint(x: 480, y: 270))
        && (try! mapper.imagePixelToGlobal(CGPoint(x: 2880, y: 1800), image: primaryImage) == CGPoint(x: 1440, y: 900)),
      "display screenshot pixels map to global points on Retina")
    let localRoundTrip = try! mapper.globalToDisplayLocal(
      try! mapper.imagePixelToGlobal(
        try! mapper.displayLocalToPixel(CGPoint(x: 100, y: 50), displayID: 1), image: primaryImage),
      displayID: 1)
    check(close(localRoundTrip, CGPoint(x: 100, y: 50)), "display-local -> pixel -> global -> local round trip")

    // --- AppKit <-> Quartz global flips ---

    check(try! mapper.appKitToGlobal(CGPoint(x: 100, y: 800)) == CGPoint(x: 100, y: 100), "AppKit point flips to global top-left")
    check(try! mapper.globalToAppKit(CGPoint(x: 100, y: 100)) == CGPoint(x: 100, y: 800), "global point flips to AppKit bottom-left")
    check(
      try! mapper.appKitToGlobal(CGPoint(x: 100, y: 1100)) == CGPoint(x: 100, y: -200),
      "AppKit point on a display above primary maps to negative global y")
    check(
      try! mapper.appKitToGlobal(CGPoint(x: -50, y: 950)) == CGPoint(x: -50, y: -50),
      "AppKit point on a display left and above maps to negative global coordinates")
    check(
      close(try! mapper.appKitToGlobal(CGRect(x: 10, y: 50, width: 100, height: 40)), CGRect(x: 10, y: 810, width: 100, height: 40)),
      "AppKit rect flips to global rect")
    check(
      close(try! mapper.globalToAppKit(CGRect(x: 10, y: 810, width: 100, height: 40)), CGRect(x: 10, y: 50, width: 100, height: 40)),
      "global rect flips to AppKit rect")
    expectThrow("NaN AppKit point rejected", .nonFinite) {
      _ = try mapper.appKitToGlobal(CGPoint(x: CGFloat.nan, y: 0))
    }
    expectThrow("negative AppKit rect rejected", .rectOutsideBounds) {
      _ = try mapper.globalToAppKit(CGRect(x: 0, y: 0, width: 10, height: -5))
    }

    // --- Retina scaling helpers ---

    check(
      (try! mapper.pointToPixel(CGPoint(x: 12.5, y: 3), scale: 2) == CGPoint(x: 25, y: 6))
        && (try! mapper.pixelToPoint(CGPoint(x: 25, y: 6), scale: 2) == CGPoint(x: 12.5, y: 3)),
      "point and pixel conversions at 2x")
    check(
      (try! mapper.pointToPixel(CGPoint(x: 10, y: 10), scale: 1.5) == CGPoint(x: 15, y: 15))
        && (try! mapper.pixelToPoint(CGPoint(x: 30, y: 30), scale: 3) == CGPoint(x: 10, y: 10)),
      "fractional and 3x scaling helpers")
    expectThrow("zero scale rejected by helper", .invalidScale) {
      _ = try mapper.pointToPixel(.zero, scale: 0)
    }
    expectThrow("negative scale rejected by helper", .invalidScale) {
      _ = try mapper.pixelToPoint(.zero, scale: -2)
    }
    expectThrow("NaN scale rejected by helper", .invalidScale) {
      _ = try mapper.pointToPixel(.zero, scale: .nan)
    }
    expectThrow("infinite scale rejected by helper", .invalidScale) {
      _ = try mapper.pointToPixel(.zero, scale: .infinity)
    }
    expectThrow("NaN point rejected by scaling helper", .nonFinite) {
      _ = try mapper.pointToPixel(CGPoint(x: CGFloat.nan, y: 1), scale: 2)
    }

    if failures.isEmpty {
      print("PASS [coordinate] \(count) checks")
      return 0
    }
    print("FAILED [coordinate] \(failures.count)/\(count) checks")
    return 1
  }
}

#if COORDINATE_CHECKS_MAIN
  @main struct CoordinateMapperChecksMain {
    static func main() {
      exit(CoordinateMapperChecks.run())
    }
  }
#endif
