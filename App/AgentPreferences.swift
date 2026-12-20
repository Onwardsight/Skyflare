// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Combine
import Foundation

// Standalone behavior preference model (D05).
//
// - Persists to UserDefaults under its own key prefix ("skyflare.preferences.") so existing
//   keys (endpoint, model, enabled, provider, telemetry, vision) are never read or written.
// - init only reads: it never writes during loading, so existing user settings stay intact.
// - Missing, unknown or corrupted stored values fall back to the default in memory without
//   rewriting disk until the user changes a value.
// - Tests use an isolated temporary UserDefaults suite (see Tests/PreferencesChecks.swift).
// - Not wired into Control, HUD or Overlay. Codex decides where the values take effect.

/// Overall pace of agent operations.
enum OperationSpeed: String, CaseIterable, Codable, Identifiable, Sendable {
  case slow, normal, fast

  var id: String { rawValue }

  var title: String {
    switch self {
    case .slow: return "缓慢"
    case .normal: return "标准"
    case .fast: return "快速"
    }
  }

  var detail: String {
    switch self {
    case .slow: return "步骤之间停顿更久，便于观察每一步。"
    case .normal: return "默认节奏，在可读性与速度之间平衡。"
    case .fast: return "缩短步骤间隔，执行更快。"
    }
  }

  /// Suggested multiplier for inter-step and typing delays (slow 1.6, normal 1.0, fast 0.65).
  var delayMultiplier: Double {
    switch self {
    case .slow: return 1.6
    case .normal: return 1.0
    case .fast: return 0.65
    }
  }
}

/// Speed of the animated pointer.
enum PointerSpeed: String, CaseIterable, Codable, Identifiable, Sendable {
  case slow, normal, fast

  var id: String { rawValue }

  var title: String {
    switch self {
    case .slow: return "缓慢"
    case .normal: return "标准"
    case .fast: return "快速"
    }
  }

  var detail: String {
    switch self {
    case .slow: return "指针滑动更慢，轨迹更清晰。"
    case .normal: return "默认指针速度。"
    case .fast: return "指针更快抵达目标。"
    }
  }

  /// Suggested multiplier for pointer animation duration (slow 1.6, normal 1.0, fast 0.6).
  var durationMultiplier: Double {
    switch self {
    case .slow: return 1.6
    case .normal: return 1.0
    case .fast: return 0.6
    }
  }
}

/// Where the floating HUD appears by default on the active display.
enum HUDDefaultPosition: String, CaseIterable, Codable, Identifiable, Sendable {
  case topLeading, topCenter, topTrailing, bottomLeading, bottomCenter, bottomTrailing

  var id: String { rawValue }

  var title: String {
    switch self {
    case .topLeading: return "左上"
    case .topCenter: return "顶部居中"
    case .topTrailing: return "右上"
    case .bottomLeading: return "左下"
    case .bottomCenter: return "底部居中"
    case .bottomTrailing: return "右下"
    }
  }

  var isTop: Bool {
    switch self {
    case .topLeading, .topCenter, .topTrailing: return true
    case .bottomLeading, .bottomCenter, .bottomTrailing: return false
    }
  }

  var isLeading: Bool {
    switch self {
    case .topLeading, .bottomLeading: return true
    default: return false
    }
  }

  var isTrailing: Bool {
    switch self {
    case .topTrailing, .bottomTrailing: return true
    default: return false
    }
  }

  var isCenter: Bool {
    switch self {
    case .topCenter, .bottomCenter: return true
    default: return false
    }
  }
}

/// Complete snapshot of behavior preferences. Defaults describe the current 1.0 behavior
/// where one exists; new opt-in capabilities default to off.
struct AgentPreferencesValues: Equatable, Codable, Sendable {
  var operationSpeed: OperationSpeed = .normal
  var pointerAnimation: Bool = true
  var pointerSpeed: PointerSpeed = .normal
  var hudAutoCollapse: Bool = false
  var hudDefaultPosition: HUDDefaultPosition = .topCenter
  var completionNotice: Bool = true
  var voiceFeedback: Bool = false

  static let standard = AgentPreferencesValues()
}

/// Observable, UserDefaults-backed behavior preferences.
final class AgentPreferences: ObservableObject {
  /// Prefix isolating these keys from all pre-existing Skyflare preferences.
  static let defaultKeyPrefix = "skyflare.preferences."

  enum Key: String, CaseIterable {
    case operationSpeed, pointerAnimation, pointerSpeed, hudAutoCollapse, hudDefaultPosition
    case completionNotice, voiceFeedback
  }

  private let defaults: UserDefaults
  private let keyPrefix: String

  @Published var operationSpeed: OperationSpeed {
    didSet {
      guard oldValue != operationSpeed else { return }
      write(operationSpeed.rawValue, .operationSpeed)
    }
  }

  @Published var pointerAnimation: Bool {
    didSet {
      guard oldValue != pointerAnimation else { return }
      write(pointerAnimation, .pointerAnimation)
    }
  }

  @Published var pointerSpeed: PointerSpeed {
    didSet {
      guard oldValue != pointerSpeed else { return }
      write(pointerSpeed.rawValue, .pointerSpeed)
    }
  }

  @Published var hudAutoCollapse: Bool {
    didSet {
      guard oldValue != hudAutoCollapse else { return }
      write(hudAutoCollapse, .hudAutoCollapse)
    }
  }

  @Published var hudDefaultPosition: HUDDefaultPosition {
    didSet {
      guard oldValue != hudDefaultPosition else { return }
      write(hudDefaultPosition.rawValue, .hudDefaultPosition)
    }
  }

  @Published var completionNotice: Bool {
    didSet {
      guard oldValue != completionNotice else { return }
      write(completionNotice, .completionNotice)
    }
  }

  @Published var voiceFeedback: Bool {
    didSet {
      guard oldValue != voiceFeedback else { return }
      write(voiceFeedback, .voiceFeedback)
    }
  }

  /// Loads preferences from the given defaults domain. Never writes during initialization.
  init(defaults: UserDefaults = .standard, keyPrefix: String = AgentPreferences.defaultKeyPrefix) {
    self.defaults = defaults
    self.keyPrefix = keyPrefix
    let fallback = AgentPreferencesValues.standard
    operationSpeed = Self.string(defaults, keyPrefix, .operationSpeed)
      .flatMap(OperationSpeed.init(rawValue:)) ?? fallback.operationSpeed
    pointerAnimation = Self.bool(defaults, keyPrefix, .pointerAnimation) ?? fallback.pointerAnimation
    pointerSpeed = Self.string(defaults, keyPrefix, .pointerSpeed)
      .flatMap(PointerSpeed.init(rawValue:)) ?? fallback.pointerSpeed
    hudAutoCollapse = Self.bool(defaults, keyPrefix, .hudAutoCollapse) ?? fallback.hudAutoCollapse
    hudDefaultPosition = Self.string(defaults, keyPrefix, .hudDefaultPosition)
      .flatMap(HUDDefaultPosition.init(rawValue:)) ?? fallback.hudDefaultPosition
    completionNotice = Self.bool(defaults, keyPrefix, .completionNotice) ?? fallback.completionNotice
    voiceFeedback = Self.bool(defaults, keyPrefix, .voiceFeedback) ?? fallback.voiceFeedback
  }

  /// Snapshot of all values. Assigning applies and persists every changed field.
  var values: AgentPreferencesValues {
    get {
      AgentPreferencesValues(
        operationSpeed: operationSpeed, pointerAnimation: pointerAnimation,
        pointerSpeed: pointerSpeed, hudAutoCollapse: hudAutoCollapse,
        hudDefaultPosition: hudDefaultPosition, completionNotice: completionNotice,
        voiceFeedback: voiceFeedback)
    }
    set { apply(newValue) }
  }

  /// Restores every preference to its default and writes the defaults to storage.
  func resetToDefaults() {
    apply(.standard)
    let standard = AgentPreferencesValues.standard
    write(standard.operationSpeed.rawValue, .operationSpeed)
    write(standard.pointerAnimation, .pointerAnimation)
    write(standard.pointerSpeed.rawValue, .pointerSpeed)
    write(standard.hudAutoCollapse, .hudAutoCollapse)
    write(standard.hudDefaultPosition.rawValue, .hudDefaultPosition)
    write(standard.completionNotice, .completionNotice)
    write(standard.voiceFeedback, .voiceFeedback)
  }

  /// True when every in-memory value equals its default.
  var isDefault: Bool { values == .standard }

  /// Full storage key for a preference (exposed for tests and integration diagnostics).
  func storageKey(for key: Key) -> String { keyPrefix + key.rawValue }

  private func apply(_ next: AgentPreferencesValues) {
    operationSpeed = next.operationSpeed
    pointerAnimation = next.pointerAnimation
    pointerSpeed = next.pointerSpeed
    hudAutoCollapse = next.hudAutoCollapse
    hudDefaultPosition = next.hudDefaultPosition
    completionNotice = next.completionNotice
    voiceFeedback = next.voiceFeedback
  }

  private func write(_ value: Any, _ key: Key) {
    defaults.set(value, forKey: storageKey(for: key))
  }

  private static func string(_ defaults: UserDefaults, _ prefix: String, _ key: Key) -> String? {
    defaults.string(forKey: prefix + key.rawValue)
  }

  /// Reads only genuine booleans; strings or numbers of other types fall back to nil.
  private static func bool(_ defaults: UserDefaults, _ prefix: String, _ key: Key) -> Bool? {
    defaults.object(forKey: prefix + key.rawValue) as? Bool
  }
}
