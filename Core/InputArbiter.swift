// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

/// Observes activity, never swallows input or records typed text.
/// Install on the main actor. Keep the tap alive after an interrupt for double Esc.
@MainActor final class InputArbiter {
  nonisolated static let eventTag: Int64 = 0x534B_594C_4954_4503
  nonisolated var eventTag: Int64 { Self.eventTag }
  var movementTolerance: CGFloat = 6
  /// When false (default), physical mouse/keyboard activity does not interrupt the agent;
  /// only Esc×2 triggers emergency kill.
  var interruptOnUserInput = false
  private var tap: CFMachPort?
  private var source: CFRunLoopSource?
  private var interrupt: () -> Void = {}
  private var kill: () -> Void = {}
  private var anchor: CGPoint?
  private var lastEscape: TimeInterval?
  private var lastFlags: CGEventFlags = []
  private static let modifiers: CGEventFlags = [
    .maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn, .maskAlphaShift,
  ]
  var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

  @discardableResult
  func start(onInterrupt: @escaping () -> Void, onKillAll: @escaping () -> Void) -> Bool {
    stop()
    let types: [CGEventType] = [
      .keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown,
      .scrollWheel, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
    ]
    let mask = types.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
    guard
      let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: mask,
        callback: { _, type, event, context in
          if let context {
            MainActor.assumeIsolated {
              Unmanaged<InputArbiter>.fromOpaque(context).takeUnretainedValue().receive(type, event)
            }
          }
          return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
    else { return false }
    guard let loop = CFMachPortCreateRunLoopSource(nil, port, 0) else {
      CFMachPortInvalidate(port)
      return false
    }
    tap = port
    source = loop
    interrupt = onInterrupt
    kill = onKillAll
    anchor = CGEvent(source: nil)?.location
    lastFlags = CGEventSource.flagsState(.combinedSessionState).intersection(Self.modifiers)
    CFRunLoopAddSource(CFRunLoopGetMain(), loop, .commonModes)
    CGEvent.tapEnable(tap: port, enable: true)
    return isRunning
  }
  func stop() {
    if let tap { CFMachPortInvalidate(tap) }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
    tap = nil
    source = nil
    anchor = nil
    lastEscape = nil
    interrupt = {}
    kill = {}
    releaseAll()
  }
  deinit {
    if let tap { CFMachPortInvalidate(tap) }
    if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
  }
  private func receive(_ type: CGEventType, _ event: CGEvent) {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
      if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
      if interruptOnUserInput {
        releaseAll()
        interrupt()
      }
      return
    }
    if event.getIntegerValueField(.eventSourceUserData) == Self.eventTag {
      if type == .mouseMoved { anchor = event.location }
      return
    }
    switch type {
    case .flagsChanged:
      let flags = event.flags.intersection(Self.modifiers)
      guard flags != lastFlags else { return }
      lastFlags = flags
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      let point = event.location
      if let anchor, hypot(point.x - anchor.x, point.y - anchor.y) <= movementTolerance { return }
      anchor = point
    case .keyDown:
      guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
      if event.getIntegerValueField(.keyboardEventKeycode) == 53 {
        let now = ProcessInfo.processInfo.systemUptime
        if let lastEscape, now - lastEscape <= 1 {
          self.lastEscape = nil
          releaseAll()
          kill()
          return
        }
        lastEscape = now
      } else {
        lastEscape = nil
      }
    case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
      anchor = event.location
    default: return
    }
    guard interruptOnUserInput else { return }
    releaseAll()
    interrupt()
  }

  // Track only synthetic events sent through this engine. Never release a modifier the user is holding.
  private final class Ledger: @unchecked Sendable {
    let lock = NSLock()
    var pending = [UUID: (CGEvent, pid_t)]()
    struct Held: Hashable {
      let target: pid_t?
      let key: Bool
      let code: Int64
    }
    var held = [Held: CGEvent]()
  }
  nonisolated private static let ledger = Ledger()

  nonisolated static func post(_ event: CGEvent, to pid: pid_t? = nil) {
    let release: CGEventType
    let keyboard: Bool
    switch event.type {
    case .keyDown, .keyUp:
      release = .keyUp
      keyboard = true
    case .leftMouseDown, .leftMouseUp:
      release = .leftMouseUp
      keyboard = false
    case .rightMouseDown, .rightMouseUp:
      release = .rightMouseUp
      keyboard = false
    case .otherMouseDown, .otherMouseUp:
      release = .otherMouseUp
      keyboard = false
    default:
      emit(event, to: pid)
      return
    }
    let code = event.getIntegerValueField(
      keyboard ? .keyboardEventKeycode : .mouseEventButtonNumber)
    let held = Ledger.Held(target: pid, key: keyboard, code: code)
    ledger.lock.lock()
    defer { ledger.lock.unlock() }
    if event.type == release {
      ledger.held[held] = nil
    } else {
      guard let up = event.copy() else { return }
      up.type = release
      up.flags = []
      ledger.held[held] = up
    }
    emit(event, to: pid)
  }
  nonisolated private static func emit(_ event: CGEvent, to pid: pid_t?) {

    event.setIntegerValueField(.eventSourceUserData, value: eventTag)
    if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
  }
  nonisolated static func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    let id = UUID()
    ledger.lock.lock()
    if Task.isCancelled {
      ledger.lock.unlock()
      throw CancellationError()
    }
    ledger.pending[id] = (up, pid)
    emit(down, to: pid)
    ledger.lock.unlock()
    ledger.lock.lock()
    defer { ledger.lock.unlock() }
    if ledger.pending.removeValue(forKey: id) != nil { emit(up, to: pid) }
  }
  nonisolated static func releaseAll() {
    ledger.lock.lock()
    defer { ledger.lock.unlock() }
    for (event, pid) in ledger.pending.values { emit(event, to: pid) }
    for (held, up) in ledger.held { emit(up, to: held.target) }
    ledger.held.removeAll()
    ledger.pending.removeAll()
  }
  nonisolated func releaseAll() { Self.releaseAll() }
}
