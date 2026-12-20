// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Carbon.HIToolbox
import SwiftUI

// Standalone shortcut preference model and settings component (D07).
//
// - Customizes the activate (HUD summon), pause and resume shortcuts.
// - Detects conflicts: duplicates between actions, invalid chords (need command, control
//   or option) and the reserved emergency stop shortcut ⇧⌘Esc. The reserved shortcut is
//   rejected and never stored or overwritten.
// - Persists under its own prefix ("skyflare.shortcuts.") in UserDefaults; init only reads.
// - resetToDefaults restores the defaults.
// - This file never registers global hotkeys. Control.swift keeps owning
//   RegisterEventHotKey; Codex reads the model and re-registers hotkeys if desired.
// - Uses KeyboardKey / KeyboardModifiers from Core/KeyboardInput.swift.

/// A key plus modifiers. Persisted as a canonical string such as "control+space" or
/// "shift+command+escape" and displayed with macOS symbols (⌃Space, ⇧⌘Esc).
struct KeyCombination: Hashable, Sendable {
  let key: KeyboardKey
  let modifiers: KeyboardModifiers

  init(key: KeyboardKey, modifiers: KeyboardModifiers) {
    self.key = key
    self.modifiers = modifiers
  }

  /// Builds a combination from an NSEvent key code and modifier flags (shortcut recorder).
  init?(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) {
    guard let key = KeyboardKey(keyCode: CGKeyCode(keyCode)) else { return nil }
    self.init(key: key, modifiers: KeyboardModifiers(nsFlags: modifierFlags))
  }

  /// A global shortcut needs at least one of command, control or option. Shift alone or
  /// no modifier would steal ordinary typing.
  var isValid: Bool {
    !modifiers.intersection([.command, .control, .option]).isEmpty
  }

  /// Canonical persistence string, for example "control+space".
  var canonicalString: String {
    (modifiers.canonicalNames + [key.rawValue]).joined(separator: "+")
  }

  /// Parses canonicalString. Modifier order is free; unknown names and duplicate
  /// modifiers are rejected.
  init?(canonicalString: String) {
    let parts = canonicalString.split(separator: "+", omittingEmptySubsequences: false).map(
      String.init)
    guard let keyName = parts.last, let key = KeyboardKey(rawValue: keyName) else { return nil }
    var modifiers = KeyboardModifiers()
    for part in parts.dropLast() {
      guard let modifier = KeyboardModifiers(canonicalName: part),
        !modifiers.contains(modifier)
      else { return nil }
      modifiers.insert(modifier)
    }
    self.init(key: key, modifiers: modifiers)
  }

  /// macOS-style display string, for example "⌃Space" or "⇧⌘Esc".
  var displayString: String { modifiers.symbols + key.displayName }

  /// Carbon modifier mask for RegisterEventHotKey. Only exposed for the host; this model
  /// never registers hotkeys itself.
  var carbonModifiers: UInt32 {
    var mask: UInt32 = 0
    if modifiers.contains(.command) { mask |= UInt32(cmdKey) }
    if modifiers.contains(.shift) { mask |= UInt32(shiftKey) }
    if modifiers.contains(.option) { mask |= UInt32(optionKey) }
    if modifiers.contains(.control) { mask |= UInt32(controlKey) }
    return mask
  }

  /// Carbon virtual key code for RegisterEventHotKey.
  var carbonKeyCode: UInt32 { UInt32(key.keyCode) }
}

/// Actions whose global shortcuts can be customized.
enum ShortcutAction: String, CaseIterable, Codable, Identifiable, Sendable {
  case activate, pause, resume

  var id: String { rawValue }

  var title: String {
    switch self {
    case .activate: return "唤起悬浮栏"
    case .pause: return "暂停任务"
    case .resume: return "继续任务"
    }
  }

  var detail: String {
    switch self {
    case .activate: return "显示或隐藏悬浮输入条"
    case .pause: return "暂停正在执行的任务"
    case .resume: return "继续已暂停的任务"
    }
  }

  /// Default shortcuts. Activate keeps today's ⌃Space HUD toggle; pause and resume are
  /// new actions with free combinations (⌥⌘P / ⌥⌘R).
  var defaultShortcut: KeyCombination {
    switch self {
    case .activate: return KeyCombination(key: .space, modifiers: [.control])
    case .pause: return KeyCombination(key: .p, modifiers: [.option, .command])
    case .resume: return KeyCombination(key: .r, modifiers: [.option, .command])
    }
  }
}

/// Why a candidate shortcut cannot be assigned.
enum ShortcutConflict: Equatable, Sendable {
  case reservedEmergencyStop
  case insufficientModifiers
  case duplicate(ShortcutAction)

  var message: String {
    switch self {
    case .reservedEmergencyStop:
      return "⇧⌘Esc 是紧急停止的保留快捷键，不可覆盖"
    case .insufficientModifiers:
      return "快捷键至少需要包含 ⌘、⌃ 或 ⌥ 之一"
    case .duplicate(let action):
      return "与「\(action.title)」的快捷键冲突"
    }
  }
}

/// Observable, UserDefaults-backed shortcut preferences. Never registers global hotkeys.
final class ShortcutPreferences: ObservableObject {
  static let defaultKeyPrefix = "skyflare.shortcuts."
  /// Emergency stop (⇧⌘Esc), owned by Control/InputArbiter. Reserved and never assignable.
  static let reservedEmergencyStop = KeyCombination(key: .escape, modifiers: [.command, .shift])

  private let defaults: UserDefaults
  private let keyPrefix: String

  @Published private(set) var shortcuts: [ShortcutAction: KeyCombination]

  /// Loads persisted shortcuts. Missing, malformed, reserved, invalid or conflicting
  /// stored values fall back to defaults; an inconsistent set resets all actions to their
  /// defaults in memory only. Nothing is written during loading.
  init(defaults: UserDefaults = .standard, keyPrefix: String = ShortcutPreferences.defaultKeyPrefix)
  {
    self.defaults = defaults
    self.keyPrefix = keyPrefix
    var loaded: [ShortcutAction: KeyCombination] = [:]
    var consistent = true
    for action in ShortcutAction.allCases {
      let raw = defaults.string(forKey: keyPrefix + action.rawValue)
      if let raw, let candidate = KeyCombination(canonicalString: raw),
        Self.conflict(for: candidate, action: action, among: loaded) == nil
      {
        loaded[action] = candidate
        continue
      }
      let fallback = action.defaultShortcut
      if Self.conflict(for: fallback, action: action, among: loaded) == nil {
        loaded[action] = fallback
      } else {
        consistent = false
        break
      }
    }
    if !consistent || loaded.count != ShortcutAction.allCases.count {
      loaded = [:]
      for action in ShortcutAction.allCases {
        loaded[action] = action.defaultShortcut
      }
    }
    self.shortcuts = loaded
  }

  /// Current shortcut for an action (defaults are always present after init).
  func shortcut(for action: ShortcutAction) -> KeyCombination {
    shortcuts[action] ?? action.defaultShortcut
  }

  /// Checks whether a candidate can be assigned to action. Passing nil for action checks
  /// against every action.
  func conflict(for combination: KeyCombination, action: ShortcutAction? = nil)
    -> ShortcutConflict?
  {
    Self.conflict(for: combination, action: action, among: shortcuts)
  }

  /// Assigns a shortcut when it is valid and conflict-free. Returns the conflict and leaves
  /// preferences untouched otherwise. Accepted values are persisted immediately.
  @discardableResult
  func set(_ combination: KeyCombination, for action: ShortcutAction) -> ShortcutConflict? {
    if let conflict = conflict(for: combination, action: action) { return conflict }
    guard shortcuts[action] != combination else { return nil }
    shortcuts[action] = combination
    defaults.set(combination.canonicalString, forKey: storageKey(for: action))
    return nil
  }

  /// Restores all shortcuts to their defaults and persists them.
  func resetToDefaults() {
    var next: [ShortcutAction: KeyCombination] = [:]
    for action in ShortcutAction.allCases {
      let combination = action.defaultShortcut
      next[action] = combination
      defaults.set(combination.canonicalString, forKey: storageKey(for: action))
    }
    shortcuts = next
  }

  /// True when every shortcut equals its default.
  var isDefault: Bool {
    ShortcutAction.allCases.allSatisfy { shortcut(for: $0) == $0.defaultShortcut }
  }

  /// Full UserDefaults key for an action (exposed for tests and integration diagnostics).
  func storageKey(for action: ShortcutAction) -> String { keyPrefix + action.rawValue }

  /// Conflict rule shared by loading, validation and assignment.
  static func conflict(
    for combination: KeyCombination, action: ShortcutAction?,
    among shortcuts: [ShortcutAction: KeyCombination]
  ) -> ShortcutConflict? {
    if combination == reservedEmergencyStop { return .reservedEmergencyStop }
    guard combination.isValid else { return .insufficientModifiers }
    if let duplicate = ShortcutAction.allCases.first(where: {
      $0 != action && shortcuts[$0] == combination
    }) {
      return .duplicate(duplicate)
    }
    return nil
  }
}

/// Standalone SwiftUI settings component for the shortcut preferences.
/// Same grouped Form language as SettingsViews.swift; supports light and dark mode.
///
/// Usage:
///   ShortcutSettingsView(preferences: ShortcutPreferences())
struct ShortcutSettingsView: View {
  @ObservedObject var preferences: ShortcutPreferences
  @State private var recording: ShortcutAction?
  @State private var status = ""
  @State private var statusIsError = false

  var body: some View {
    Form {
      Section("全局快捷键") {
        ForEach(ShortcutAction.allCases) { action in
          ShortcutPreferenceRow(
            action: action,
            combination: preferences.shortcut(for: action),
            isRecording: recording == action,
            beginRecording: {
              status = ""
              statusIsError = false
              recording = action
            },
            cancelRecording: {
              if recording == action { recording = nil }
            },
            capture: { combination in
              if let conflict = preferences.set(combination, for: action) {
                status = "\(action.title)：\(conflict.message)"
                statusIsError = true
              } else {
                status = "「\(action.title)」已设为 \(combination.displayString)"
                statusIsError = false
              }
              recording = nil
            })
        }
        if !status.isEmpty {
          Text(status)
            .font(.caption)
            .foregroundStyle(statusIsError ? Color.red : Color.secondary)
        }
      }
      Section {
        Button("恢复默认快捷键") {
          recording = nil
          preferences.resetToDefaults()
          status = "已恢复默认快捷键"
          statusIsError = false
        }
        Text(
          "紧急停止快捷键固定为 \(ShortcutPreferences.reservedEmergencyStop.displayString)，不可覆盖。此处只保存偏好，全局快捷键由主程序统一注册。"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
  }
}

private struct ShortcutPreferenceRow: View {
  let action: ShortcutAction
  let combination: KeyCombination
  let isRecording: Bool
  let beginRecording: () -> Void
  let cancelRecording: () -> Void
  let capture: (KeyCombination) -> Void

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(action.title).fontWeight(.medium)
        Text(action.detail).font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 12)
      if isRecording {
        ShortcutRecorderView(onCapture: capture, onCancel: cancelRecording)
          .frame(width: 140, height: 26)
      } else {
        Text(combination.displayString)
          .font(.callout.weight(.semibold))
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          .help("当前快捷键")
        Button("更改") { beginRecording() }
          .accessibilityLabel("更改\(action.title)快捷键")
      }
    }
    .padding(.vertical, 2)
  }
}

/// Bridges the local key-capture NSView into SwiftUI. It only listens while it is the
/// window's first responder and never installs a global event monitor.
struct ShortcutRecorderView: NSViewRepresentable {
  let onCapture: (KeyCombination) -> Void
  let onCancel: () -> Void

  func makeNSView(context: Context) -> ShortcutCaptureNSView {
    let view = ShortcutCaptureNSView()
    view.onCapture = onCapture
    view.onCancel = onCancel
    return view
  }

  func updateNSView(_ nsView: ShortcutCaptureNSView, context: Context) {
    nsView.onCapture = onCapture
    nsView.onCancel = onCancel
    DispatchQueue.main.async {
      nsView.focus()
    }
  }
}

/// Focusable field that records a key combination from local keyDown / flagsChanged events.
/// Escape without modifiers cancels recording; modifier+Escape is captured as a shortcut.
final class ShortcutCaptureNSView: NSView {
  var onCapture: ((KeyCombination) -> Void)?
  var onCancel: (() -> Void)?
  /// Beep for unsupported keys; replaceable so tests stay silent.
  var beep: () -> Void = { NSSound.beep() }
  private let prompt = NSTextField(labelWithString: "按下快捷键…")

  /// Current prompt text (for accessibility checks and tests).
  var promptText: String { prompt.stringValue }

  override var acceptsFirstResponder: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerCurve = .continuous
    layer?.cornerRadius = 6
    layer?.borderWidth = 1
    prompt.font = .systemFont(ofSize: 12, weight: .medium)
    prompt.alignment = .center
    prompt.lineBreakMode = .byTruncatingTail
    addSubview(prompt)
    updateAppearance()
  }

  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    prompt.frame = CGRect(
      x: 6, y: max(0, (bounds.height - 16) / 2), width: max(0, bounds.width - 12), height: 16)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateAppearance()
  }

  private func updateAppearance() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.borderColor = NSColor.controlAccentColor.cgColor
      layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.65).cgColor
    }
    prompt.textColor = .secondaryLabelColor
  }

  /// Makes this view first responder so local key events reach keyDown(with:).
  func focus() {
    window?.makeFirstResponder(self)
  }

  override func keyDown(with event: NSEvent) {
    let modifiers = KeyboardModifiers(nsFlags: event.modifierFlags)
    if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
      resetPrompt()
      onCancel?()
      return
    }
    guard let combination = KeyCombination(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
    else {
      beep()
      return
    }
    resetPrompt()
    onCapture?(combination)
  }

  override func flagsChanged(with event: NSEvent) {
    let modifiers = KeyboardModifiers(nsFlags: event.modifierFlags)
    prompt.stringValue = modifiers.isEmpty ? "按下快捷键…" : modifiers.symbols + "…"
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }
    keyDown(with: event)
    return true
  }

  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { resetPrompt() }
    return accepted
  }

  override func resignFirstResponder() -> Bool {
    resetPrompt()
    return super.resignFirstResponder()
  }

  private func resetPrompt() {
    prompt.stringValue = "按下快捷键…"
  }
}
