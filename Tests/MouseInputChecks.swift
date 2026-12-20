// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

// D08 offline checks for Core/MouseInput.swift.
// Events are only inspected through a recording sink; nothing is posted to the system.
//
// Standalone run:
//   swiftc -DMOUSE_CHECKS_MAIN Core/InputArbiter.swift Core/MouseInput.swift Tests/MouseInputChecks.swift -o /tmp/sf-mouse-checks && /tmp/sf-mouse-checks

final class RecordingMouseSink: MouseEventSink, @unchecked Sendable {
  struct Log {
    var events: [CGEvent] = []
    var pids: [pid_t] = []
    var pairCount = 0
    var releaseAllCount = 0
  }
  private let lock = NSLock()
  private var state = Log()

  func post(_ event: CGEvent, to pid: pid_t) {
    lock.withLock {
      state.events.append(event)
      state.pids.append(pid)
    }
  }

  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    if Task.isCancelled { throw CancellationError() }
    lock.withLock {
      state.events.append(down)
      state.pids.append(pid)
      state.events.append(up)
      state.pids.append(pid)
      state.pairCount += 1
    }
  }

  func releaseAll() { lock.withLock { state.releaseAllCount += 1 } }
  var log: Log { lock.withLock { state } }
  func reset() { lock.withLock { state = Log() } }
}

enum MouseInputChecks {
  static let target: pid_t = 4242

  static func run() async -> Int32 {
    var count = 0
    var failures: [String] = []

    func check(_ condition: Bool, _ name: String) {
      count += 1
      if !condition {
        failures.append(name)
        print("  FAIL [mouse] \(name)")
      }
    }

    func expectThrow(
      _ name: String, _ body: () throws -> Void, _ matches: (Error) -> Bool
    ) {
      count += 1
      do {
        try body()
        failures.append(name)
        print("  FAIL [mouse] \(name) (expected an error, none thrown)")
      } catch {
        if !matches(error) {
          failures.append(name)
          print("  FAIL [mouse] \(name) (unexpected error: \(error))")
        }
      }
    }

    func expectThrowAsync(
      _ name: String, _ body: () async throws -> Void, _ matches: (Error) -> Bool
    ) async {
      count += 1
      do {
        try await body()
        failures.append(name)
        print("  FAIL [mouse] \(name) (expected an error, none thrown)")
      } catch {
        if !matches(error) {
          failures.append(name)
          print("  FAIL [mouse] \(name) (unexpected error: \(error))")
        }
      }
    }

    func value(_ event: CGEvent, _ field: CGEventField) -> Int64 {
      event.getIntegerValueField(field)
    }
    func clickState(_ event: CGEvent) -> Int64 { value(event, .mouseEventClickState) }
    func buttonNumber(_ event: CGEvent) -> Int64 { value(event, .mouseEventButtonNumber) }
    func tagged(_ event: CGEvent) -> Bool {
      value(event, .eventSourceUserData) == InputArbiter.eventTag
    }
    func allTagged(_ events: [CGEvent]) -> Bool { !events.isEmpty && events.allSatisfy(tagged) }
    func allTargeted(_ pids: [pid_t]) -> Bool { !pids.isEmpty && pids.allSatisfy { $0 == target } }

    let sink = RecordingMouseSink()
    let mouse = try! MouseInput(target: target, sink: sink, multiClickDelay: 0.05)

    // --- Construction / validation ---

    expectThrow("init rejects pid 0", { _ = try MouseInput(target: 0, sink: sink) }) {
      ($0 as? MouseInputError) == .invalidTarget(0)
    }
    expectThrow("init rejects negative pid", { _ = try MouseInput(target: -7, sink: sink) }) {
      ($0 as? MouseInputError) == .invalidTarget(-7)
    }
    expectThrow(
      "init rejects negative multi-click delay",
      { _ = try MouseInput(target: target, sink: sink, multiClickDelay: -0.1) }
    ) { ($0 as? MouseInputError) == .invalidMultiClickDelay(-0.1) }
    expectThrow(
      "init rejects too large multi-click delay",
      { _ = try MouseInput(target: target, sink: sink, multiClickDelay: 6) }
    ) { ($0 as? MouseInputError) == .invalidMultiClickDelay(6) }
    expectThrow(
      "init rejects non-finite multi-click delay",
      { _ = try MouseInput(target: target, sink: sink, multiClickDelay: Double.infinity) }
    ) {
      if let e = $0 as? MouseInputError, case .invalidMultiClickDelay = e { return true }
      return false
    }
    check(
      (try? MouseInput(target: target, sink: sink, multiClickDelay: 0)) != nil,
      "init accepts zero multi-click delay")

    // --- Left / right / middle click ---

    sink.reset()
    try? await mouse.click(at: CGPoint(x: 120, y: 240))
    var log = sink.log
    check(log.events.count == 2, "left click emits down and up")
    check(
      log.events.map(\.type) == [.leftMouseDown, .leftMouseUp],
      "left click event types")
    check(
      log.events.allSatisfy { $0.location == CGPoint(x: 120, y: 240) },
      "left click location")
    check(log.events.allSatisfy { buttonNumber($0) == 0 }, "left click button number 0")
    check(log.events.allSatisfy { clickState($0) == 1 }, "left click click state 1")
    check(allTagged(log.events), "left click carries InputArbiter event tag")
    check(allTargeted(log.pids), "left click delivered only to target pid")
    check(log.pairCount == 1, "left click uses one atomic pair")

    sink.reset()
    try? await mouse.click(at: CGPoint(x: -40, y: 15), button: .right)
    log = sink.log
    check(
      log.events.map(\.type) == [.rightMouseDown, .rightMouseUp],
      "right click event types")
    check(log.events.allSatisfy { buttonNumber($0) == 1 }, "right click button number 1")
    check(
      log.events.allSatisfy { $0.location == CGPoint(x: -40, y: 15) },
      "negative global coordinates accepted")
    check(allTagged(log.events), "right click carries event tag")

    sink.reset()
    try? await mouse.rightClick(at: CGPoint(x: 8, y: 9))
    check(
      sink.log.events.map(\.type) == [.rightMouseDown, .rightMouseUp],
      "rightClick convenience emits right click")

    sink.reset()
    try? await mouse.click(at: CGPoint(x: 30, y: 40), button: .middle)
    check(
      sink.log.events.map(\.type) == [.otherMouseDown, .otherMouseUp],
      "middle click event types")
    check(
      sink.log.events.allSatisfy { buttonNumber($0) == 2 },
      "middle click button number 2")

    // --- Click validation ---

    sink.reset()
    for bad in [0, -1, 4] {
      await expectThrowAsync("click rejects clickCount \(bad)", {
        try await mouse.click(at: CGPoint(x: 1, y: 2), clickCount: bad)
      }) { ($0 as? MouseInputError) == .invalidClickCount(bad) }
    }
    check(sink.log.events.isEmpty, "invalid click counts emit nothing")
    await expectThrowAsync("click rejects NaN x", {
      try await mouse.click(at: CGPoint(x: CGFloat.nan, y: 2))
    }) {
      if let e = $0 as? MouseInputError, case .invalidPoint = e { return true }
      return false
    }
    await expectThrowAsync("click rejects infinite y", {
      try await mouse.click(at: CGPoint(x: 2, y: CGFloat.infinity))
    }) {
      if let e = $0 as? MouseInputError, case .invalidPoint = e { return true }
      return false
    }
    check(sink.log.events.isEmpty, "invalid click points emit nothing")

    // --- Double / triple click ---

    sink.reset()
    let doubleStart = Date()
    try? await mouse.doubleClick(at: CGPoint(x: 55, y: 66))
    let doubleElapsed = Date().timeIntervalSince(doubleStart)
    log = sink.log
    check(log.events.count == 4, "double click emits two pairs")
    check(
      log.events.map(\.type) == [.leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp],
      "double click event order")
    check(log.events.map(clickState) == [1, 1, 2, 2], "double click states 1 then 2")
    check(log.pairCount == 2, "double click uses two pairs")
    check(doubleElapsed >= 0.04, "double click waits multi-click delay between clicks")
    check(doubleElapsed < 2.0, "double click completes promptly")
    check(
      log.events.allSatisfy { $0.location == CGPoint(x: 55, y: 66) },
      "double click keeps position")
    check(allTagged(log.events), "double click carries event tag")

    sink.reset()
    try? await mouse.click(at: CGPoint(x: 1, y: 1), clickCount: 3)
    log = sink.log
    check(log.events.count == 6, "triple click emits three pairs")
    check(log.events.map(clickState) == [1, 1, 2, 2, 3, 3], "triple click states 1, 2, 3")

    // --- Press / release ---

    sink.reset()
    let token: MousePressToken
    do { token = try mouse.press(.left, at: CGPoint(x: 70, y: 80)) } catch {
      token = MousePressToken(button: .left, point: .zero)
      check(false, "press left should succeed")
    }
    log = sink.log
    check(log.events.count == 1, "press emits exactly one event")
    check(log.events.first?.type == .leftMouseDown, "press emits mouse down")
    check(mouse.heldButtons == [.left], "heldButtons reports left")
    check(token.button == .left && token.point == CGPoint(x: 70, y: 80), "token records press")
    check(!log.events[0].flags.contains(.maskCommand), "press clears modifier flags")

    expectThrow("second press of same button rejected", {
      _ = try mouse.press(.left, at: CGPoint(x: 1, y: 1))
    }) { ($0 as? MouseInputError) == .buttonAlreadyPressed(.left) }
    check(sink.log.events.count == 1, "rejected second press emits nothing")

    await expectThrowAsync("click on held button rejected", {
      try await mouse.click(at: CGPoint(x: 1, y: 1), button: .left)
    }) { ($0 as? MouseInputError) == .buttonAlreadyPressed(.left) }

    try? mouse.release(token)
    log = sink.log
    check(log.events.count == 2, "release emits one event")
    check(log.events.last?.type == .leftMouseUp, "release emits mouse up")
    check(
      log.events.last?.location == CGPoint(x: 70, y: 80),
      "release uses press point")
    check(
      value(log.events.last!, .eventSourceUserData) == InputArbiter.eventTag,
      "release carries event tag")
    check(mouse.heldButtons.isEmpty, "heldButtons empty after release")
    expectThrow("release twice reports noActivePress", { try mouse.release(token) }) {
      ($0 as? MouseInputError) == .noActivePress(.left)
    }

    // Mismatched token while another press is active.
    let firstToken = try! mouse.press(.left, at: CGPoint(x: 5, y: 5))
    let otherToken = MousePressToken(button: .left, point: CGPoint(x: 5, y: 5))
    expectThrow("release with foreign token reports mismatch", {
      try mouse.release(otherToken)
    }) { ($0 as? MouseInputError) == .pressTokenMismatch(.left) }
    check(mouse.heldButtons == [.left], "mismatched release keeps press held")
    try? mouse.release(firstToken)
    check(mouse.heldButtons.isEmpty, "matching token releases press")

    // Press and release are independent per button.
    sink.reset()
    let leftToken = try! mouse.press(.left, at: CGPoint(x: 10, y: 10))
    let rightToken = try! mouse.press(.right, at: CGPoint(x: 20, y: 20))
    check(mouse.heldButtons == [.left, .right], "left and right can be held together")
    try? mouse.release(leftToken)
    check(mouse.heldButtons == [.right], "releasing left keeps right held")
    try? mouse.release(rightToken)
    check(mouse.heldButtons.isEmpty, "releasing right leaves none held")

    // Abnormal release of everything held.
    sink.reset()
    _ = try! mouse.press(.left, at: CGPoint(x: 11, y: 12))
    _ = try! mouse.press(.right, at: CGPoint(x: 13, y: 14))
    sink.reset()
    let released = mouse.releaseAll()
    log = sink.log
    check(released == 2, "releaseAll releases both held buttons")
    check(
      log.events.map(\.type) == [.leftMouseUp, .rightMouseUp],
      "releaseAll emits up events for held buttons")
    check(
      log.events.map(\.location) == [CGPoint(x: 11, y: 12), CGPoint(x: 13, y: 14)],
      "releaseAll releases at press points")
    check(mouse.heldButtons.isEmpty, "heldButtons empty after releaseAll")
    check(mouse.releaseAll() == 0, "releaseAll with nothing held returns 0")

    // Deallocation releases held buttons.
    sink.reset()
    var temporary: MouseInput? = try! MouseInput(target: target, sink: sink, multiClickDelay: 0)
    _ = try! temporary!.press(.left, at: CGPoint(x: 5, y: 6))
    check(sink.log.events.count == 1, "temporary instance pressed once")
    temporary = nil
    log = sink.log
    check(
      log.events.count == 2 && log.events.last?.type == .leftMouseUp
        && log.events.last?.location == CGPoint(x: 5, y: 6),
      "deinit releases a still held button")

    // --- Long press ---

    sink.reset()
    let longStart = Date()
    try? await mouse.longPress(at: CGPoint(x: 200, y: 210), button: .left, duration: 0.08)
    let longElapsed = Date().timeIntervalSince(longStart)
    log = sink.log
    check(
      log.events.map(\.type) == [.leftMouseDown, .leftMouseUp],
      "long press emits one down and one up")
    check(longElapsed >= 0.07, "long press holds for the requested duration")
    check(longElapsed < 2.0, "long press does not overrun")
    check(mouse.heldButtons.isEmpty, "long press leaves no button held")
    check(allTagged(log.events), "long press events are tagged")

    sink.reset()
    for bad in [0.0, -1.0, 61.0] {
      await expectThrowAsync("long press rejects duration \(bad)", {
        try await mouse.longPress(at: CGPoint(x: 1, y: 1), duration: bad)
      }) { ($0 as? MouseInputError) == .invalidDuration(bad) }
    }
    await expectThrowAsync("long press rejects NaN duration", {
      try await mouse.longPress(at: CGPoint(x: 1, y: 1), duration: .nan)
    }) {
      if let e = $0 as? MouseInputError, case .invalidDuration = e { return true }
      return false
    }
    check(sink.log.events.isEmpty, "invalid long press parameters emit nothing")

    sink.reset()
    let longCancel = Task { () -> Error? in
      do {
        try await mouse.longPress(at: CGPoint(x: 31, y: 32), duration: 5)
        return nil
      } catch { return error }
    }
    try? await Task.sleep(for: .milliseconds(80))
    longCancel.cancel()
    let longResult = await longCancel.value
    log = sink.log
    check(longResult is CancellationError, "cancelled long press throws CancellationError")
    check(log.events.count == 2, "cancelled long press still posted the release")
    check(log.events.last?.type == .leftMouseUp, "cancelled long press final event is up")
    check(
      log.events.last?.location == CGPoint(x: 31, y: 32),
      "cancelled long press releases at press point")
    check(mouse.heldButtons.isEmpty, "cancelled long press leaves no held button")

    // releaseAll from another task interrupts an in-flight long press promptly.
    sink.reset()
    let longInterrupted = Task { () -> Error? in
      do {
        try await mouse.longPress(at: CGPoint(x: 41, y: 42), duration: 5)
        return nil
      } catch { return error }
    }
    var spin = 0
    while mouse.heldButtons.isEmpty && spin < 200 {
      try? await Task.sleep(for: .milliseconds(5))
      spin += 1
    }
    let interruptStart = Date()
    _ = mouse.releaseAll()
    let interruptedResult = await longInterrupted.value
    let interruptElapsed = Date().timeIntervalSince(interruptStart)
    log = sink.log
    check(
      interruptedResult is CancellationError,
      "releaseAll interrupts long press with CancellationError")
    check(interruptElapsed < 1.0, "releaseAll interrupts long press promptly")
    check(log.events.count == 2, "releaseAll interruption posts exactly one release")
    check(
      log.events.map(\.type) == [.leftMouseDown, .leftMouseUp],
      "releaseAll interruption event types")
    check(mouse.heldButtons.isEmpty, "interrupted long press leaves no held button")

    // --- Drag ---

    sink.reset()
    try? await mouse.drag(
      from: CGPoint(x: 10, y: 20), to: CGPoint(x: 50, y: 60), button: .left, duration: 0.04,
      steps: 4)
    log = sink.log
    check(log.events.count == 6, "drag with 4 steps emits down + 4 drags + up")
    check(
      log.events.map(\.type) == [
        .leftMouseDown, .leftMouseDragged, .leftMouseDragged, .leftMouseDragged,
        .leftMouseDragged, .leftMouseUp,
      ], "drag event types in order")
    check(
      log.events.map(\.location) == [
        CGPoint(x: 10, y: 20), CGPoint(x: 20, y: 30), CGPoint(x: 30, y: 40),
        CGPoint(x: 40, y: 50), CGPoint(x: 50, y: 60), CGPoint(x: 50, y: 60),
      ], "drag positions are linearly interpolated")
    check(log.events.allSatisfy { buttonNumber($0) == 0 }, "left drag button number 0")
    check(allTagged(log.events), "drag events carry event tag")
    check(allTargeted(log.pids), "drag events target the requested pid")
    check(mouse.heldButtons.isEmpty, "drag completes without leaving a button held")

    sink.reset()
    try? await mouse.drag(
      from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), button: .right, duration: 0, steps: 1)
    log = sink.log
    check(
      log.events.map(\.type) == [.rightMouseDown, .rightMouseDragged, .rightMouseUp],
      "right drag event types")
    check(log.events.allSatisfy { buttonNumber($0) == 1 }, "right drag button number 1")
    check(
      log.events.last?.location == CGPoint(x: 100, y: 0),
      "right drag releases at end point")

    sink.reset()
    try? await mouse.drag(
      from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 0), button: .middle, duration: 0, steps: 2)
    check(
      sink.log.events.map(\.type) == [
        .otherMouseDown, .otherMouseDragged, .otherMouseDragged, .otherMouseUp,
      ], "middle drag event types")

    sink.reset()
    await expectThrowAsync("drag rejects zero steps", {
      try await mouse.drag(from: .zero, to: CGPoint(x: 1, y: 1), duration: 0, steps: 0)
    }) { ($0 as? MouseInputError) == .invalidStepCount(0) }
    await expectThrowAsync("drag rejects too many steps", {
      try await mouse.drag(from: .zero, to: CGPoint(x: 1, y: 1), duration: 0, steps: 1001)
    }) { ($0 as? MouseInputError) == .invalidStepCount(1001) }
    await expectThrowAsync("drag rejects negative duration", {
      try await mouse.drag(from: .zero, to: CGPoint(x: 1, y: 1), duration: -0.2, steps: 1)
    }) { ($0 as? MouseInputError) == .invalidDuration(-0.2) }
    await expectThrowAsync("drag rejects NaN duration", {
      try await mouse.drag(from: .zero, to: CGPoint(x: 1, y: 1), duration: .nan, steps: 1)
    }) {
      if let e = $0 as? MouseInputError, case .invalidDuration = e { return true }
      return false
    }
    await expectThrowAsync("drag rejects an infinite end point", {
      try await mouse.drag(from: .zero, to: CGPoint(x: CGFloat.infinity, y: 0), duration: 0, steps: 1)
    }) {
      if let e = $0 as? MouseInputError, case .invalidPoint = e { return true }
      return false
    }
    check(sink.log.events.isEmpty, "invalid drag parameters emit nothing")

    // Drag while the same button is already held is rejected.
    sink.reset()
    let heldToken = try! mouse.press(.left, at: CGPoint(x: 1, y: 1))
    await expectThrowAsync("drag on held button rejected", {
      try await mouse.drag(from: .zero, to: CGPoint(x: 5, y: 5), duration: 0, steps: 1)
    }) { ($0 as? MouseInputError) == .buttonAlreadyPressed(.left) }
    check(sink.log.events.count == 1, "rejected drag emits no drag events")
    try? mouse.release(heldToken)

    // Cancelled drag releases at the last dragged point.
    sink.reset()
    let dragTask = Task { () -> Error? in
      do {
        try await mouse.drag(
          from: CGPoint(x: 0, y: 0), to: CGPoint(x: 1000, y: 0), duration: 4, steps: 20)
        return nil
      } catch { return error }
    }
    var dragSpin = 0
    while !sink.log.events.contains(where: { $0.type == .leftMouseDragged }) && dragSpin < 400 {
      try? await Task.sleep(for: .milliseconds(5))
      dragSpin += 1
    }
    dragTask.cancel()
    let dragResult = await dragTask.value
    log = sink.log
    let dragEvents = log.events.filter { $0.type == .leftMouseDragged }
    check(dragResult is CancellationError, "cancelled drag throws CancellationError")
    check(!dragEvents.isEmpty, "cancelled drag emitted at least one drag event")
    check(log.events.first?.type == .leftMouseDown, "cancelled drag started with mouse down")
    check(log.events.last?.type == .leftMouseUp, "cancelled drag ends with mouse up")
    check(
      log.events.last?.location == dragEvents.last?.location,
      "cancelled drag releases at the last dragged point")
    check(dragEvents.count < 20, "cancelled drag stopped before all steps")
    check(mouse.heldButtons.isEmpty, "cancelled drag leaves no button held")

    // --- Scroll ---

    sink.reset()
    try? mouse.scroll(vertical: -5, horizontal: 0, at: CGPoint(x: 300, y: 400))
    log = sink.log
    check(log.events.count == 1, "vertical scroll emits one event")
    check(log.events.first?.type == .scrollWheel, "scroll event type")
    check(
      value(log.events[0], .scrollWheelEventDeltaAxis1) == -5,
      "vertical scroll carries line delta -5")
    check(
      value(log.events[0], .scrollWheelEventDeltaAxis2) == 0,
      "vertical scroll has zero horizontal delta")
    check(
      value(log.events[0], .scrollWheelEventIsContinuous) == 0,
      "line scroll is not continuous")
    check(log.events[0].location == CGPoint(x: 300, y: 400), "scroll location override")
    check(tagged(log.events[0]), "scroll event carries event tag")
    check(allTargeted(log.pids), "scroll event targets requested pid")

    sink.reset()
    try? mouse.scroll(vertical: 0, horizontal: 3)
    log = sink.log
    check(
      value(log.events[0], .scrollWheelEventDeltaAxis1) == 0
        && value(log.events[0], .scrollWheelEventDeltaAxis2) == 3,
      "horizontal scroll carries axis 2 delta 3")

    sink.reset()
    try? mouse.scroll(
      vertical: -40, horizontal: 15, at: CGPoint(x: 7, y: 8), unit: .pixel)
    log = sink.log
    check(
      value(log.events[0], .scrollWheelEventPointDeltaAxis1) == -40,
      "pixel scroll carries point delta axis 1")
    check(
      value(log.events[0], .scrollWheelEventPointDeltaAxis2) == 15,
      "pixel scroll carries point delta axis 2")
    check(
      value(log.events[0], .scrollWheelEventIsContinuous) == 1,
      "pixel scroll is continuous")
    check(log.events[0].location == CGPoint(x: 7, y: 8), "pixel scroll location")
    check(tagged(log.events[0]), "pixel scroll carries event tag")

    sink.reset()
    expectThrow("scroll rejects zero deltas", { try mouse.scroll(vertical: 0, horizontal: 0) }) {
      ($0 as? MouseInputError) == .invalidScroll(vertical: 0, horizontal: 0)
    }
    expectThrow("scroll rejects too large vertical delta", {
      try mouse.scroll(vertical: 10001)
    }) { ($0 as? MouseInputError) == .invalidScroll(vertical: 10001, horizontal: 0) }
    expectThrow("scroll rejects Int32.min delta", {
      try mouse.scroll(vertical: Int32.min)
    }) {
      if case .invalidScroll? = $0 as? MouseInputError { return true }
      return false
    }
    expectThrow("scroll rejects NaN location", {
      try mouse.scroll(vertical: 2, at: CGPoint(x: CGFloat.nan, y: 0))
    }) {
      if let e = $0 as? MouseInputError, case .invalidPoint = e { return true }
      return false
    }
    check(sink.log.events.isEmpty, "invalid scroll parameters emit nothing")

    // Factory direct checks.
    check(
      MouseEventFactory.buttonEvent(.left, down: true, at: .zero, clickState: 0) == nil,
      "factory rejects click state below 1")
    check(
      MouseEventFactory.scrollEvent(vertical: 0, horizontal: 0, unit: .line) == nil,
      "factory rejects zero scroll")
    check(
      MouseEventFactory.scrollEvent(vertical: 1, horizontal: 0, unit: .line)?.type
        == .scrollWheel,
      "factory builds scroll event")

    if failures.isEmpty {
      print("PASS [mouse] \(count) checks")
      return 0
    }
    print("FAILED [mouse] \(failures.count)/\(count) checks")
    return 1
  }
}

#if MOUSE_CHECKS_MAIN
  @main struct MouseInputChecksMain {
    static func main() async {
      exit(await MouseInputChecks.run())
    }
  }
#endif
