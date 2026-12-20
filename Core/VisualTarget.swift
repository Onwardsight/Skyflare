// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

/// Tool coordinates from the dedicated locator are thousandths of the captured window.
struct VisualTarget {
  let point: CGPoint
  let frame: WindowFrame
  let source: String

  static func resolve(_ call: Call, in bounds: CGRect) throws -> CGPoint {
    guard call.tool == .click_coordinate, let x = Int(call["x"]), let y = Int(call["y"]),
      (0..<1000).contains(x), (0..<1000).contains(y), !bounds.isEmpty else {
      throw Failure("视觉模型没有返回有效的窗口位置")
    }
    return try global(CGPoint(x: CGFloat(x) / 1000, y: CGFloat(y) / 1000), in: bounds)
  }

  static func global(_ unit: CGPoint, in bounds: CGRect) throws -> CGPoint {
    // This conversion uses the captured region; display membership is checked at dispatch.
    let mapper = try CoordinateMapper(singleWidth: bounds.width, singleHeight: bounds.height, scale: 1)
    let raw = try mapper.normalizedToGlobal(unit, in: bounds)
    let point = CGPoint(x: raw.x.rounded(), y: raw.y.rounded())
    guard bounds.contains(point) else { throw Failure("目标在窗口外") }
    return point
  }

  var click: Call {
    Call(.click_coordinate, ["x": String(Int(point.x)), "y": String(Int(point.y))])
  }
}

extension LocalOCR {
  static func textMatch(_ target: String, in frame: WindowFrame) async throws -> CGPoint? {
    var options = OCRRecognizeOptions.standard
    if target.unicodeScalars.allSatisfy({ $0.isASCII }) {
      options.recognitionLanguages = ["en-US", "zh-Hans"]
    }
    let locator = OCRLocator()
    let results = try await locator.recognize(frame.image, options: options)
    let matches = results.lines.filter { $0.text.caseInsensitiveCompare(target) == .orderedSame }
    guard matches.count <= 1 else { throw LocatorError.ambiguous }
    guard let match = matches.first, !match.boundingBox.isEmpty else { return nil }
    if match.confidence < 0.8 {
      // Vision often assigns 0.5 to valid Chinese labels. Require independent agreement
      // on a cropped region before previewing the candidate for manual approval.
      guard match.confidence >= 0.5 else { return nil }
      let box = match.boundingBox
      let width = CGFloat(frame.image.width), height = CGFloat(frame.image.height)
      let pixels = CGRect(x: box.minX * width, y: box.minY * height,
                          width: box.width * width, height: box.height * height)
      guard let crop = frame.image.cropping(to: pixels.insetBy(dx: -12, dy: -12).integral) else { return nil }
      options.usesLanguageCorrection = false
      let second = try await locator.recognize(crop, options: options)
      guard second.lines.count == 1, let line = second.lines.first, line.confidence >= 0.5,
        line.text.caseInsensitiveCompare(target) == .orderedSame else { return nil }
    }
    return try VisualTarget.global(match.center, in: frame.bounds)
  }
}

extension SceneState {
  func validateTarget(_ current: SceneState) throws {
    guard current.pid == pid, current.window == window, current.page == page,
      !sensitive, !current.sensitive else { throw Failure("目标窗口、网页或安全状态已改变，请重新定位") }
  }
}

extension AgentCore {
  func refresh(_ state: SceneState) throws -> SceneState {
    try Task.checkCancellation()
    let current = perception.snapshot()
    try state.validateTarget(current)
    return current
  }

  /// Only a pre-dispatch lookup miss is eligible. Never retry uncertain writes.
  func prepare(_ call: Call, state: SceneState, metrics: inout Metrics) async throws -> VisualTarget? {
    guard [.click_element, .type_text, .find_element].contains(call.tool) else { return nil }
    let target = call["target"]
    func lookup(_ scene: SceneState) throws -> Bool {
      do {
        _ = try scene.locate(target, field: call.tool == .type_text, button: call.tool == .click_element)
        return true
      } catch LocatorError.missing { return false }
    }
    if try lookup(state) { return nil }
    try await visual(.status("正在重新查找「\(target)」", state.name))
    try await pause(Int(180 * pace))
    let current = try refresh(state)
    if try lookup(current) { return nil }
    guard call.tool == .click_element, !target.hasPrefix("AX"),
      !SafetyEngine.credentialField(target), !SafetyEngine.privateText(target),
      !SafetyEngine.risky(target) else { throw LocatorError.missing }
    guard await PermissionCenter.screenCaptureAvailable() else {
      log("未获屏幕录制权限或能力尚未生效，无法用画面定位，尝试其他控件")
      throw LocatorError.noCapture
    }
    try await visual(.status("正在本机识别「\(target)」", current.name))
    let frame = try await LocalOCR.frame(current)
    let pointFromText: CGPoint?
    do {
      pointFromText = try await LocalOCR.textMatch(target, in: frame)
    } catch let error as LocatorError {
      throw error
    } catch {
      try Task.checkCancellation()
      log("本机文字识别暂不可用")
      pointFromText = nil
    }
    try Task.checkCancellation()
    if let point = pointFromText {
      return VisualTarget(point: point, frame: frame, source: "本机文字识别")
    }
    try Task.checkCancellation()
    guard planner.canLocateVisually else { throw LocatorError.visionOff }
    _ = try refresh(current)
    try await visual(.status("正在用视觉模型查找「\(target)」", current.name))
    let point = try await planner.locateVisually(target, frame: frame, metrics: &metrics)
    return VisualTarget(point: point, frame: frame, source: "视觉模型")
  }
}
