// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa
import Vision

// Offline OCR localization using Apple Vision (D03).
//
// Coordinate systems:
// - Input: CGImage pixels, upright (orientation .up).
// - Internal: Vision's VNRecognizedTextObservation.boundingBox is normalized to the
//   image with origin at the LOWER-LEFT and +Y up.
// - Output (unified): every OCRLine.boundingBox / center, and every OCRMatch, uses
//   TOP-LEFT normalized coordinates in the unit square [0, 1] x [0, 1], +X right, +Y down.
//   Conversion: topLeft = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height).
//   Use CoordinateMapper to turn normalized boxes into image pixels or global points.
//
// Privacy and safety:
// - Recognition runs on-device with Vision. Nothing is uploaded or written to disk.
// - This module never creates input events and never clicks. It only locates text.
// - Recognition runs on a serial queue; cancelling the calling task resumes the caller
//   immediately with CancellationError and asks Vision to cancel the request.

enum OCRRecognitionLevel: String, CaseIterable, Sendable {
  case accurate, fast
}

/// Options for one recognition request.
struct OCRRecognizeOptions: Equatable, Sendable {
  /// Vision recognition languages, default Simplified Chinese + English.
  var recognitionLanguages: [String] = ["zh-Hans", "en-US"]
  var recognitionLevel: OCRRecognitionLevel = .accurate
  var usesLanguageCorrection: Bool = true
  /// Lines with a top-candidate confidence below this value are dropped (0...1).
  var minimumConfidence: Float = 0
  /// Number of Vision candidates requested per line (1...10).
  var maxAlternativesPerLine: Int = 3

  static let standard = OCRRecognizeOptions()
}

enum OCRLocatorError: Error, LocalizedError, Equatable {
  case invalidImageSize(CGSize)
  case invalidOptions(String)
  case recognitionFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidImageSize: return "图像尺寸无效"
    case .invalidOptions(let reason): return "OCR 参数无效：\(reason)"
    case .recognitionFailed(let reason): return "OCR 识别失败：\(reason)"
    }
  }
}

/// One candidate string for a recognized line (Vision topCandidates).
struct OCRAlternative: Equatable, Sendable {
  let text: String
  let confidence: Float
}

/// A recognized line in TOP-LEFT normalized coordinates (+Y down).
struct OCRLine: Equatable, Sendable {
  let text: String
  /// Normalized bounding box, origin top-left, +Y down.
  let boundingBox: CGRect
  /// Normalized center of boundingBox, origin top-left, +Y down.
  let center: CGPoint
  /// Confidence of the top candidate (0...1).
  let confidence: Float
  /// Vision candidates for this line, best first (up to maxAlternativesPerLine).
  let alternatives: [OCRAlternative]
}

enum OCRMatchKind: String, Equatable, Sendable {
  case exact, prefix, contains
}

/// A query match. Matches are ranked by score (match kind dominates confidence),
/// then confidence, then reading order.
struct OCRMatch: Equatable, Sendable {
  let line: OCRLine
  let term: String
  let kind: OCRMatchKind
  let score: Double
}

struct OCRResponse: Equatable, Sendable {
  /// All recognized lines in reading order (top-to-bottom, then left-to-right).
  let lines: [OCRLine]
  /// Query matches ranked best first. Empty when no search terms were supplied.
  let matches: [OCRMatch]
  /// Trimmed search terms parsed from the query (whitespace separated).
  let queryTerms: [String]
  /// Image pixel dimensions.
  let imageSize: CGSize

  var bestMatch: OCRMatch? { matches.first }
}

/// Raw line before coordinate conversion, as produced from Vision observations.
struct OCRRawLine: Equatable, Sendable {
  let text: String
  let confidence: Float
  /// Vision normalized bounding box (origin bottom-left, +Y up).
  let visionBoundingBox: CGRect
  let alternatives: [OCRAlternative]

  init(
    text: String, confidence: Float, visionBoundingBox: CGRect,
    alternatives: [OCRAlternative] = []
  ) {
    self.text = text
    self.confidence = confidence
    self.visionBoundingBox = visionBoundingBox
    self.alternatives = alternatives.isEmpty
      ? [OCRAlternative(text: text, confidence: confidence)] : alternatives
  }
}

/// Offline OCR locator. Holds only pure functions plus a replaceable Vision performer
/// (tests inject a fake performer; production uses VNImageRequestHandler).
struct OCRLocator: Sendable {
  typealias Performer = @Sendable (VNRecognizeTextRequest, CGImage) throws -> Void

  let performer: Performer

  init(performer: @escaping Performer = { request, image in
    try OCRLocator.performVision(request, image)
  }) {
    self.performer = performer
  }

  /// Default performer: synchronous Vision text recognition on-device.
  static func performVision(_ request: VNRecognizeTextRequest, _ image: CGImage) throws {
    let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
    try handler.perform([request])
  }

  // MARK: - Recognition

  /// Recognizes text in the image, optionally locating search keywords.
  /// Cancellation throws CancellationError promptly, even while Vision is still running.
  func recognize(_ image: CGImage, query: String? = nil, options: OCRRecognizeOptions = .standard)
    async throws -> OCRResponse
  {
    if let error = Self.validationError(for: options) { throw error }
    let width = image.width
    let height = image.height
    guard width > 0, height > 0 else {
      throw OCRLocatorError.invalidImageSize(CGSize(width: width, height: height))
    }
    let request = Self.makeRequest(options)
    try Task.checkCancellation()
    let job = OCRJob(
      request: request, performer: performer, image: image,
      maxCandidates: options.maxAlternativesPerLine)
    let rawLines: [OCRRawLine] = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[OCRRawLine], Error>) in
        job.attach(continuation)
        Self.queue.async { job.run() }
      }
    } onCancel: {
      job.cancel()
    }
    return Self.makeResponse(
      rawLines: rawLines, query: query, options: options,
      imageSize: CGSize(width: width, height: height))
  }

  // MARK: - Pure pipeline

  /// Validates options; returns nil when valid.
  static func validationError(for options: OCRRecognizeOptions) -> OCRLocatorError? {
    let trimmed = options.recognitionLanguages.map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !trimmed.isEmpty, trimmed.allSatisfy({ !$0.isEmpty }) else {
      return .invalidOptions("识别语言不能为空")
    }
    guard options.minimumConfidence.isFinite, options.minimumConfidence >= 0,
      options.minimumConfidence <= 1
    else { return .invalidOptions("最低置信度必须在 0...1 之间") }
    guard (1...10).contains(options.maxAlternativesPerLine) else {
      return .invalidOptions("每行候选数必须在 1...10 之间")
    }
    return nil
  }

  /// Builds the Vision request from validated options.
  static func makeRequest(_ options: OCRRecognizeOptions) -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = options.recognitionLevel == .accurate ? .accurate : .fast
    request.recognitionLanguages = options.recognitionLanguages
    request.usesLanguageCorrection = options.usesLanguageCorrection
    return request
  }

  /// Vision normalized box (bottom-left origin, +Y up) -> top-left normalized box.
  static func visionToTopLeft(_ box: CGRect) -> CGRect {
    CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
  }

  /// Top-left normalized box -> Vision normalized box (bottom-left origin, +Y up).
  static func topLeftToVision(_ box: CGRect) -> CGRect {
    CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
  }

  /// Splits a query into trimmed whitespace-separated terms.
  static func searchTerms(_ query: String?) -> [String] {
    guard let query else { return [] }
    return query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
  }

  /// Case-, width-, diacritic- and whitespace-insensitive text used for matching.
  static func normalize(_ text: String) -> String {
    let folded = text.folding(
      options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
      locale: Locale(identifier: "en_US_POSIX")
    ).lowercased()
    return folded.components(separatedBy: .whitespacesAndNewlines).joined()
  }

  /// Match kind of a normalized term against a recognized line; nil when not contained.
  static func matchKind(line: String, term: String) -> OCRMatchKind? {
    let normalizedLine = normalize(line)
    let normalizedTerm = normalize(term)
    guard !normalizedLine.isEmpty, !normalizedTerm.isEmpty else { return nil }
    if normalizedLine == normalizedTerm { return .exact }
    if normalizedLine.hasPrefix(normalizedTerm) { return .prefix }
    if normalizedLine.contains(normalizedTerm) { return .contains }
    return nil
  }

  /// Match score. Kind always dominates: exact in [1.0, 1.1], prefix in [0.8, 0.9],
  /// contains in [0.6, 0.7] (base + 0.1 * clamped confidence).
  static func score(kind: OCRMatchKind, confidence: Float) -> Double {
    let base: Double
    switch kind {
    case .exact: base = 1.0
    case .prefix: base = 0.8
    case .contains: base = 0.6
    }
    let clamped = Double(min(max(confidence, 0), 1))
    return base + clamped * 0.1
  }

  /// Converts raw Vision lines into the unified response: flips boxes to top-left
  /// normalized, filters empty/low-confidence lines, sorts in reading order, and ranks
  /// query matches. Options are assumed validated by the caller.
  static func makeResponse(
    rawLines: [OCRRawLine], query: String?, options: OCRRecognizeOptions, imageSize: CGSize
  ) -> OCRResponse {
    struct Indexed {
      let line: OCRLine
      let order: Int
    }
    struct Scored {
      let match: OCRMatch
      let order: Int
    }
    let limit = max(1, options.maxAlternativesPerLine)
    var indexed: [Indexed] = []
    for raw in rawLines {
      let box = raw.visionBoundingBox
      guard !raw.text.isEmpty, raw.confidence >= options.minimumConfidence,
        box.origin.x.isFinite, box.origin.y.isFinite, box.width.isFinite, box.height.isFinite
      else { continue }
      let topLeft = visionToTopLeft(clampedUnitRect(box))
      let center = CGPoint(x: topLeft.midX, y: topLeft.midY)
      let alternatives = Array(raw.alternatives.prefix(limit))
      let line = OCRLine(
        text: raw.text, boundingBox: topLeft, center: center, confidence: raw.confidence,
        alternatives: alternatives)
      indexed.append(Indexed(line: line, order: indexed.count))
    }
    indexed.sort { a, b in
      let ay = a.line.boundingBox.minY
      let by = b.line.boundingBox.minY
      if ay != by { return ay < by }
      let ax = a.line.boundingBox.minX
      let bx = b.line.boundingBox.minX
      if ax != bx { return ax < bx }
      return a.order < b.order
    }
    let lines = indexed.map(\.line)
    let terms = searchTerms(query)
    guard !terms.isEmpty else {
      return OCRResponse(lines: lines, matches: [], queryTerms: [], imageSize: imageSize)
    }
    var scored: [Scored] = []
    for (order, line) in lines.enumerated() {
      var bestKind: OCRMatchKind?
      var bestTerm = ""
      var bestScore = 0.0
      var bestTermLength = 0
      for term in terms {
        guard let kind = matchKind(line: line.text, term: term) else { continue }
        let candidateScore = score(kind: kind, confidence: line.confidence)
        let termLength = normalize(term).count
        let better: Bool
        if let current = bestKind {
          let kindRank = rank(kind)
          let currentRank = rank(current)
          if kindRank != currentRank {
            better = kindRank > currentRank
          } else {
            better = termLength > bestTermLength
          }
        } else {
          better = true
        }
        if better {
          bestKind = kind
          bestTerm = term
          bestScore = candidateScore
          bestTermLength = termLength
        }
      }
      if let kind = bestKind {
        scored.append(
          Scored(
            match: OCRMatch(line: line, term: bestTerm, kind: kind, score: bestScore),
            order: order))
      }
    }
    scored.sort { a, b in
      if a.match.score != b.match.score { return a.match.score > b.match.score }
      if a.match.line.confidence != b.match.line.confidence {
        return a.match.line.confidence > b.match.line.confidence
      }
      return a.order < b.order
    }
    return OCRResponse(
      lines: lines, matches: scored.map(\.match), queryTerms: terms, imageSize: imageSize)
  }

  // MARK: - Private helpers

  private static let queue = DispatchQueue(
    label: "com.onwardsight.skyflare.ocr.locator", qos: .userInitiated)

  private static func rank(_ kind: OCRMatchKind) -> Int {
    switch kind {
    case .exact: return 3
    case .prefix: return 2
    case .contains: return 1
    }
  }

  /// Clamps a rect to the unit square (used only for Vision output rounding).
  private static func clampedUnitRect(_ rect: CGRect) -> CGRect {
    let minX = min(max(rect.minX, 0), 1)
    let minY = min(max(rect.minY, 0), 1)
    let maxX = min(max(rect.maxX, 0), 1)
    let maxY = min(max(rect.maxY, 0), 1)
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }
}

/// One in-flight recognition. Bridges the Vision worker queue and task cancellation.
private final class OCRJob: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<[OCRRawLine], Error>?
  private var cancelled = false
  private var finished = false
  private let request: VNRecognizeTextRequest
  private let performer: OCRLocator.Performer
  private let image: CGImage
  private let maxCandidates: Int

  init(
    request: VNRecognizeTextRequest, performer: @escaping OCRLocator.Performer, image: CGImage,
    maxCandidates: Int
  ) {
    self.request = request
    self.performer = performer
    self.image = image
    self.maxCandidates = maxCandidates
  }

  func attach(_ continuation: CheckedContinuation<[OCRRawLine], Error>) {
    lock.lock()
    if cancelled || finished {
      lock.unlock()
      continuation.resume(throwing: CancellationError())
      return
    }
    self.continuation = continuation
    lock.unlock()
  }

  /// Resumes the waiter immediately and asks Vision to stop the request. A late worker
  /// result is discarded because the continuation has already been consumed.
  func cancel() {
    lock.lock()
    guard !cancelled, !finished else {
      lock.unlock()
      return
    }
    cancelled = true
    let pending = continuation
    continuation = nil
    lock.unlock()
    request.cancel()
    pending?.resume(throwing: CancellationError())
  }

  private var isCancelled: Bool { lock.withLock { cancelled } }

  private func finish(_ result: Result<[OCRRawLine], Error>) {
    lock.lock()
    guard !finished, !cancelled, let pending = continuation else {
      finished = true
      lock.unlock()
      return
    }
    finished = true
    continuation = nil
    lock.unlock()
    pending.resume(with: result)
  }

  /// Runs on the serial OCR queue.
  func run() {
    let shouldRun = lock.withLock { !cancelled && !finished }
    guard shouldRun else { return }
    do {
      try performer(request, image)
      if isCancelled {
        finish(.failure(CancellationError()))
        return
      }
      let observations = request.results ?? []
      var rawLines: [OCRRawLine] = []
      rawLines.reserveCapacity(observations.count)
      for observation in observations {
        let candidates = observation.topCandidates(maxCandidates)
        guard let top = candidates.first, !top.string.isEmpty else { continue }
        let alternatives = candidates.map {
          OCRAlternative(text: $0.string, confidence: $0.confidence)
        }
        rawLines.append(
          OCRRawLine(
            text: top.string, confidence: top.confidence,
            visionBoundingBox: observation.boundingBox, alternatives: alternatives))
      }
      finish(.success(rawLines))
    } catch is CancellationError {
      finish(.failure(CancellationError()))
    } catch {
      finish(.failure(OCRLocatorError.recognitionFailed(error.localizedDescription)))
    }
  }
}
