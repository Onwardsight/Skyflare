// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa
import CoreText

// D08 offline checks for Core/OCRLocator.swift.
// Test images are generated locally with CoreGraphics/CoreText; no user data, no network,
// and no input events are involved. Vision runs fully on-device.
//
// Standalone run:
//   swiftc -DOCR_CHECKS_MAIN Core/OCRLocator.swift Tests/OCRLocatorChecks.swift -o /tmp/sf-ocr-checks && /tmp/sf-ocr-checks

struct SyntheticOCRError: Error {}

enum OCRLocatorChecks {
  static func makeTextImage(
    _ lines: [(text: String, fontName: String, fontSize: CGFloat, origin: CGPoint)], size: CGSize
  ) -> CGImage? {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard
      let context = CGContext(
        data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
        bytesPerRow: 0, space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(origin: .zero, size: size))
    for line in lines {
      let font = CTFontCreateWithName(line.fontName as CFString, line.fontSize, nil)
      let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
      ]
      let attributed = NSAttributedString(string: line.text, attributes: attributes)
      let ctLine = CTLineCreateWithAttributedString(attributed)
      context.textPosition = line.origin
      CTLineDraw(ctLine, context)
    }
    return context.makeImage()
  }

  static func run() async -> Int32 {
    var count = 0
    var failures: [String] = []

    func check(_ condition: Bool, _ name: String) {
      count += 1
      if !condition {
        failures.append(name)
        print("  FAIL [ocr] \(name)")
      }
    }

    func expectThrow(_ name: String, _ body: () throws -> Void, _ matches: (Error) -> Bool) {
      count += 1
      do {
        try body()
        failures.append(name)
        print("  FAIL [ocr] \(name) (expected an error, none thrown)")
      } catch {
        if !matches(error) {
          failures.append(name)
          print("  FAIL [ocr] \(name) (unexpected error: \(error))")
        }
      }
    }

    func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1e-6 * max(1, abs(a), abs(b)) }
    func close(_ a: CGPoint, _ b: CGPoint) -> Bool { close(a.x, b.x) && close(a.y, b.y) }
    func close(_ a: CGRect, _ b: CGRect) -> Bool {
      close(a.minX, b.minX) && close(a.minY, b.minY) && close(a.width, b.width)
        && close(a.height, b.height)
    }
    func semaphoreWait(_ semaphore: DispatchSemaphore) { semaphore.wait() }
    func isInvalidOptions(_ error: Error) -> Bool {
      if let e = error as? OCRLocatorError, case .invalidOptions = e { return true }
      return false
    }

    // --- Pure coordinate conversion (Vision lower-left -> top-left normalized) ---

    check(
      close(OCRLocator.visionToTopLeft(CGRect(x: 0.1, y: 0.8, width: 0.2, height: 0.1)), CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1)),
      "Vision box at top-left becomes top-left normalized box")
    check(
      close(OCRLocator.visionToTopLeft(CGRect(x: 0.2, y: 0.1, width: 0.3, height: 0.4)), CGRect(x: 0.2, y: 0.5, width: 0.3, height: 0.4)),
      "Vision box at bottom-left flips Y correctly")
    check(
      close(OCRLocator.visionToTopLeft(CGRect(x: 0, y: 0, width: 1, height: 1)), CGRect(x: 0, y: 0, width: 1, height: 1)),
      "full-image box is unchanged by the flip")
    check(
      close(OCRLocator.topLeftToVision(OCRLocator.visionToTopLeft(CGRect(x: 0.15, y: 0.3, width: 0.25, height: 0.2))), CGRect(x: 0.15, y: 0.3, width: 0.25, height: 0.2)),
      "Vision <-> top-left conversion is an involution")

    // --- Query parsing and normalization ---

    check(OCRLocator.searchTerms(nil).isEmpty, "nil query has no terms")
    check(OCRLocator.searchTerms("   \n\t ").isEmpty, "blank query has no terms")
    check(OCRLocator.searchTerms("save").isEmpty == false && OCRLocator.searchTerms("save") == ["save"], "single term")
    check(
      OCRLocator.searchTerms("  Save   As \n 文件 ") == ["Save", "As", "文件"],
      "query splits on whitespace and trims")
    check(OCRLocator.searchTerms("系统设置") == ["系统设置"], "Chinese query without spaces stays one term")
    check(OCRLocator.normalize("  Save As ") == "saveas", "normalize folds case and removes whitespace")
    check(OCRLocator.normalize("ＳＡＶＥ") == "save", "normalize folds full-width characters")
    check(OCRLocator.normalize("Café") == "cafe", "normalize removes diacritics")
    check(OCRLocator.normalize("已 保存") == "已保存", "normalize removes whitespace between Chinese characters")

    // --- Matching kinds and scores ---

    check(OCRLocator.matchKind(line: "Save", term: "save") == .exact, "case-insensitive exact match")
    check(OCRLocator.matchKind(line: "Save As", term: "save") == .prefix, "prefix match")
    check(OCRLocator.matchKind(line: "保存更改", term: "保存") == .prefix, "Chinese prefix match")
    check(OCRLocator.matchKind(line: "另存为", term: "保存") == nil, "non-matching Chinese term returns nil")
    check(OCRLocator.matchKind(line: "Open Save Folder", term: "save") == .contains, "contains match")
    check(OCRLocator.matchKind(line: "Save", term: "  ") == nil, "blank term never matches")
    check(OCRLocator.matchKind(line: "", term: "save") == nil, "empty line never matches")
    check(OCRLocator.matchKind(line: "保存 更改", term: "保存更改") == .exact, "whitespace-insensitive exact match")
    check(close(OCRLocator.score(kind: .exact, confidence: 0), 1.0), "exact score base 1.0")
    check(close(OCRLocator.score(kind: .exact, confidence: 1), 1.1), "exact score with full confidence 1.1")
    check(close(OCRLocator.score(kind: .prefix, confidence: 0), 0.8), "prefix score base 0.8")
    check(close(OCRLocator.score(kind: .contains, confidence: 0), 0.6), "contains score base 0.6")
    check(
      OCRLocator.score(kind: .contains, confidence: 1) < OCRLocator.score(kind: .prefix, confidence: 0)
        && OCRLocator.score(kind: .prefix, confidence: 1) < OCRLocator.score(kind: .exact, confidence: 0),
      "match kind dominates confidence in score")
    check(close(OCRLocator.score(kind: .contains, confidence: 5), 0.7), "score clamps high confidence")
    check(close(OCRLocator.score(kind: .prefix, confidence: -2), 0.8), "score clamps negative confidence")

    // --- Options validation and request construction ---

    check(OCRLocator.validationError(for: .standard) == nil, "standard options are valid")
    var options = OCRRecognizeOptions.standard
    options.recognitionLanguages = []
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "empty language list rejected")
    options = .standard
    options.recognitionLanguages = ["zh-Hans", "  "]
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "blank language rejected")
    options = .standard
    options.minimumConfidence = -0.1
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "negative minimum confidence rejected")
    options = .standard
    options.minimumConfidence = 1.1
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "minimum confidence above 1 rejected")
    options = .standard
    options.minimumConfidence = .nan
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "NaN minimum confidence rejected")
    options = .standard
    options.maxAlternativesPerLine = 0
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "zero alternatives rejected")
    options = .standard
    options.maxAlternativesPerLine = 11
    check(isInvalidOptions(OCRLocator.validationError(for: options)!), "over 10 alternatives rejected")
    options = .standard
    options.maxAlternativesPerLine = 10
    options.minimumConfidence = 0.5
    options.recognitionLanguages = ["en-US"]
    options.recognitionLevel = .fast
    options.usesLanguageCorrection = false
    check(OCRLocator.validationError(for: options) == nil, "boundary option values accepted")

    let request = OCRLocator.makeRequest(options)
    check(
      request.recognitionLevel == .fast && request.recognitionLanguages == ["en-US"]
        && request.usesLanguageCorrection == false,
      "request copies recognition level, languages and correction flag")
    let accurateRequest = OCRLocator.makeRequest(.standard)
    check(
      accurateRequest.recognitionLevel == .accurate
        && accurateRequest.recognitionLanguages == ["zh-Hans", "en-US"]
        && accurateRequest.usesLanguageCorrection,
      "standard request uses accurate Chinese + English recognition")
    check(OCRLocatorChecks.standardOptionsValid, "standard options constant is valid")

    // --- Response pipeline (fake raw lines) ---

    let rawA = OCRRawLine(text: "Save", confidence: 0.5, visionBoundingBox: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
    let imageSize = CGSize(width: 1000, height: 500)
    var response = OCRLocator.makeResponse(rawLines: [rawA], query: nil, options: .standard, imageSize: imageSize)
    check(response.lines.count == 1 && response.matches.isEmpty && response.queryTerms.isEmpty, "no query yields lines only")
    check(response.imageSize == imageSize, "response keeps image size")
    let line = response.lines[0]
    check(close(line.boundingBox, CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.4)), "line box is top-left normalized")
    check(close(line.center, CGPoint(x: 0.25, y: 0.6)), "line center is box midpoint")
    check(line.confidence == 0.5 && line.text == "Save", "line keeps text and confidence")
    check(line.alternatives.count == 1 && line.alternatives[0].text == "Save", "raw line default alternative includes top candidate")

    let rawTop = OCRRawLine(text: "Top", confidence: 0.9, visionBoundingBox: CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.1))
    let rawBottom = OCRRawLine(text: "Bottom", confidence: 0.9, visionBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1))
    let rawRight = OCRRawLine(text: "TopRight", confidence: 0.8, visionBoundingBox: CGRect(x: 0.6, y: 0.7, width: 0.2, height: 0.1))
    response = OCRLocator.makeResponse(rawLines: [rawBottom, rawRight, rawTop], query: nil, options: .standard, imageSize: imageSize)
    check(response.lines.map(\.text) == ["Top", "TopRight", "Bottom"], "lines sorted top-to-bottom then left-to-right")
    check(close(response.lines[0].boundingBox, CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.1)), "top line top-left y is 1 - maxY")

    var filtered = OCRRecognizeOptions.standard
    filtered.minimumConfidence = 0.6
    response = OCRLocator.makeResponse(
      rawLines: [
        OCRRawLine(text: "low", confidence: 0.5, visionBoundingBox: CGRect(x: 0.1, y: 0.5, width: 0.1, height: 0.1)),
        OCRRawLine(text: "high", confidence: 0.9, visionBoundingBox: CGRect(x: 0.1, y: 0.2, width: 0.1, height: 0.1)),
        OCRRawLine(text: "edge", confidence: 0.6, visionBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1)),
      ], query: nil, options: filtered, imageSize: imageSize)
    check(response.lines.map(\.text) == ["high", "edge"], "minimumConfidence filters below threshold and keeps equal")

    response = OCRLocator.makeResponse(
      rawLines: [OCRRawLine(text: "", confidence: 1, visionBoundingBox: CGRect(x: 0, y: 0, width: 0.1, height: 0.1))],
      query: nil, options: .standard, imageSize: imageSize)
    check(response.lines.isEmpty, "empty recognized text is dropped")
    response = OCRLocator.makeResponse(rawLines: [], query: "save", options: .standard, imageSize: imageSize)
    check(response.lines.isEmpty && response.matches.isEmpty && response.queryTerms == ["save"], "empty raw lines give empty response")

    let alternatives = [
      OCRAlternative(text: "Save", confidence: 0.9), OCRAlternative(text: "Safe", confidence: 0.6),
      OCRAlternative(text: "Sale", confidence: 0.4), OCRAlternative(text: "Sage", confidence: 0.2),
    ]
    var manyOptions = OCRRecognizeOptions.standard
    manyOptions.maxAlternativesPerLine = 2
    response = OCRLocator.makeResponse(
      rawLines: [OCRRawLine(text: "Save", confidence: 0.9, visionBoundingBox: CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.1), alternatives: alternatives)],
      query: nil, options: manyOptions, imageSize: imageSize)
    check(
      response.lines[0].alternatives.map(\.text) == ["Save", "Safe"],
      "alternatives truncated to maxAlternativesPerLine preserving order")

    // Ranking with query.
    let saveRaw = OCRRawLine(text: "Save", confidence: 0.5, visionBoundingBox: CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.1))
    let saveAsRaw = OCRRawLine(text: "Save As", confidence: 0.9, visionBoundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.1))
    let saveAllRaw = OCRRawLine(text: "Save All", confidence: 0.8, visionBoundingBox: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.1))
    let cancelRaw = OCRRawLine(text: "Cancel", confidence: 1.0, visionBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1))
    response = OCRLocator.makeResponse(
      rawLines: [cancelRaw, saveAllRaw, saveAsRaw, saveRaw], query: "save", options: .standard, imageSize: imageSize)
    check(response.queryTerms == ["save"], "query terms echoed in response")
    check(response.lines.count == 4 && response.lines.first?.text == "Save", "lines stay in reading order under query")
    check(response.matches.map(\.line.text) == ["Save", "Save As", "Save All"], "matches exclude non-matches and rank exact first, then prefix by confidence")
    check(response.matches.map(\.kind) == [.exact, .prefix, .prefix], "match kinds exact, prefix, prefix")
    check(response.matches.map(\.term) == ["save", "save", "save"], "single term recorded on every match")
    check(response.bestMatch?.line.text == "Save", "bestMatch is first ranked candidate")
    check(
      close(response.matches[0].score, 1.05) && close(response.matches[1].score, 0.89),
      "match scores combine kind base and confidence")

    response = OCRLocator.makeResponse(
      rawLines: [
        OCRRawLine(text: "My Save", confidence: 1.0, visionBoundingBox: CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.1)),
        OCRRawLine(text: "Save As", confidence: 0.3, visionBoundingBox: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.1)),
      ], query: "save", options: .standard, imageSize: imageSize)
    check(
      response.matches.map(\.kind) == [.prefix, .contains],
      "prefix outranks contains even with much higher confidence")
    check(
      response.matches[0].line.text == "Save As" && response.matches[1].line.text == "My Save",
      "ranking puts prefix above contains")

    response = OCRLocator.makeResponse(
      rawLines: [
        OCRRawLine(text: "Save All", confidence: 0.8, visionBoundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.1))
      ], query: "all cancel", options: .standard, imageSize: imageSize)
    check(
      response.matches.count == 1 && response.matches[0].kind == .contains
        && response.matches[0].term == "all",
      "multiple terms pick the best matching term for each line")

    response = OCRLocator.makeResponse(
      rawLines: [
        OCRRawLine(text: "Open Save", confidence: 0.5, visionBoundingBox: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.1))
      ], query: "ope open", options: .standard, imageSize: imageSize)
    check(
      response.matches.count == 1 && response.matches[0].term == "open"
        && response.matches[0].kind == .prefix,
      "equal-rank terms prefer the longer term")

    response = OCRLocator.makeResponse(
      rawLines: [saveRaw], query: "关闭", options: .standard, imageSize: imageSize)
    check(response.matches.isEmpty && response.queryTerms == ["关闭"] && response.lines.count == 1, "unmatched query returns no matches but keeps lines")
    response = OCRLocator.makeResponse(rawLines: [saveRaw], query: "   ", options: .standard, imageSize: imageSize)
    check(response.matches.isEmpty && response.queryTerms.isEmpty, "blank query behaves like no query")

    // Out-of-range Vision boxes are clamped defensively.
    response = OCRLocator.makeResponse(
      rawLines: [
        OCRRawLine(text: "Edge", confidence: 0.9, visionBoundingBox: CGRect(x: -0.02, y: 0.95, width: 0.2, height: 0.1)),
        OCRRawLine(text: "Wide", confidence: 0.9, visionBoundingBox: CGRect(x: -0.5, y: 0.2, width: 2.0, height: 0.2)),
        OCRRawLine(text: "Bad", confidence: 0.9, visionBoundingBox: CGRect(x: CGFloat.nan, y: 0.2, width: 0.2, height: 0.2)),
      ], query: nil, options: .standard, imageSize: imageSize)
    check(response.lines.map(\.text) == ["Edge", "Wide"], "non-finite Vision boxes are dropped")
    check(
      close(response.lines[0].boundingBox, CGRect(x: 0, y: 0, width: 0.18, height: 0.04999999999999993))
        || (response.lines[0].boundingBox.minX >= 0 && response.lines[0].boundingBox.maxX <= 1
          && response.lines[0].boundingBox.minY >= 0 && response.lines[0].boundingBox.maxY <= 1),
      "partially out-of-range Vision box is clamped into the unit square")
    check(
      response.lines[1].boundingBox.minX == 0 && response.lines[1].boundingBox.maxX == 1
        && response.lines[1].boundingBox.minY == 0.6 && response.lines[1].boundingBox.maxY == 0.8,
      "oversized Vision box clamps to full width")

    // --- Real on-device Vision recognition ---

    guard
      let saveImage = makeTextImage(
        [
          ("Save", "Helvetica-Bold", 64, CGPoint(x: 60, y: 210)),
          ("Save As", "Helvetica-Bold", 56, CGPoint(x: 60, y: 70)),
        ], size: CGSize(width: 600, height: 320)),
      let chineseImage = makeTextImage(
        [
          ("系统设置", "PingFangSC-Regular", 72, CGPoint(x: 40, y: 140)),
          ("保存更改", "PingFangSC-Regular", 60, CGPoint(x: 40, y: 40)),
        ], size: CGSize(width: 700, height: 300)),
      let mixedImage = makeTextImage(
        [("打开 Skyflare 设置", "PingFangSC-Regular", 56, CGPoint(x: 30, y: 120))],
        size: CGSize(width: 900, height: 260))
    else {
      check(false, "test images should be generated")
      print("FAILED [ocr] test image generation failed")
      return 1
    }

    let locator = OCRLocator()
    do {
      let recognized = try await locator.recognize(saveImage, query: "save")
      check(recognized.imageSize == CGSize(width: saveImage.width, height: saveImage.height), "recognized image size matches CGImage")
      check(recognized.lines.count == 2, "Vision recognizes two English lines")
      check(
        recognized.lines.map { $0.text.lowercased() } == ["save", "save as"],
        "Vision English text is recognized top to bottom")
      let first = recognized.lines[0]
      check(first.text.lowercased() == "save" && first.confidence > 0, "top candidate is Save with confidence")
      check(
        first.boundingBox.minX >= 0 && first.boundingBox.maxX <= 1 && first.boundingBox.minY >= 0
          && first.boundingBox.maxY <= 1 && close(first.center.x, first.boundingBox.midX)
          && close(first.center.y, first.boundingBox.midY),
        "recognized box and center are normalized top-left")
      check(
        first.boundingBox.minY < recognized.lines[1].boundingBox.minY,
        "top-left normalized Y increases downward across lines")
      check(first.alternatives.first?.text == first.text, "alternatives start with the top candidate")
      check(
        first.alternatives.count >= 1 && first.alternatives.count <= 3,
        "default request returns up to three alternatives")
      check(recognized.matches.count == 2, "query save matches both lines")
      check(
        recognized.matches.map(\.kind) == [.exact, .prefix],
        "query save ranks exact Save before prefix Save As")
      check(
        recognized.bestMatch?.line.text.lowercased() == "save",
        "bestMatch points at the exact Save line")
      check(recognized.queryTerms == ["save"], "real recognition echoes query terms")

      var single = OCRRecognizeOptions.standard
      single.maxAlternativesPerLine = 1
      let singleResult = try await locator.recognize(saveImage, query: nil, options: single)
      check(
        !singleResult.lines.isEmpty && singleResult.lines.allSatisfy { $0.alternatives.count == 1 }
          && singleResult.matches.isEmpty,
        "maxAlternativesPerLine 1 limits alternatives and no query yields no matches")

      let fast = try await locator.recognize(saveImage, options: {
        var options = OCRRecognizeOptions.standard
        options.recognitionLevel = .fast
        return options
      }())
      check(
        fast.lines.contains(where: { $0.text.lowercased().contains("save") }),
        "fast recognition level still finds Save")
    } catch {
      check(false, "English Vision recognition should succeed: \(error)")
    }

    do {
      let chinese = try await locator.recognize(chineseImage, query: "保存")
      check(
        chinese.lines.contains(where: { $0.text.contains("系统") || $0.text.contains("设置") }),
        "Vision recognizes the first Chinese line")
      check(chinese.lines.count >= 2, "Vision recognizes both Chinese lines")
      check(
        chinese.matches.contains(where: { $0.line.text.contains("保存") }),
        "Chinese query 保存 matches the line containing it")
      check(
        chinese.matches.allSatisfy { $0.kind == .exact || $0.kind == .prefix },
        "保存 at the start of 保存更改 is an exact or prefix match")
      let system = try await locator.recognize(chineseImage, query: "系统")
      check(
        system.matches.contains(where: { $0.line.text.contains("系统") }),
        "Chinese query 系统 matches the first line")

      let mixed = try await locator.recognize(mixedImage, query: "skyflare")
      check(mixed.lines.count == 1, "mixed Chinese and English line recognized as one line")
      check(
        mixed.lines.first.map {
          $0.text.lowercased().contains("skyflare") && $0.text.contains("设置")
        } ?? false,
        "mixed line keeps both Chinese and English text")
      check(
        mixed.matches.count == 1 && mixed.matches[0].kind == .contains,
        "English keyword inside a mixed Chinese line matches")
    } catch {
      check(false, "Chinese Vision recognition should succeed: \(error)")
    }

    // --- Cancellation and injected performer behaviour ---

    let tinyImage = saveImage
    let preCancelled = Task { () -> Error? in
      withUnsafeCurrentTask { $0?.cancel() }
      do {
        _ = try await locator.recognize(tinyImage, query: "save")
        return nil
      } catch { return error }
    }
    let preCancelledResult = await preCancelled.value
    check(preCancelledResult is CancellationError, "pre-cancelled recognition throws CancellationError")

    let emptyOptions = OCRRecognizeOptions.standard
    var invalid = OCRRecognizeOptions.standard
    invalid.maxAlternativesPerLine = 0
    await {
      do {
        _ = try await OCRLocator(performer: { _, _ in }).recognize(tinyImage, options: invalid)
        check(false, "invalid options should throw before recognition")
      } catch {
        check(isInvalidOptions(error), "recognize rejects invalid options")
      }
    }()

    let emptyLocator = OCRLocator(performer: { _, _ in })
    do {
      let empty = try await emptyLocator.recognize(tinyImage, query: "save", options: emptyOptions)
      check(
        empty.lines.isEmpty && empty.matches.isEmpty && empty.imageSize == CGSize(width: tinyImage.width, height: tinyImage.height),
        "performer that finds nothing returns an empty response with image size")
    } catch {
      check(false, "empty performer should not throw: \(error)")
    }

    let failingLocator = OCRLocator(performer: { _, _ in throw SyntheticOCRError() })
    do {
      _ = try await failingLocator.recognize(tinyImage)
      check(false, "failing performer should throw")
    } catch let error as OCRLocatorError {
      if case .recognitionFailed = error {
        check(true, "performer errors are wrapped in OCRLocatorError.recognitionFailed")
      } else {
        check(false, "unexpected OCRLocatorError: \(error)")
      }
    } catch {
      check(false, "unexpected error type: \(error)")
    }

    let cancellingLocator = OCRLocator(performer: { _, _ in throw CancellationError() })
    do {
      _ = try await cancellingLocator.recognize(tinyImage)
      check(false, "cancelling performer should throw")
    } catch {
      check(error is CancellationError, "CancellationError from performer stays CancellationError")
    }

    // Cancellation while the performer is still blocked resumes the caller immediately
    // and discards the late worker result.
    let started = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    let blockingLocator = OCRLocator(performer: { _, _ in
      started.signal()
      release.wait()
      finished.signal()
    })
    let blockedTask = Task { () -> (Error?, TimeInterval) in
      let start = Date()
      do {
        _ = try await blockingLocator.recognize(tinyImage)
        return (nil, Date().timeIntervalSince(start))
      } catch {
        return (error, Date().timeIntervalSince(start))
      }
    }
    semaphoreWait(started)
    let cancelRequested = Date()
    blockedTask.cancel()
    let (blockedError, _) = await blockedTask.value
    let cancelLatency = Date().timeIntervalSince(cancelRequested)
    check(blockedError is CancellationError, "cancellation while Vision is running throws CancellationError")
    check(cancelLatency < 1.0, "cancellation resumes the caller promptly without waiting for the worker")
    release.signal()
    semaphoreWait(finished)

    if failures.isEmpty {
      print("PASS [ocr] \(count) checks")
      return 0
    }
    print("FAILED [ocr] \(failures.count)/\(count) checks")
    return 1
  }
}

extension OCRLocatorChecks {
  static var standardOptionsValid: Bool { OCRLocator.validationError(for: .standard) == nil }
}

#if OCR_CHECKS_MAIN
  @main struct OCRLocatorChecksMain {
    static func main() async {
      exit(await OCRLocatorChecks.run())
    }
  }
#endif
