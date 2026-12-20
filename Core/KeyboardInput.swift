// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Carbon.HIToolbox
import Cocoa

// Simulated keyboard foundation module (D02).
//
// Contract:
// - Only synthesizes key events and delivers them to the explicit target PID through a
//   KeyboardEventSink. The default sink reuses InputArbiter (postToPid + eventTag +
//   held-release ledger); there is deliberately no global HID posting path.
// - Never logs, stores or reads user input, and never touches the pasteboard. The text
//   passed to type(_:characterDelay:) is only turned into key events for the target PID.
// - Does not modify SafetyEngine whitelists or approval policy. Callers keep existing
//   SafetyEngine checks in front of every call.
// - Every generated event carries InputArbiter.eventTag.
// - Shortcut and modifier operations release any modifier keys they pressed when they
//   fail or are cancelled; releaseAll() and deinit release held modifiers.

/// Modifier keys as a set. Raw values are stable and used for persistence strings.
struct KeyboardModifiers: OptionSet, Hashable, Sendable {
  let rawValue: UInt

  static let control = KeyboardModifiers(rawValue: 1 << 0)
  static let option = KeyboardModifiers(rawValue: 1 << 1)
  static let shift = KeyboardModifiers(rawValue: 1 << 2)
  static let command = KeyboardModifiers(rawValue: 1 << 3)

  /// Canonical order used for flagsChanged events, display symbols and persistence:
  /// control, option, shift, command (⌃⌥⇧⌘).
  static let canonicalOrder: [KeyboardModifiers] = [.control, .option, .shift, .command]

  init(rawValue: UInt) { self.rawValue = rawValue }

  init(cgFlags: CGEventFlags) {
    var value: KeyboardModifiers = []
    if cgFlags.contains(.maskControl) { value.insert(.control) }
    if cgFlags.contains(.maskAlternate) { value.insert(.option) }
    if cgFlags.contains(.maskShift) { value.insert(.shift) }
    if cgFlags.contains(.maskCommand) { value.insert(.command) }
    self = value
  }

  init(nsFlags: NSEvent.ModifierFlags) {
    var value: KeyboardModifiers = []
    if nsFlags.contains(.control) { value.insert(.control) }
    if nsFlags.contains(.option) { value.insert(.option) }
    if nsFlags.contains(.shift) { value.insert(.shift) }
    if nsFlags.contains(.command) { value.insert(.command) }
    self = value
  }

  /// CGEvent.flags representation.
  var cgFlags: CGEventFlags {
    var flags: CGEventFlags = []
    if contains(.control) { flags.insert(.maskControl) }
    if contains(.option) { flags.insert(.maskAlternate) }
    if contains(.shift) { flags.insert(.maskShift) }
    if contains(.command) { flags.insert(.maskCommand) }
    return flags
  }

  /// Single modifiers in canonical order.
  var orderedKeys: [KeyboardModifierKey] {
    KeyboardModifierKey.allCases.filter { contains($0.modifiers) }
  }

  /// macOS symbol string in canonical order, for example "⇧⌘".
  var symbols: String {
    var out = ""
    if contains(.control) { out += "⌃" }
    if contains(.option) { out += "⌥" }
    if contains(.shift) { out += "⇧" }
    if contains(.command) { out += "⌘" }
    return out
  }

  var canonicalNames: [String] { orderedKeys.map(\.canonicalName) }

  /// Parses a single modifier name: control, option, shift or command.
  init?(canonicalName: String) {
    switch canonicalName {
    case "control": self = .control
    case "option": self = .option
    case "shift": self = .shift
    case "command": self = .command
    default: return nil
    }
  }
}

/// A single modifier key: its set member, macOS virtual key code and persistence name.
enum KeyboardModifierKey: String, CaseIterable, Sendable {
  case control, option, shift, command

  var modifiers: KeyboardModifiers {
    switch self {
    case .control: return .control
    case .option: return .option
    case .shift: return .shift
    case .command: return .command
    }
  }

  var canonicalName: String { rawValue }

  var keyCode: CGKeyCode {
    switch self {
    case .control: return CGKeyCode(kVK_Control)
    case .option: return CGKeyCode(kVK_Option)
    case .shift: return CGKeyCode(kVK_Shift)
    case .command: return CGKeyCode(kVK_Command)
    }
  }
}

/// Keys supported by the simulated keyboard. Raw values are stable persistence names.
enum KeyboardKey: String, CaseIterable, Codable, Sendable {
  case a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z
  case zero = "0", one = "1", two = "2", three = "3", four = "4"
  case five = "5", six = "6", seven = "7", eight = "8", nine = "9"
  case minus, equal, leftBracket, rightBracket, backslash, semicolon, quote
  case comma, period, slash, grave
  case returnKey = "return", tab, space, delete, escape, forwardDelete
  case leftArrow, rightArrow, upArrow, downArrow, home, end, pageUp, pageDown
  case f1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

  var keyCode: CGKeyCode {
    switch self {
    case .a: return CGKeyCode(kVK_ANSI_A)
    case .b: return CGKeyCode(kVK_ANSI_B)
    case .c: return CGKeyCode(kVK_ANSI_C)
    case .d: return CGKeyCode(kVK_ANSI_D)
    case .e: return CGKeyCode(kVK_ANSI_E)
    case .f: return CGKeyCode(kVK_ANSI_F)
    case .g: return CGKeyCode(kVK_ANSI_G)
    case .h: return CGKeyCode(kVK_ANSI_H)
    case .i: return CGKeyCode(kVK_ANSI_I)
    case .j: return CGKeyCode(kVK_ANSI_J)
    case .k: return CGKeyCode(kVK_ANSI_K)
    case .l: return CGKeyCode(kVK_ANSI_L)
    case .m: return CGKeyCode(kVK_ANSI_M)
    case .n: return CGKeyCode(kVK_ANSI_N)
    case .o: return CGKeyCode(kVK_ANSI_O)
    case .p: return CGKeyCode(kVK_ANSI_P)
    case .q: return CGKeyCode(kVK_ANSI_Q)
    case .r: return CGKeyCode(kVK_ANSI_R)
    case .s: return CGKeyCode(kVK_ANSI_S)
    case .t: return CGKeyCode(kVK_ANSI_T)
    case .u: return CGKeyCode(kVK_ANSI_U)
    case .v: return CGKeyCode(kVK_ANSI_V)
    case .w: return CGKeyCode(kVK_ANSI_W)
    case .x: return CGKeyCode(kVK_ANSI_X)
    case .y: return CGKeyCode(kVK_ANSI_Y)
    case .z: return CGKeyCode(kVK_ANSI_Z)
    case .zero: return CGKeyCode(kVK_ANSI_0)
    case .one: return CGKeyCode(kVK_ANSI_1)
    case .two: return CGKeyCode(kVK_ANSI_2)
    case .three: return CGKeyCode(kVK_ANSI_3)
    case .four: return CGKeyCode(kVK_ANSI_4)
    case .five: return CGKeyCode(kVK_ANSI_5)
    case .six: return CGKeyCode(kVK_ANSI_6)
    case .seven: return CGKeyCode(kVK_ANSI_7)
    case .eight: return CGKeyCode(kVK_ANSI_8)
    case .nine: return CGKeyCode(kVK_ANSI_9)
    case .minus: return CGKeyCode(kVK_ANSI_Minus)
    case .equal: return CGKeyCode(kVK_ANSI_Equal)
    case .leftBracket: return CGKeyCode(kVK_ANSI_LeftBracket)
    case .rightBracket: return CGKeyCode(kVK_ANSI_RightBracket)
    case .backslash: return CGKeyCode(kVK_ANSI_Backslash)
    case .semicolon: return CGKeyCode(kVK_ANSI_Semicolon)
    case .quote: return CGKeyCode(kVK_ANSI_Quote)
    case .comma: return CGKeyCode(kVK_ANSI_Comma)
    case .period: return CGKeyCode(kVK_ANSI_Period)
    case .slash: return CGKeyCode(kVK_ANSI_Slash)
    case .grave: return CGKeyCode(kVK_ANSI_Grave)
    case .returnKey: return CGKeyCode(kVK_Return)
    case .tab: return CGKeyCode(kVK_Tab)
    case .space: return CGKeyCode(kVK_Space)
    case .delete: return CGKeyCode(kVK_Delete)
    case .escape: return CGKeyCode(kVK_Escape)
    case .forwardDelete: return CGKeyCode(kVK_ForwardDelete)
    case .leftArrow: return CGKeyCode(kVK_LeftArrow)
    case .rightArrow: return CGKeyCode(kVK_RightArrow)
    case .upArrow: return CGKeyCode(kVK_UpArrow)
    case .downArrow: return CGKeyCode(kVK_DownArrow)
    case .home: return CGKeyCode(kVK_Home)
    case .end: return CGKeyCode(kVK_End)
    case .pageUp: return CGKeyCode(kVK_PageUp)
    case .pageDown: return CGKeyCode(kVK_PageDown)
    case .f1: return CGKeyCode(kVK_F1)
    case .f2: return CGKeyCode(kVK_F2)
    case .f3: return CGKeyCode(kVK_F3)
    case .f4: return CGKeyCode(kVK_F4)
    case .f5: return CGKeyCode(kVK_F5)
    case .f6: return CGKeyCode(kVK_F6)
    case .f7: return CGKeyCode(kVK_F7)
    case .f8: return CGKeyCode(kVK_F8)
    case .f9: return CGKeyCode(kVK_F9)
    case .f10: return CGKeyCode(kVK_F10)
    case .f11: return CGKeyCode(kVK_F11)
    case .f12: return CGKeyCode(kVK_F12)
    }
  }

  /// Human-readable key name used by shortcut display strings.
  var displayName: String {
    switch self {
    case .a, .b, .c, .d, .e, .f, .g, .h, .i, .j, .k, .l, .m, .n, .o, .p, .q, .r, .s, .t, .u, .v,
      .w, .x, .y, .z:
      return rawValue.uppercased()
    case .zero, .one, .two, .three, .four, .five, .six, .seven, .eight, .nine:
      return rawValue
    case .minus: return "-"
    case .equal: return "="
    case .leftBracket: return "["
    case .rightBracket: return "]"
    case .backslash: return "\\"
    case .semicolon: return ";"
    case .quote: return "'"
    case .comma: return ","
    case .period: return "."
    case .slash: return "/"
    case .grave: return "\u{60}"
    case .returnKey: return "Return"
    case .tab: return "Tab"
    case .space: return "Space"
    case .delete: return "Delete"
    case .escape: return "Esc"
    case .forwardDelete: return "⌦"
    case .leftArrow: return "←"
    case .rightArrow: return "→"
    case .upArrow: return "↑"
    case .downArrow: return "↓"
    case .home: return "Home"
    case .end: return "End"
    case .pageUp: return "PgUp"
    case .pageDown: return "PgDn"
    case .f1: return "F1"
    case .f2: return "F2"
    case .f3: return "F3"
    case .f4: return "F4"
    case .f5: return "F5"
    case .f6: return "F6"
    case .f7: return "F7"
    case .f8: return "F8"
    case .f9: return "F9"
    case .f10: return "F10"
    case .f11: return "F11"
    case .f12: return "F12"
    }
  }

  private static let keyCodes: [CGKeyCode: KeyboardKey] = Dictionary(
    uniqueKeysWithValues: allCases.map { ($0.keyCode, $0) })

  /// Reverse lookup from a macOS virtual key code.
  init?(keyCode: CGKeyCode) {
    guard let key = Self.keyCodes[keyCode] else { return nil }
    self = key
  }
}

enum KeyboardInputError: Error, LocalizedError, Equatable {
  case invalidTarget(pid_t)
  case invalidCharacterDelay(TimeInterval)
  case characterTooLong(String)
  case invalidRepeatCount(Int)
  case eventCreationFailed

  var errorDescription: String? {
    switch self {
    case .invalidTarget(let pid): return "无效的目标进程：\(pid)"
    case .invalidCharacterDelay(let delay): return "输入间隔无效：\(delay)"
    case .characterTooLong(let character): return "单个字符超出按键长度限制：\(character)"
    case .invalidRepeatCount(let count): return "重复次数无效：\(count)"
    case .eventCreationFailed: return "无法创建键盘事件"
    }
  }
}

/// Delivery boundary. Tests inject a recording sink; production uses ArbiterKeyboardSink.
protocol KeyboardEventSink: Sendable {
  /// Delivers one event to the target PID. Must never fall back to global HID posting.
  func post(_ event: CGEvent, to pid: pid_t)
  /// Delivers a key down/up pair. Either posts both events or throws before pressing.
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws
  /// Releases anything the sink itself still tracks (emergency cleanup).
  func releaseAll()
}

/// Default sink: reuses InputArbiter's tag, ledger and per-PID delivery.
struct ArbiterKeyboardSink: KeyboardEventSink {
  func post(_ event: CGEvent, to pid: pid_t) { InputArbiter.post(event, to: pid) }
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    try InputArbiter.postPair(down, up, to: pid)
  }
  func releaseAll() { InputArbiter.releaseAll() }
}

/// Pure key event construction. No event is posted from this namespace.
enum KeyboardEventFactory {
  /// Maximum UTF-16 units carried by a single keyboardSetUnicodeString event.
  static let maximumUTF16UnitsPerEvent = 20

  @discardableResult
  static func tag(_ event: CGEvent) -> CGEvent {
    event.setIntegerValueField(.eventSourceUserData, value: InputArbiter.eventTag)
    return event
  }

  /// Virtual-key event with explicit modifier flags (no flagsChanged events).
  static func keyEvent(keyCode: CGKeyCode, keyDown: Bool, flags: CGEventFlags) -> CGEvent? {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: keyDown)
    else { return nil }
    event.flags = flags
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    return tag(event)
  }

  /// Unicode key event for one grapheme cluster (1...20 UTF-16 units), flags cleared.
  static func unicodeKeyEvent(_ utf16: [UniChar], keyDown: Bool) -> CGEvent? {
    guard !utf16.isEmpty, utf16.count <= maximumUTF16UnitsPerEvent,
      let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown)
    else { return nil }
    event.flags = []
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    utf16.withUnsafeBufferPointer {
      event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!)
    }
    return tag(event)
  }

  /// Modifier flagsChanged event for a modifier key with the resulting accumulated flags.
  static func modifierEvent(_ keyCode: CGKeyCode, flags: CGEventFlags) -> CGEvent? {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true) else {
      return nil
    }
    event.type = .flagsChanged
    event.flags = flags
    event.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    return tag(event)
  }

  /// Text of a Unicode key event, used by callers/tests to verify event construction.
  static func unicodeText(of event: CGEvent) -> String {
    var length = 0
    var buffer = [UniChar](repeating: 0, count: maximumUTF16UnitsPerEvent)
    event.keyboardGetUnicodeString(
      maxStringLength: maximumUTF16UnitsPerEvent, actualStringLength: &length, unicodeString: &buffer)
    guard length > 0 else { return "" }
    return String(utf16CodeUnits: buffer, count: length)
  }
}

/// Basic editing shortcuts. They only synthesize key events and never access the pasteboard.
enum EditingShortcut: String, CaseIterable, Sendable {
  case selectAll, copy, paste, cut, undo, redo

  var key: KeyboardKey {
    switch self {
    case .selectAll: return .a
    case .copy: return .c
    case .paste: return .v
    case .cut: return .x
    case .undo, .redo: return .z
    }
  }

  var modifiers: KeyboardModifiers {
    switch self {
    case .selectAll, .copy, .paste, .cut, .undo: return [.command]
    case .redo: return [.command, .shift]
    }
  }
}

/// Simulated keyboard. All events are delivered to the explicit target PID only.
final class KeyboardInput: @unchecked Sendable {
  static let maximumCharacterDelay: TimeInterval = 10
  static let maximumRepeatCount = 100

  let target: pid_t
  private let sink: any KeyboardEventSink
  private let lock = NSLock()
  private var heldModifiers: KeyboardModifiers = []

  /// - Parameters:
  ///   - target: destination PID (must be > 0). Events are never posted globally.
  ///   - sink: delivery boundary; defaults to InputArbiter-backed ArbiterKeyboardSink.
  init(target: pid_t, sink: (any KeyboardEventSink)? = nil) throws {
    guard target > 0 else { throw KeyboardInputError.invalidTarget(target) }
    self.target = target
    self.sink = sink ?? ArbiterKeyboardSink()
  }

  deinit {
    // Abnormal release: never leave a synthetic modifier pressed after deallocation.
    let events = Self.releaseEvents(from: heldModifiers, releasing: heldModifiers)
    for event in events { sink.post(event, to: target) }
  }

  // MARK: - State

  /// Modifiers currently held via holdModifiers or shortcut interruption cleanup.
  var modifiersHeld: KeyboardModifiers {
    lock.withLock { heldModifiers }
  }

  // MARK: - Unicode typing

  /// Types text one extended grapheme cluster at a time using Unicode key events.
  /// Chinese, English and Emoji are all sent as Unicode strings. Every character is
  /// validated before typing starts, so an unsupported character types nothing.
  /// - Parameter characterDelay: pause between adjacent characters, 0...maximumCharacterDelay.
  func type(_ text: String, characterDelay: TimeInterval = 0.01) async throws {
    guard characterDelay.isFinite, characterDelay >= 0,
      characterDelay <= Self.maximumCharacterDelay
    else { throw KeyboardInputError.invalidCharacterDelay(characterDelay) }
    guard !text.isEmpty else { return }
    var clusters: [[UniChar]] = []
    clusters.reserveCapacity(text.count)
    for character in text {
      let units = Array(String(character).utf16)
      guard units.count <= KeyboardEventFactory.maximumUTF16UnitsPerEvent else {
        throw KeyboardInputError.characterTooLong(String(character))
      }
      clusters.append(units)
    }
    try Task.checkCancellation()
    for (index, units) in clusters.enumerated() {
      if index > 0, characterDelay > 0 {
        try await Task.sleep(for: .seconds(characterDelay))
      }
      try Task.checkCancellation()
      guard
        let down = KeyboardEventFactory.unicodeKeyEvent(units, keyDown: true),
        let up = KeyboardEventFactory.unicodeKeyEvent(units, keyDown: false)
      else { throw KeyboardInputError.eventCreationFailed }
      try sink.postPair(down, up, to: target)
    }
  }

  // MARK: - Keys and shortcuts

  /// Presses and releases one key. Modifiers are encoded as event flags only (no separate
  /// flagsChanged events), which is enough for arrows with Shift, Tab, Return, Escape,
  /// Delete and similar single-key actions. Modifiers held via holdModifiers are included.
  func press(_ key: KeyboardKey, modifiers: KeyboardModifiers = [], repeatCount: Int = 1) throws {
    guard (1...Self.maximumRepeatCount).contains(repeatCount) else {
      throw KeyboardInputError.invalidRepeatCount(repeatCount)
    }
    lock.lock()
    defer { lock.unlock() }
    let flags = heldModifiers.union(modifiers).cgFlags
    for _ in 0..<repeatCount {
      try Task.checkCancellation()
      guard
        let down = KeyboardEventFactory.keyEvent(keyCode: key.keyCode, keyDown: true, flags: flags),
        let up = KeyboardEventFactory.keyEvent(keyCode: key.keyCode, keyDown: false, flags: flags)
      else { throw KeyboardInputError.eventCreationFailed }
      try sink.postPair(down, up, to: target)
    }
  }

  /// Presses modifier keys as real flagsChanged events, sends the key down/up pair with
  /// the combined flags, then releases the modifiers it pressed. Modifiers that were
  /// already held are left held. On cancellation/error every modifier pressed by this
  /// call is released before the error is rethrown.
  func shortcut(_ key: KeyboardKey, modifiers: KeyboardModifiers) throws {
    guard !modifiers.isEmpty else { return try press(key) }
    lock.lock()
    defer { lock.unlock() }
    try Task.checkCancellation()
    let base = heldModifiers
    let fresh = modifiers.subtracting(base)
    let current = base.union(modifiers)
    let downEvents = Self.pressEvents(from: base, pressing: fresh)
    let upEvents = Self.releaseEvents(from: current, releasing: fresh)
    guard downEvents.count == fresh.orderedKeys.count, upEvents.count == fresh.orderedKeys.count
    else { throw KeyboardInputError.eventCreationFailed }
    let flags = current.cgFlags
    guard
      let down = KeyboardEventFactory.keyEvent(keyCode: key.keyCode, keyDown: true, flags: flags),
      let up = KeyboardEventFactory.keyEvent(keyCode: key.keyCode, keyDown: false, flags: flags)
    else { throw KeyboardInputError.eventCreationFailed }
    // All events are constructed before anything is posted, so a construction failure
    // cannot leave modifiers pressed.
    for event in downEvents { sink.post(event, to: target) }
    do {
      try sink.postPair(down, up, to: target)
    } catch {
      for event in upEvents { sink.post(event, to: target) }
      throw error
    }
    for event in upEvents { sink.post(event, to: target) }
  }

  /// Runs a basic editing shortcut (⌘A, ⌘C, ⌘V, ⌘X, ⌘Z, ⇧⌘Z).
  func edit(_ command: EditingShortcut) throws {
    try shortcut(command.key, modifiers: command.modifiers)
  }

  // MARK: - Explicit modifier state

  /// Presses modifier keys (flagsChanged events) and leaves them held until
  /// releaseModifiers(_:) or releaseAll(). Returns without change if already held.
  func holdModifiers(_ modifiers: KeyboardModifiers) throws {
    lock.lock()
    defer { lock.unlock() }
    let fresh = modifiers.subtracting(heldModifiers)
    guard !fresh.isEmpty else { return }
    let events = Self.pressEvents(from: heldModifiers, pressing: fresh)
    guard events.count == fresh.orderedKeys.count else {
      throw KeyboardInputError.eventCreationFailed
    }
    heldModifiers.formUnion(fresh)
    for event in events { sink.post(event, to: target) }
  }

  /// Releases held modifier keys in reverse order. Returns the number released.
  @discardableResult
  func releaseModifiers(_ modifiers: KeyboardModifiers) -> Int {
    lock.lock()
    defer { lock.unlock() }
    let releasing = heldModifiers.intersection(modifiers)
    guard !releasing.isEmpty else { return 0 }
    let events = Self.releaseEvents(from: heldModifiers, releasing: releasing)
    heldModifiers.subtract(releasing)
    for event in events { sink.post(event, to: target) }
    return events.count
  }

  /// Abnormal release: lifts every modifier held by this instance (flagsChanged events
  /// restoring the empty flags) and asks the sink to flush anything it still tracks —
  /// with the default sink this flushes InputArbiter's synthetic held keys.
  @discardableResult
  func releaseAll() -> Int {
    let releasing = lock.withLock { heldModifiers }
    let count = releasing.isEmpty ? 0 : releaseModifiers(releasing)
    sink.releaseAll()
    return count
  }

  // MARK: - Event helpers

  /// flagsChanged events that press the given modifiers on top of a held set.
  private static func pressEvents(from held: KeyboardModifiers, pressing: KeyboardModifiers)
    -> [CGEvent]
  {
    var current = held
    var events: [CGEvent] = []
    for key in pressing.orderedKeys {
      current.insert(key.modifiers)
      if let event = KeyboardEventFactory.modifierEvent(key.keyCode, flags: current.cgFlags) {
        events.append(event)
      }
    }
    return events
  }

  /// flagsChanged events that release the given modifiers from a held set, in reverse order.
  private static func releaseEvents(from held: KeyboardModifiers, releasing: KeyboardModifiers)
    -> [CGEvent]
  {
    var current = held
    var events: [CGEvent] = []
    for key in releasing.orderedKeys.reversed() {
      current.remove(key.modifiers)
      if let event = KeyboardEventFactory.modifierEvent(key.keyCode, flags: current.cgFlags) {
        events.append(event)
      }
    }
    return events
  }
}
