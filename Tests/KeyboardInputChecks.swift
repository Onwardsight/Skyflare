// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

// D08 offline checks for Core/KeyboardInput.swift.
// Events are only inspected through a recording sink; nothing is posted to the system.
//
// Standalone run:
//   swiftc -DKEYBOARD_CHECKS_MAIN Core/InputArbiter.swift Core/KeyboardInput.swift Tests/KeyboardInputChecks.swift -o /tmp/sf-keyboard-checks && /tmp/sf-keyboard-checks

struct SyntheticKeyboardFailure: Error {}

final class RecordingKeyboardSink: KeyboardEventSink, @unchecked Sendable {
  struct Log {
    var events: [CGEvent] = []
    var pids: [pid_t] = []
    var pairCount = 0
    var releaseAllCount = 0
  }
  private let lock = NSLock()
  private var state = Log()
  private var nextPairError: Error?

  func failNextPair(_ error: Error?) { lock.withLock { nextPairError = error } }

  func post(_ event: CGEvent, to pid: pid_t) {
    lock.withLock {
      state.events.append(event)
      state.pids.append(pid)
    }
  }

  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    if Task.isCancelled { throw CancellationError() }
    let failure: Error? = lock.withLock {
      let pending = nextPairError
      nextPairError = nil
      return pending
    }
    if let failure { throw failure }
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

enum KeyboardInputChecks {
  static let target: pid_t = 5151

  static func run() async -> Int32 {
    var count = 0
    var failures: [String] = []

    func check(_ condition: Bool, _ name: String) {
      count += 1
      if !condition {
        failures.append(name)
        print("  FAIL [keyboard] \(name)")
      }
    }

    func expectThrow(_ name: String, _ body: () throws -> Void, _ matches: (Error) -> Bool) {
      count += 1
      do {
        try body()
        failures.append(name)
        print("  FAIL [keyboard] \(name) (expected an error, none thrown)")
      } catch {
        if !matches(error) {
          failures.append(name)
          print("  FAIL [keyboard] \(name) (unexpected error: \(error))")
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
        print("  FAIL [keyboard] \(name) (expected an error, none thrown)")
      } catch {
        if !matches(error) {
          failures.append(name)
          print("  FAIL [keyboard] \(name) (unexpected error: \(error))")
        }
      }
    }

    func keyCode(_ event: CGEvent) -> Int {
      Int(event.getIntegerValueField(.keyboardEventKeycode))
    }
    func autorepeat(_ event: CGEvent) -> Int64 {
      event.getIntegerValueField(.keyboardEventAutorepeat)
    }
    func tagged(_ event: CGEvent) -> Bool {
      event.getIntegerValueField(.eventSourceUserData) == InputArbiter.eventTag
    }
    func allTagged(_ events: [CGEvent]) -> Bool { !events.isEmpty && events.allSatisfy(tagged) }
    func allTargeted(_ pids: [pid_t]) -> Bool { !pids.isEmpty && pids.allSatisfy { $0 == target } }
    func isFlagsChanged(_ event: CGEvent) -> Bool { event.type == .flagsChanged }
    func isKeyDown(_ event: CGEvent) -> Bool { event.type == .keyDown }
    func isKeyUp(_ event: CGEvent) -> Bool { event.type == .keyUp }
    func modifierBits(_ event: CGEvent) -> CGEventFlags {
      event.flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
    }
    func cg(_ modifiers: KeyboardModifiers) -> CGEventFlags { modifiers.cgFlags }

    // --- Modifier option set ---

    check(cg([.command]) == .maskCommand, "command maps to maskCommand")
    check(cg([.shift]) == .maskShift, "shift maps to maskShift")
    check(cg([.option]) == .maskAlternate, "option maps to maskAlternate")
    check(cg([.control]) == .maskControl, "control maps to maskControl")
    let allMods: KeyboardModifiers = [.control, .option, .shift, .command]
    check(
      cg(allMods) == [.maskControl, .maskAlternate, .maskShift, .maskCommand],
      "all modifiers combine into CGEvent flags")
    check(KeyboardModifiers(cgFlags: cg(allMods)) == allMods, "CGEvent flags round trip")
    check(KeyboardModifiers(cgFlags: [.maskSecondaryFn, .maskAlphaShift]).isEmpty, "fn/caps ignored")
    check(allMods.symbols == "⌃⌥⇧⌘", "modifier symbols use canonical order")
    check(
      allMods.canonicalNames == ["control", "option", "shift", "command"],
      "modifier canonical names in order")
    check(
      KeyboardModifiers(canonicalName: "command") == .command
        && KeyboardModifiers(canonicalName: "cmd") == nil,
      "modifier canonical name parsing")
    let nsMods = KeyboardModifiers(nsFlags: [.command, .shift, .function, .capsLock])
    check(nsMods == [.command, .shift], "NSEvent flags map to command+shift only")

    // --- Keys ---

    check(
      KeyboardKey.allCases.allSatisfy { KeyboardKey(keyCode: $0.keyCode) == $0 },
      "every KeyboardKey round trips through its virtual key code")
    check(
      KeyboardKey(keyCode: 36) == .returnKey && KeyboardKey(keyCode: 53) == .escape
        && KeyboardKey(keyCode: 8) == .c && KeyboardKey(keyCode: 200) == nil,
      "virtual key code lookup for known and unknown codes")
    check(
      KeyboardKey.a.displayName == "A" && KeyboardKey.zero.displayName == "0"
        && KeyboardKey.space.displayName == "Space" && KeyboardKey.escape.displayName == "Esc"
        && KeyboardKey.leftArrow.displayName == "←" && KeyboardKey.f12.displayName == "F12"
        && KeyboardKey.grave.displayName == "\u{60}",
      "key display names")
    check(
      KeyboardKey.escape.rawValue == "escape" && KeyboardKey.returnKey.rawValue == "return"
        && KeyboardKey.five.rawValue == "5", "key persistence raw values")

    // --- Construction ---

    let sink = RecordingKeyboardSink()
    expectThrow("init rejects pid 0", { _ = try KeyboardInput(target: 0, sink: sink) }) {
      ($0 as? KeyboardInputError) == .invalidTarget(0)
    }
    expectThrow("init rejects negative pid", { _ = try KeyboardInput(target: -3, sink: sink) }) {
      ($0 as? KeyboardInputError) == .invalidTarget(-3)
    }
    let input = try! KeyboardInput(target: target, sink: sink)

    // --- Special keys ---

    let specialKeys: [(KeyboardKey, Int)] = [
      (.returnKey, 36), (.tab, 48), (.escape, 53), (.delete, 51), (.forwardDelete, 117),
      (.leftArrow, 123), (.rightArrow, 124), (.upArrow, 126), (.downArrow, 125), (.home, 115),
      (.end, 119), (.pageUp, 116), (.pageDown, 121), (.space, 49),
    ]
    for (key, code) in specialKeys {
      sink.reset()
      try? input.press(key)
      let log = sink.log
      check(
        log.events.count == 2 && isKeyDown(log.events[0]) && isKeyUp(log.events[1])
          && keyCode(log.events[0]) == code && keyCode(log.events[1]) == code
          && log.events.allSatisfy { $0.flags.isEmpty && autorepeat($0) == 0 && tagged($0) }
          && log.pairCount == 1 && allTargeted(log.pids),
        "press \(key.rawValue) emits tagged down/up with key code \(code)")
    }

    sink.reset()
    try? input.press(.leftArrow, modifiers: [.shift, .option])
    var log = sink.log
    check(
      log.events.count == 2
        && log.events.allSatisfy { $0.flags == [.maskShift, .maskAlternate] }
        && log.events.allSatisfy { keyCode($0) == 123 },
      "press with modifiers sets flags on both down and up")
    check(allTagged(log.events) && allTargeted(log.pids), "press with modifiers keeps tag and pid")

    sink.reset()
    try? input.press(.rightArrow, repeatCount: 3)
    check(
      sink.log.events.count == 6 && sink.log.pairCount == 3
        && sink.log.events.allSatisfy { keyCode($0) == 124 },
      "press repeatCount emits three down/up pairs")
    expectThrow("press rejects repeatCount 0", { try input.press(.a, repeatCount: 0) }) {
      ($0 as? KeyboardInputError) == .invalidRepeatCount(0)
    }
    expectThrow("press rejects repeatCount 101", { try input.press(.a, repeatCount: 101) }) {
      ($0 as? KeyboardInputError) == .invalidRepeatCount(101)
    }

    sink.reset()
    let cancelledPress = Task { () -> Error? in
      withUnsafeCurrentTask { $0?.cancel() }
      do {
        try input.press(.returnKey)
        return nil
      } catch { return error }
    }
    let cancelledPressResult = await cancelledPress.value
    check(
      cancelledPressResult is CancellationError && sink.log.events.isEmpty,
      "cancelled press throws CancellationError without emitting")

    // --- Unicode typing ---

    func typedCharacters(_ events: [CGEvent]) -> [String] {
      events.filter(isKeyUp).map { KeyboardEventFactory.unicodeText(of: $0) }
    }

    sink.reset()
    try? await input.type("Hello", characterDelay: 0)
    log = sink.log
    check(
      log.events.count == 10 && log.pairCount == 5,
      "typing English emits one down/up pair per character")
    check(
      typedCharacters(log.events) == ["H", "e", "l", "l", "o"],
      "English characters are sent as individual Unicode events")
    check(
      log.events.allSatisfy {
        keyCode($0) == 0 && autorepeat($0) == 0 && modifierBits($0).isEmpty && tagged($0)
          && $0.flags.isEmpty
      },
      "Unicode events use key code 0, no modifiers, no autorepeat and carry the tag")
    check(allTargeted(log.pids), "Unicode events target the requested pid")

    sink.reset()
    try? await input.type("你好世界", characterDelay: 0)
    log = sink.log
    check(
      typedCharacters(log.events) == ["你", "好", "世", "界"],
      "Chinese characters are sent one by one")
    check(
      log.events.count == 8 && log.events.allSatisfy { KeyboardEventFactory.unicodeText(of: $0).utf16.count == 1 },
      "Chinese down and up events both carry the character")

    sink.reset()
    try? await input.type("Hi 你好!", characterDelay: 0)
    log = sink.log
    check(
      typedCharacters(log.events) == ["H", "i", " ", "你", "好", "!"],
      "mixed English, space, Chinese and punctuation keep order")
    check(log.events.count == 12, "mixed text emits 6 pairs")

    sink.reset()
    let emoji = "😀👍🏽🇨🇳👨‍👩‍👧‍👦"
    try? await input.type(emoji, characterDelay: 0)
    log = sink.log
    check(
      typedCharacters(log.events) == ["😀", "👍🏽", "🇨🇳", "👨‍👩‍👧‍👦"],
      "Emoji grapheme clusters are sent intact (including skin tone, flag, ZWJ family)")
    check(log.events.count == 8, "Emoji text emits one pair per grapheme cluster")
    check(
      log.events.filter(isKeyUp).allSatisfy {
        KeyboardEventFactory.unicodeText(of: $0).utf16.count > 0
      },
      "Emoji up events also carry their Unicode text")
    let familyUnits = "👨‍👩‍👧‍👦".utf16.count
    let familyDown = log.events[6]
    check(
      familyUnits == 11 && KeyboardEventFactory.unicodeText(of: familyDown) == "👨‍👩‍👧‍👦",
      "ZWJ family emoji round trips in a single event")

    sink.reset()
    try? await input.type("", characterDelay: 0)
    check(sink.log.events.isEmpty, "typing empty string emits nothing")

    for badDelay in [-0.1, 10.1, Double.nan, Double.infinity] {
      await expectThrowAsync("type rejects delay \(badDelay)", {
        try await input.type("A", characterDelay: badDelay)
      }) {
        if let e = $0 as? KeyboardInputError, case .invalidCharacterDelay = e { return true }
        return false
      }
    }
    check(sink.log.events.isEmpty, "invalid character delays emit nothing")

    let oversized = String(repeating: "👨\u{200D}", count: 11) + "👨"
    check(oversized.count == 1 && oversized.utf16.count > 20, "oversized test glyph is one 35-unit cluster")
    sink.reset()
    await expectThrowAsync("type rejects a grapheme cluster over 20 UTF-16 units", {
      try await input.type("A" + oversized, characterDelay: 0)
    }) {
      if let e = $0 as? KeyboardInputError, case .characterTooLong = e { return true }
      return false
    }
    check(sink.log.events.isEmpty, "oversized glyph fails before typing anything")

    sink.reset()
    let speedStart = Date()
    try? await input.type("abcd", characterDelay: 0.05)
    let speedElapsed = Date().timeIntervalSince(speedStart)
    check(speedElapsed >= 0.13, "typing waits characterDelay between adjacent characters")
    check(speedElapsed < 2.0, "typing speed test finishes promptly")
    check(sink.log.events.count == 8, "timed typing still emits all characters")

    sink.reset()
    let typingTask = Task { () -> Error? in
      do {
        try await input.type(String(repeating: "a", count: 200), characterDelay: 0.02)
        return nil
      } catch { return error }
    }
    var typeSpin = 0
    while sink.log.events.count < 4 && typeSpin < 400 {
      try? await Task.sleep(for: .milliseconds(5))
      typeSpin += 1
    }
    typingTask.cancel()
    let typingResult = await typingTask.value
    log = sink.log
    check(typingResult is CancellationError, "cancelled typing throws CancellationError")
    check(log.events.count % 2 == 0 && log.events.count >= 4, "cancelled typing keeps whole pairs")
    check(log.events.count < 400, "cancelled typing stops before the end")
    check(log.events.last.map(isKeyUp) == true, "cancelled typing ends on a key up event")

    // --- Shortcuts and modifier lifecycle ---

    sink.reset()
    try? input.shortcut(.c, modifiers: [.command])
    log = sink.log
    check(log.events.count == 4, "cmd+c emits 4 events")
    check(
      log.events.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged],
      "cmd+c event types: modifier down, key pair, modifier up")
    check(log.events.map(keyCode) == [55, 8, 8, 55], "cmd+c key codes")
    check(
      log.events.map(\.flags) == [[.maskCommand], [.maskCommand], [.maskCommand], []],
      "cmd+c modifier flags accumulate then clear")
    check(allTagged(log.events) && allTargeted(log.pids), "shortcut events are tagged and target the pid")
    check(input.modifiersHeld.isEmpty, "shortcut leaves no modifier held")

    sink.reset()
    try? input.shortcut(.z, modifiers: [.command, .shift])
    log = sink.log
    check(log.events.count == 6, "cmd+shift+z emits 6 events")
    check(
      log.events.map(\.type) == [
        .flagsChanged, .flagsChanged, .keyDown, .keyUp, .flagsChanged, .flagsChanged,
      ], "cmd+shift+z event types")
    check(log.events.map(keyCode) == [56, 55, 6, 6, 55, 56], "cmd+shift+z key code order")
    check(
      log.events.map(\.flags) == [
        [.maskShift], [.maskShift, .maskCommand], [.maskShift, .maskCommand],
        [.maskShift, .maskCommand], [.maskShift], [],
      ], "cmd+shift+z flags are cumulative on press and reverse on release")

    sink.reset()
    try? input.shortcut(.space, modifiers: allMods)
    log = sink.log
    check(
      log.events.map(keyCode) == [59, 58, 56, 55, 49, 49, 55, 56, 58, 59],
      "four-modifier shortcut presses in canonical order and releases in reverse")
    check(
      log.events[0].flags == [.maskControl]
        && log.events[1].flags == [.maskControl, .maskAlternate]
        && log.events[2].flags == [.maskControl, .maskAlternate, .maskShift]
        && log.events[3].flags == [.maskControl, .maskAlternate, .maskShift, .maskCommand]
        && log.events[9].flags.isEmpty,
      "four-modifier flags build up and clear completely")
    check(input.modifiersHeld.isEmpty, "four-modifier shortcut cleans up")

    sink.reset()
    try? input.shortcut(.a, modifiers: [])
    log = sink.log
    check(
      log.events.count == 2 && isKeyDown(log.events[0]) && keyCode(log.events[0]) == 0
        && log.events.allSatisfy { $0.flags.isEmpty },
      "shortcut with empty modifiers behaves like press")

    // Editing shortcuts.
    let editingCases: [(EditingShortcut, Int, CGEventFlags)] = [
      (.selectAll, 0, [.maskCommand]), (.copy, 8, [.maskCommand]), (.paste, 9, [.maskCommand]),
      (.cut, 7, [.maskCommand]), (.undo, 6, [.maskCommand]), (.redo, 6, [.maskCommand, .maskShift]),
    ]
    for (command, code, flags) in editingCases {
      sink.reset()
      try? input.edit(command)
      log = sink.log
      let keyEvents = log.events.filter { isKeyDown($0) || isKeyUp($0) }
      check(
        keyEvents.count == 2 && keyEvents.allSatisfy { keyCode($0) == code && $0.flags == flags }
          && (log.events.first?.type == .flagsChanged) && log.events.last?.flags.isEmpty == true
          && input.modifiersHeld.isEmpty,
        "editing shortcut \(command.rawValue) sends key code \(code) with modifiers and cleans up")
    }

    // Hold modifiers explicitly.
    sink.reset()
    try? input.holdModifiers([.command, .shift])
    log = sink.log
    check(
      log.events.count == 2 && log.events.allSatisfy(isFlagsChanged)
        && log.events.map(keyCode) == [56, 55]
        && log.events.map(\.flags) == [[.maskShift], [.maskShift, .maskCommand]],
      "holdModifiers presses modifiers in canonical order with cumulative flags")
    check(input.modifiersHeld == [.command, .shift], "modifiersHeld reflects held modifiers")

    try? input.holdModifiers([.shift, .command])
    check(sink.log.events.count == 2, "holding already held modifiers is a no-op")

    sink.reset()
    try? input.press(.c)
    log = sink.log
    check(
      log.events.count == 2 && log.events.allSatisfy { $0.flags == [.maskShift, .maskCommand] }
        && log.events.allSatisfy { keyCode($0) == 8 },
      "press includes modifiers held with holdModifiers")
    check(input.modifiersHeld == [.command, .shift], "press does not change held modifiers")

    sink.reset()
    let releasedShift = input.releaseModifiers([.shift])
    log = sink.log
    check(releasedShift == 1, "releaseModifiers returns released count")
    check(
      log.events.count == 1 && log.events[0].type == .flagsChanged && keyCode(log.events[0]) == 56
        && log.events[0].flags == [.maskCommand],
      "releaseModifiers releases only the requested modifier")
    check(input.modifiersHeld == [.command], "modifiersHeld keeps command after releasing shift")
    check(input.releaseModifiers([.shift]) == 0, "releasing a modifier not held returns 0")

    sink.reset()
    try? input.holdModifiers([.option])
    log = sink.log
    check(
      log.events.count == 1 && keyCode(log.events[0]) == 58
        && log.events[0].flags == [.maskCommand, .maskAlternate],
      "holding option while command is held keeps command flags")
    sink.reset()
    let releasedAll = input.releaseAll()
    log = sink.log
    check(releasedAll == 2, "releaseAll returns both held modifiers")
    check(
      log.events.count == 2 && log.events.map(keyCode) == [55, 58]
        && log.events[0].flags == [.maskAlternate] && log.events[1].flags.isEmpty,
      "releaseAll releases modifiers in reverse canonical order and clears flags")
    check(input.modifiersHeld.isEmpty, "modifiersHeld empty after releaseAll")
    check(sink.log.releaseAllCount == 1, "releaseAll also flushes the sink ledger")

    // Shortcut while a modifier is already held does not duplicate its flagsChanged.
    sink.reset()
    try? input.holdModifiers([.command])
    sink.reset()
    try? input.shortcut(.v, modifiers: [.command])
    log = sink.log
    check(
      log.events.count == 2 && log.events.allSatisfy(isKeyDown) == false
        && log.events.allSatisfy { $0.flags == [.maskCommand] } && keyCode(log.events[0]) == 9,
      "shortcut with already held command sends only the key pair")
    check(input.modifiersHeld == [.command], "shortcut keeps pre-existing held modifier")
    _ = input.releaseAll()
    check(input.modifiersHeld.isEmpty, "cleanup after held shortcut")

    // Failure while posting the key pair still releases the modifiers of this call.
    sink.reset()
    sink.failNextPair(SyntheticKeyboardFailure())
    expectThrow("shortcut rethrows sink failure", {
      try input.shortcut(.c, modifiers: [.command, .shift])
    }) { $0 is SyntheticKeyboardFailure }
    log = sink.log
    check(
      log.events.map(\.type) == [.flagsChanged, .flagsChanged, .flagsChanged, .flagsChanged],
      "failed shortcut posts only modifier events (press and release)")
    check(
      log.events.map(keyCode) == [56, 55, 55, 56] && log.events.map(\.flags) == [
        [.maskShift], [.maskShift, .maskCommand], [.maskShift], [],
      ], "failed shortcut releases every modifier it pressed")
    check(input.modifiersHeld.isEmpty, "failed shortcut leaves no modifier held")

    sink.reset()
    sink.failNextPair(CancellationError())
    expectThrow("shortcut rethrows cancellation from sink", {
      try input.shortcut(.a, modifiers: [.command])
    }) { $0 is CancellationError }
    log = sink.log
    check(
      log.events.map(\.type) == [.flagsChanged, .flagsChanged]
        && log.events.map(keyCode) == [55, 55] && log.events.last?.flags.isEmpty == true,
      "cancellation during shortcut pair still releases command")
    check(input.modifiersHeld.isEmpty, "cancelled shortcut leaves no modifier held")

    sink.reset()
    let cancelledShortcut = Task { () -> Error? in
      withUnsafeCurrentTask { $0?.cancel() }
      do {
        try input.shortcut(.c, modifiers: [.command])
        return nil
      } catch { return error }
    }
    let cancelledShortcutResult = await cancelledShortcut.value
    check(
      cancelledShortcutResult is CancellationError && sink.log.events.isEmpty,
      "cancelled shortcut throws before emitting any event")

    // Deallocation releases held modifiers.
    sink.reset()
    var temporary: KeyboardInput? = try! KeyboardInput(target: target, sink: sink)
    try? temporary!.holdModifiers([.option])
    sink.reset()
    temporary = nil
    log = sink.log
    check(
      log.events.count == 1 && log.events[0].type == .flagsChanged && keyCode(log.events[0]) == 58
        && log.events[0].flags.isEmpty && tagged(log.events[0]),
      "deinit releases held modifiers")

    // --- Factory edge cases ---

    check(
      KeyboardEventFactory.unicodeKeyEvent([], keyDown: true) == nil,
      "factory rejects empty Unicode event")
    check(
      KeyboardEventFactory.unicodeKeyEvent(Array(repeating: 0x41, count: 21), keyDown: true) == nil,
      "factory rejects Unicode events over 20 UTF-16 units")
    let twenty = KeyboardEventFactory.unicodeKeyEvent(
      Array(repeating: 0x41, count: 20), keyDown: true)
    check(
      twenty.map { KeyboardEventFactory.unicodeText(of: $0).utf16.count == 20 } == true,
      "factory accepts exactly 20 UTF-16 units")
    let modifier = KeyboardEventFactory.modifierEvent(55, flags: [.maskCommand])
    check(
      modifier?.type == .flagsChanged && modifier.map(keyCode) == 55
        && modifier?.flags == [.maskCommand] && modifier.map(tagged) == true,
      "factory builds tagged flagsChanged modifier event")

    if failures.isEmpty {
      print("PASS [keyboard] \(count) checks")
      return 0
    }
    print("FAILED [keyboard] \(failures.count)/\(count) checks")
    return 1
  }
}

#if KEYBOARD_CHECKS_MAIN
  @main struct KeyboardInputChecksMain {
    static func main() async {
      exit(await KeyboardInputChecks.run())
    }
  }
#endif
