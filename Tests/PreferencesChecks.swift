// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Carbon.HIToolbox
import Combine
import SwiftUI

// D08 offline checks for App/AgentPreferences.swift, App/BehaviorSettingsView.swift and
// App/ShortcutPreferences.swift.
// Every persistence test uses a unique temporary UserDefaults suite that is removed at the
// end; the user's real defaults domain is never read or written. Key capture is exercised
// by calling the view method directly with constructed NSEvents, never by posting events.
//
// Standalone run:
//   swiftc -DPREFERENCES_CHECKS_MAIN Core/InputArbiter.swift Core/KeyboardInput.swift \\
//     App/AgentPreferences.swift App/BehaviorSettingsView.swift App/ShortcutPreferences.swift \\
//     Tests/PreferencesChecks.swift -o /tmp/sf-preferences-checks && /tmp/sf-preferences-checks

final class TemporaryDefaultsSuite {
  let name: String
  let defaults: UserDefaults

  init(_ label: String) {
    name = "skyflare.tests.\(label).\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
  }

  func cleanUp() {
    defaults.removePersistentDomain(forName: name)
    // cfprefsd may leave an empty plist behind; remove only this test suite's own file.
    let plist = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Preferences/\(name).plist")
    try? FileManager.default.removeItem(at: plist)
  }
}

enum PreferencesChecks {
  static let agentPrefix = AgentPreferences.defaultKeyPrefix
  static let shortcutPrefix = ShortcutPreferences.defaultKeyPrefix

  static func run() -> Int32 {
    var count = 0
    var failures: [String] = []
    var suites: [TemporaryDefaultsSuite] = []

    func suite(_ label: String) -> TemporaryDefaultsSuite {
      let created = TemporaryDefaultsSuite(label)
      suites.append(created)
      return created
    }

    func check(_ condition: Bool, _ name: String) {
      count += 1
      if !condition {
        failures.append(name)
        print("  FAIL [preferences] \(name)")
      }
    }

    func storedBool(_ defaults: UserDefaults, _ key: String) -> Bool? {
      defaults.object(forKey: key) as? Bool
    }

    // ======================= AgentPreferences =======================

    check(agentPrefix == "skyflare.preferences.", "agent preference prefix is namespaced")
    check(shortcutPrefix == "skyflare.shortcuts.", "shortcut preference prefix is namespaced")
    check(
      Set(AgentPreferences.Key.allCases.map(\.rawValue)).count == 7,
      "seven distinct agent preference keys")

    let suiteA = suite("agent-primary")
    let defaultsA = suiteA.defaults
    let preferences = AgentPreferences(defaults: defaultsA)

    check(preferences.values == .standard, "fresh store yields standard value snapshot")
    check(
      preferences.operationSpeed == .normal && preferences.pointerAnimation
        && preferences.pointerSpeed == .normal && preferences.hudAutoCollapse == false
        && preferences.hudDefaultPosition == .topCenter && preferences.completionNotice
        && preferences.voiceFeedback == false,
      "default values match the documented defaults")
    check(preferences.isDefault, "fresh preferences report isDefault")
    let keysAfterInit = defaultsA.dictionaryRepresentation().keys.filter {
      $0.hasPrefix(agentPrefix)
    }
    check(keysAfterInit.isEmpty, "initializing AgentPreferences writes nothing to defaults")

    // Enum metadata and multipliers.
    check(
      OperationSpeed.allCases == [.slow, .normal, .fast]
        && OperationSpeed.allCases.map(\.title) == ["缓慢", "标准", "快速"],
      "operation speed cases and titles")
    check(
      OperationSpeed.slow.delayMultiplier == 1.6 && OperationSpeed.normal.delayMultiplier == 1.0
        && OperationSpeed.fast.delayMultiplier == 0.65,
      "operation speed delay multipliers")
    check(
      PointerSpeed.allCases == [.slow, .normal, .fast]
        && PointerSpeed.allCases.map(\.title) == ["缓慢", "标准", "快速"],
      "pointer speed cases and titles")
    check(
      PointerSpeed.slow.durationMultiplier == 1.6 && PointerSpeed.normal.durationMultiplier == 1.0
        && PointerSpeed.fast.durationMultiplier == 0.6,
      "pointer speed duration multipliers")
    check(HUDDefaultPosition.allCases.count == 6, "six HUD default positions")
    check(
      HUDDefaultPosition.topCenter.title == "顶部居中" && HUDDefaultPosition.bottomLeading.title == "左下"
        && HUDDefaultPosition.topTrailing.title == "右上" && HUDDefaultPosition.bottomCenter.title == "底部居中",
      "HUD position titles")
    let positionFlagsOK = HUDDefaultPosition.allCases.allSatisfy { position in
      let vertical = (position.isTop ? 1 : 0) + (position.isTop ? 0 : 1)
      let horizontal = (position.isLeading ? 1 : 0) + (position.isCenter ? 1 : 0)
        + (position.isTrailing ? 1 : 0)
      let expectedTop = position.rawValue.hasPrefix("top")
      let expectedLeading = position.rawValue.hasSuffix("Leading")
      let expectedCenter = position.rawValue.hasSuffix("Center")
      let expectedTrailing = position.rawValue.hasSuffix("Trailing")
      return vertical >= 1 && horizontal == 1 && position.isTop == expectedTop
        && position.isLeading == expectedLeading && position.isCenter == expectedCenter
        && position.isTrailing == expectedTrailing
    }
    check(positionFlagsOK, "HUD position direction flags are consistent")

    let encodedValues = try? JSONEncoder().encode(AgentPreferencesValues.standard)
    let decodedValues = encodedValues.flatMap { try? JSONDecoder().decode(AgentPreferencesValues.self, from: $0) }
    check(decodedValues == .standard, "AgentPreferencesValues round trips through Codable")

    // Mutation and persistence.
    preferences.operationSpeed = .fast
    preferences.pointerAnimation = false
    preferences.pointerSpeed = .slow
    preferences.hudAutoCollapse = true
    preferences.hudDefaultPosition = .bottomTrailing
    preferences.completionNotice = false
    preferences.voiceFeedback = true
    let changed = AgentPreferencesValues(
      operationSpeed: .fast, pointerAnimation: false, pointerSpeed: .slow, hudAutoCollapse: true,
      hudDefaultPosition: .bottomTrailing, completionNotice: false, voiceFeedback: true)
    check(preferences.values == changed, "mutating properties updates the value snapshot")
    check(!preferences.isDefault, "modified preferences are not default")
    check(
      defaultsA.string(forKey: agentPrefix + "operationSpeed") == "fast"
        && storedBool(defaultsA, agentPrefix + "pointerAnimation") == false
        && defaultsA.string(forKey: agentPrefix + "pointerSpeed") == "slow"
        && storedBool(defaultsA, agentPrefix + "hudAutoCollapse") == true
        && defaultsA.string(forKey: agentPrefix + "hudDefaultPosition") == "bottomTrailing"
        && storedBool(defaultsA, agentPrefix + "completionNotice") == false
        && storedBool(defaultsA, agentPrefix + "voiceFeedback") == true,
      "every changed property is persisted immediately under its namespaced key")

    let storedKeys = AgentPreferences.Key.allCases.map { preferences.storageKey(for: $0) }
    check(
      storedKeys.allSatisfy { $0.hasPrefix(agentPrefix) } && Set(storedKeys).count == 7
        && storedKeys.contains(agentPrefix + "voiceFeedback"),
      "storage keys are prefixed and unique")
    let reloadedAgent = AgentPreferences(defaults: defaultsA)
    check(reloadedAgent.values == changed, "a new instance reloads all persisted preferences")
    check(
      !defaultsA.dictionaryRepresentation().keys.contains("endpoint")
        && !defaultsA.dictionaryRepresentation().keys.contains("model"),
      "preference writes stay inside the namespaced keys")

    // Published change notification.
    var emissions = 0
    let cancellation = preferences.objectWillChange.sink { _ in emissions += 1 }
    preferences.operationSpeed = .normal
    cancellation.cancel()
    check(emissions >= 1, "changing a preference publishes objectWillChange")
    check(preferences.operationSpeed == .normal, "single property assignment takes effect")
    check(
      defaultsA.string(forKey: agentPrefix + "operationSpeed") == "normal",
      "single property assignment persists")

    // Snapshot setter.
    preferences.values = .standard
    check(preferences.isDefault && reloadedAgent.isDefault == false, "assigning the snapshot applies all fields")
    parametersCheck: do {
      let custom = AgentPreferencesValues(
        operationSpeed: .slow, pointerAnimation: false, pointerSpeed: .fast, hudAutoCollapse: true,
        hudDefaultPosition: .topLeading, completionNotice: false, voiceFeedback: true)
      preferences.values = custom
      let reloadedCustom = AgentPreferences(defaults: defaultsA)
      check(reloadedCustom.values == custom, "snapshot assignment persists all seven fields")
      check(preferences.hudDefaultPosition == .topLeading && preferences.pointerSpeed == .fast, "snapshot assignment updates properties")
    }

    // Reset to defaults.
    preferences.resetToDefaults()
    check(preferences.values == .standard && preferences.isDefault, "resetToDefaults restores defaults in memory")
    check(
      defaultsA.string(forKey: agentPrefix + "operationSpeed") == "normal"
        && storedBool(defaultsA, agentPrefix + "pointerAnimation") == true
        && defaultsA.string(forKey: agentPrefix + "pointerSpeed") == "normal"
        && storedBool(defaultsA, agentPrefix + "hudAutoCollapse") == false
        && defaultsA.string(forKey: agentPrefix + "hudDefaultPosition") == "topCenter"
        && storedBool(defaultsA, agentPrefix + "completionNotice") == true
        && storedBool(defaultsA, agentPrefix + "voiceFeedback") == false,
      "resetToDefaults writes every default to storage")
    check(AgentPreferences(defaults: defaultsA).isDefault, "defaults persist after reset")

    // Existing keys protection.
    let suiteB = suite("agent-existing")
    let defaultsB = suiteB.defaults
    defaultsB.set("https://api.example.com/v1", forKey: "endpoint")
    defaultsB.set("deepseek-flash", forKey: "model")
    defaultsB.set(true, forKey: "enabled")
    defaultsB.set("deepseek", forKey: "provider")
    defaultsB.set(true, forKey: "telemetry")
    defaultsB.set(true, forKey: "vision")
    let guarded = AgentPreferences(defaults: defaultsB)
    guarded.operationSpeed = .fast
    guarded.voiceFeedback = true
    guarded.hudDefaultPosition = .bottomCenter
    guarded.resetToDefaults()
    check(
      defaultsB.string(forKey: "endpoint") == "https://api.example.com/v1"
        && defaultsB.string(forKey: "model") == "deepseek-flash"
        && defaultsB.bool(forKey: "enabled") && defaultsB.string(forKey: "provider") == "deepseek"
        && defaultsB.bool(forKey: "telemetry") && defaultsB.bool(forKey: "vision"),
      "existing settings keys are untouched by load, change and reset")
    check(
      Set(["endpoint", "model", "enabled", "provider", "telemetry", "vision"])
        .isDisjoint(with: Set(AgentPreferences.Key.allCases.map { agentPrefix + $0.rawValue })),
      "preference keys cannot collide with existing settings keys")

    // Corrupted stored values.
    let suiteC = suite("agent-corrupted")
    let defaultsC = suiteC.defaults
    defaultsC.set("warp", forKey: agentPrefix + "operationSpeed")
    defaultsC.set("YES", forKey: agentPrefix + "pointerAnimation")
    defaultsC.set(["fast"], forKey: agentPrefix + "pointerSpeed")
    defaultsC.set("nowhere", forKey: agentPrefix + "hudDefaultPosition")
    defaultsC.set("true", forKey: agentPrefix + "completionNotice")
    defaultsC.set("1", forKey: agentPrefix + "voiceFeedback")
    let corrupted = AgentPreferences(defaults: defaultsC)
    check(corrupted.values == .standard, "corrupted persisted values fall back to defaults in memory")
    check(
      defaultsC.string(forKey: agentPrefix + "operationSpeed") == "warp"
        && defaultsC.string(forKey: agentPrefix + "pointerAnimation") == "YES",
      "loading corrupted values does not rewrite storage")
    corrupted.resetToDefaults()
    check(
      defaultsC.string(forKey: agentPrefix + "operationSpeed") == "normal"
        && storedBool(defaultsC, agentPrefix + "pointerAnimation") == true
        && defaultsC.string(forKey: agentPrefix + "pointerSpeed") == "normal"
        && defaultsC.string(forKey: agentPrefix + "hudDefaultPosition") == "topCenter"
        && storedBool(defaultsC, agentPrefix + "completionNotice") == true
        && storedBool(defaultsC, agentPrefix + "voiceFeedback") == false,
      "resetToDefaults cleans corrupted stored values")

    // Custom key prefixes stay isolated.
    let suiteD = suite("agent-prefix")
    let defaultsD = suiteD.defaults
    let alpha = AgentPreferences(defaults: defaultsD, keyPrefix: "alpha.")
    let beta = AgentPreferences(defaults: defaultsD, keyPrefix: "beta.")
    alpha.operationSpeed = .slow
    beta.voiceFeedback = true
    check(
      alpha.operationSpeed == .slow && beta.operationSpeed == .normal
        && beta.voiceFeedback && alpha.voiceFeedback == false,
      "instances with different key prefixes do not affect each other")
    check(
      defaultsD.string(forKey: "alpha.operationSpeed") == "slow"
        && defaultsD.string(forKey: "beta.operationSpeed") == nil
        && storedBool(defaultsD, "beta.voiceFeedback") == true,
      "custom key prefixes are written independently")

    // ======================= ShortcutPreferences =======================

    check(ShortcutPreferences.reservedEmergencyStop.displayString == "⇧⌘Esc", "reserved emergency shortcut displays as ⇧⌘Esc")
    check(
      ShortcutPreferences.reservedEmergencyStop == KeyCombination(key: .escape, modifiers: [.command, .shift])
        && ShortcutPreferences.reservedEmergencyStop.isValid,
      "reserved emergency shortcut constant is ⇧⌘Esc")

    let suiteS = suite("shortcuts-primary")
    let shortcutDefaults = suiteS.defaults
    let shortcuts = ShortcutPreferences(defaults: shortcutDefaults)
    check(shortcuts.isDefault, "fresh shortcut preferences report default")
    check(
      shortcuts.shortcut(for: .activate) == KeyCombination(key: .space, modifiers: [.control])
        && shortcuts.shortcut(for: .pause) == KeyCombination(key: .p, modifiers: [.option, .command])
        && shortcuts.shortcut(for: .resume) == KeyCombination(key: .r, modifiers: [.option, .command]),
      "default shortcuts are ⌃Space, ⌥⌘P and ⌥⌘R")
    check(
      shortcuts.shortcut(for: .activate).displayString == "⌃Space"
        && shortcuts.shortcut(for: .pause).displayString == "⌥⌘P"
        && shortcuts.shortcut(for: .resume).displayString == "⌥⌘R",
      "default shortcut display strings")
    check(
      shortcuts.shortcut(for: .activate).canonicalString == "control+space"
        && shortcuts.shortcut(for: .pause).canonicalString == "option+command+p"
        && shortcuts.shortcut(for: .resume).canonicalString == "option+command+r"
        && ShortcutPreferences.reservedEmergencyStop.canonicalString == "shift+command+escape",
      "shortcut canonical persistence strings")
    check(
      shortcuts.shortcut(for: .activate).isValid && shortcuts.shortcut(for: .pause).isValid
        && shortcuts.shortcut(for: .resume).isValid && shortcuts.isDefault,
      "default shortcuts are valid")
    check(
      shortcuts.shortcut(for: .activate) != shortcuts.shortcut(for: .pause)
        && shortcuts.shortcut(for: .pause) != shortcuts.shortcut(for: .resume),
      "default shortcuts are distinct")
    let shortcutKeysAfterInit = shortcutDefaults.dictionaryRepresentation().keys.filter {
      $0.hasPrefix(shortcutPrefix)
    }
    check(shortcutKeysAfterInit.isEmpty, "initializing ShortcutPreferences writes nothing")

    // Reserved emergency stop must never be assignable.
    let reserved = ShortcutPreferences.reservedEmergencyStop
    for action in ShortcutAction.allCases {
      let result = shortcuts.set(reserved, for: action)
      check(result == .reservedEmergencyStop, "reserved emergency stop rejected for \(action.rawValue)")
    }
    check(shortcuts.isDefault, "reserved shortcut attempts leave preferences untouched")
    check(shortcuts.conflict(for: reserved) == .reservedEmergencyStop, "reserved shortcut is reported by conflict(for:)")
    check(
      shortcutDefaults.dictionaryRepresentation().keys.allSatisfy {
        !shortcutPrefix.hasPrefix($0) || shortcutDefaults.string(forKey: $0) != reserved.canonicalString
      },
      "reserved shortcut is never persisted")

    // Invalid chords.
    let noModifiers = KeyCombination(key: .space, modifiers: [])
    let shiftOnly = KeyCombination(key: .escape, modifiers: [.shift])
    check(!noModifiers.isValid && !shiftOnly.isValid, "chords without command, control or option are invalid")
    check(
      KeyCombination(key: .a, modifiers: [.option]).isValid
        && KeyCombination(key: .a, modifiers: [.control]).isValid
        && KeyCombination(key: .a, modifiers: [.command]).isValid
        && KeyCombination(key: .a, modifiers: [.option, .shift]).isValid,
      "chords containing command, control or option are valid")
    check(
      shortcuts.set(noModifiers, for: .activate) == .insufficientModifiers
        && shortcuts.set(shiftOnly, for: .pause) == .insufficientModifiers,
      "invalid chords are rejected with insufficientModifiers")
    check(shortcuts.isDefault, "invalid chord attempts leave preferences untouched")

    // Duplicate detection.
    check(
      shortcuts.set(shortcuts.shortcut(for: .activate), for: .pause) == .duplicate(.activate),
      "assigning activate shortcut to pause reports duplicate activate")
    check(
      shortcuts.set(shortcuts.shortcut(for: .pause), for: .resume) == .duplicate(.pause),
      "assigning pause shortcut to resume reports duplicate pause")
    check(
      shortcuts.set(shortcuts.shortcut(for: .resume), for: .activate) == .duplicate(.resume),
      "assigning resume shortcut to activate reports duplicate resume")
    check(
      shortcuts.conflict(for: shortcuts.shortcut(for: .pause), action: nil) == .duplicate(.pause),
      "conflict check without action scans all actions")
    check(
      shortcuts.conflict(for: shortcuts.shortcut(for: .pause), action: .pause) == nil,
      "conflict check excludes the action being reassigned")
    check(
      shortcuts.set(shortcuts.shortcut(for: .pause), for: .pause) == nil && shortcuts.isDefault,
      "reassigning an action its current shortcut succeeds without change")
    check(
      shortcuts.conflict(for: noModifiers) == .insufficientModifiers
        && shortcuts.conflict(for: reserved) == .reservedEmergencyStop,
      "conflict(for:) reports reserved before other checks")

    // Conflict messages are user-facing.
    check(
      ShortcutConflict.reservedEmergencyStop.message.contains("紧急停止")
        && ShortcutConflict.insufficientModifiers.message.contains("⌘")
        && ShortcutConflict.duplicate(.pause).message.contains("暂停任务"),
      "shortcut conflict messages are descriptive")

    // Valid custom assignment and persistence.
    let customActivate = KeyCombination(key: .h, modifiers: [.option, .command])
    check(shortcuts.set(customActivate, for: .activate) == nil, "valid custom shortcut is accepted")
    check(shortcuts.shortcut(for: .activate) == customActivate, "custom shortcut is applied")
    check(
      shortcutDefaults.string(forKey: shortcutPrefix + "activate") == "option+command+h",
      "custom shortcut is persisted canonically")
    check(
      shortcuts.conflict(for: customActivate) == .duplicate(.activate)
        && shortcuts.conflict(for: customActivate, action: .activate) == nil,
      "custom shortcut now conflicts with other actions only")
    check(
      shortcuts.shortcut(for: .pause) == ShortcutAction.pause.defaultShortcut
        && shortcuts.shortcut(for: .resume) == ShortcutAction.resume.defaultShortcut,
      "other shortcuts stay unchanged after a custom assignment")
    let reloadedShortcuts = ShortcutPreferences(defaults: shortcutDefaults)
    check(
      reloadedShortcuts.shortcut(for: .activate) == customActivate
        && reloadedShortcuts.shortcut(for: .pause) == ShortcutAction.pause.defaultShortcut
        && reloadedShortcuts.shortcut(for: .resume) == ShortcutAction.resume.defaultShortcut,
      "custom shortcut survives reloading from defaults")
    check(!reloadedShortcuts.isDefault, "customised shortcut set is not default")

    // Modify all shortcuts, reload, then reset.
    let customPause = KeyCombination(key: .p, modifiers: [.control, .option])
    let customResume = KeyCombination(key: .r, modifiers: [.command])
    check(
      shortcuts.set(customPause, for: .pause) == nil && shortcuts.set(customResume, for: .resume) == nil,
      "all three shortcuts can be customised")
    let reloadedAll = ShortcutPreferences(defaults: shortcutDefaults)
    check(
      reloadedAll.shortcut(for: .activate) == customActivate
        && reloadedAll.shortcut(for: .pause) == customPause
        && reloadedAll.shortcut(for: .resume) == customResume,
      "all three custom shortcuts survive reloading")
    check(
      shortcutDefaults.string(forKey: shortcutPrefix + "pause") == "control+option+p"
        && shortcutDefaults.string(forKey: shortcutPrefix + "resume") == "command+r",
      "custom pause and resume shortcuts persist canonically")

    // Published change notification.
    var shortcutEmissions = 0
    let shortcutCancellation = shortcuts.objectWillChange.sink { _ in shortcutEmissions += 1 }
    shortcuts.resetToDefaults()
    shortcutCancellation.cancel()
    check(shortcutEmissions >= 1, "changing shortcuts publishes objectWillChange")
    check(shortcuts.isDefault, "resetToDefaults restores shortcut defaults in memory")
    check(
      shortcutDefaults.string(forKey: shortcutPrefix + "activate") == "control+space"
        && shortcutDefaults.string(forKey: shortcutPrefix + "pause") == "option+command+p"
        && shortcutDefaults.string(forKey: shortcutPrefix + "resume") == "option+command+r",
      "resetToDefaults writes default shortcuts to storage")
    check(ShortcutPreferences(defaults: shortcutDefaults).isDefault, "reset defaults survive reloading")

    // Corrupted stored values: per-action fallback without rewriting disk.
    let suiteS2 = suite("shortcuts-corrupted")
    let corruptedShortcutDefaults = suiteS2.defaults
    corruptedShortcutDefaults.set("control+banana", forKey: shortcutPrefix + "activate")
    corruptedShortcutDefaults.set("shift+escape", forKey: shortcutPrefix + "pause")
    corruptedShortcutDefaults.set("shift+command+escape", forKey: shortcutPrefix + "resume")
    let corruptedShortcuts = ShortcutPreferences(defaults: corruptedShortcutDefaults)
    check(corruptedShortcuts.isDefault, "malformed, invalid and reserved stored shortcuts fall back to defaults")
    check(
      corruptedShortcutDefaults.string(forKey: shortcutPrefix + "activate") == "control+banana"
        && corruptedShortcutDefaults.string(forKey: shortcutPrefix + "pause") == "shift+escape"
        && corruptedShortcutDefaults.string(forKey: shortcutPrefix + "resume") == "shift+command+escape",
      "loading corrupted shortcuts does not rewrite storage")
    corruptedShortcuts.resetToDefaults()
    check(
      corruptedShortcutDefaults.string(forKey: shortcutPrefix + "activate") == "control+space"
        && corruptedShortcutDefaults.string(forKey: shortcutPrefix + "pause") == "option+command+p"
        && corruptedShortcutDefaults.string(forKey: shortcutPrefix + "resume") == "option+command+r",
      "resetting shortcuts overwrites corrupted stored values")

    // Valid stored value is kept while the malformed sibling falls back.
    let suiteS3 = suite("shortcuts-partial")
    let partialDefaults = suiteS3.defaults
    partialDefaults.set("option+command+h", forKey: shortcutPrefix + "activate")
    partialDefaults.set("shift+p", forKey: shortcutPrefix + "pause")
    partialDefaults.set("command+shift+escape", forKey: shortcutPrefix + "resume")
    let partialShortcuts = ShortcutPreferences(defaults: partialDefaults)
    check(
      partialShortcuts.shortcut(for: .activate) == KeyCombination(key: .h, modifiers: [.option, .command])
        && partialShortcuts.shortcut(for: .pause) == ShortcutAction.pause.defaultShortcut
        && partialShortcuts.shortcut(for: .resume) == ShortcutAction.resume.defaultShortcut,
      "valid stored shortcut survives while invalid siblings fall back to defaults")
    check(
      partialDefaults.string(forKey: shortcutPrefix + "pause") == "shift+p",
      "fallback for one action leaves its stored value untouched")

    // Duplicate stored values: later duplicate falls back to its default.
    let suiteS4 = suite("shortcuts-duplicate")
    let duplicateDefaults = suiteS4.defaults
    duplicateDefaults.set("option+command+j", forKey: shortcutPrefix + "activate")
    duplicateDefaults.set("option+command+j", forKey: shortcutPrefix + "pause")
    let duplicateShortcuts = ShortcutPreferences(defaults: duplicateDefaults)
    check(
      duplicateShortcuts.shortcut(for: .activate) == KeyCombination(key: .j, modifiers: [.option, .command])
        && duplicateShortcuts.shortcut(for: .pause) == ShortcutAction.pause.defaultShortcut
        && duplicateShortcuts.shortcut(for: .resume) == ShortcutAction.resume.defaultShortcut,
      "duplicate stored shortcuts keep the first action and reset the duplicate to default")

    // Inconsistent stored set: activate took pause's default and pause is malformed.
    let suiteS5 = suite("shortcuts-inconsistent")
    let inconsistentDefaults = suiteS5.defaults
    inconsistentDefaults.set("option+command+p", forKey: shortcutPrefix + "activate")
    inconsistentDefaults.set("not a shortcut", forKey: shortcutPrefix + "pause")
    inconsistentDefaults.set("command+option+j", forKey: shortcutPrefix + "resume")
    let inconsistentShortcuts = ShortcutPreferences(defaults: inconsistentDefaults)
    check(
      inconsistentShortcuts.isDefault
        && inconsistentShortcuts.shortcut(for: .resume) == ShortcutAction.resume.defaultShortcut,
      "inconsistent stored set resets every action to defaults in memory")
    check(
      inconsistentDefaults.string(forKey: shortcutPrefix + "activate") == "option+command+p",
      "inconsistent load does not rewrite stored shortcuts")

    // KeyCombination validity, parsing, display and Carbon mapping.
    let chord = KeyCombination(key: .c, modifiers: [.command, .shift])
    check(chord.displayString == "⇧⌘C", "command+shift+C displays as ⇧⌘C")
    check(
      KeyCombination(key: .leftArrow, modifiers: [.option]).displayString == "⌥←"
        && KeyCombination(key: .space, modifiers: [.control, .option, .shift, .command]).displayString == "⌃⌥⇧⌘Space"
        && KeyCombination(key: .f5, modifiers: [.control]).displayString == "⌃F5",
      "display strings cover arrows, four modifiers and function keys")
    check(
      KeyCombination(key: .c, modifiers: [.command, .shift]).carbonModifiers == UInt32(cmdKey | shiftKey)
        && KeyCombination(key: .a, modifiers: [.option]).carbonModifiers == UInt32(optionKey)
        && KeyCombination(key: .a, modifiers: [.control]).carbonModifiers == UInt32(controlKey)
        && reserved.carbonModifiers == UInt32(cmdKey | shiftKey),
      "carbon modifier masks map from KeyboardModifiers")
    check(
      KeyCombination(key: .space, modifiers: [.control]).carbonKeyCode == UInt32(kVK_Space)
        && KeyCombination(key: .p, modifiers: [.option, .command]).carbonKeyCode == UInt32(kVK_ANSI_P)
        && KeyCombination(key: .r, modifiers: [.option, .command]).carbonKeyCode == UInt32(kVK_ANSI_R)
        && reserved.carbonKeyCode == UInt32(kVK_Escape),
      "carbon key codes map from KeyboardKey")
    check(
      KeyCombination(canonicalString: "shift+command+escape") == reserved
        && KeyCombination(canonicalString: "command+shift+escape") == reserved,
      "canonical parser accepts any modifier order")
    check(
      KeyCombination(canonicalString: chord.canonicalString) == chord
        && KeyCombination(canonicalString: customPause.canonicalString) == customPause
        && KeyCombination(canonicalString: "a") == KeyCombination(key: .a, modifiers: []),
      "canonical strings round trip through the parser")
    check(
      KeyCombination(canonicalString: "command+command+a") == nil
        && KeyCombination(canonicalString: "hyper+a") == nil
        && KeyCombination(canonicalString: "command+nope") == nil
        && KeyCombination(canonicalString: "command+") == nil
        && KeyCombination(canonicalString: "") == nil
        && KeyCombination(canonicalString: "a+command") == nil,
      "canonical parser rejects duplicates, unknown names, missing key and missing modifier names")
    check(!KeyCombination(canonicalString: "a")!.isValid, "bare key parsed from canonical string is invalid")

    let eventCombination = KeyCombination(keyCode: 8, modifierFlags: [.command, .shift])
    check(
      eventCombination == KeyCombination(key: .c, modifiers: [.command, .shift]),
      "NSEvent key code and flags build a KeyCombination")
    check(
      KeyCombination(keyCode: UInt16(kVK_Escape), modifierFlags: [.command, .shift, .function, .capsLock])
        == reserved,
      "recorder ignores function and caps-lock flags")
    check(
      KeyCombination(keyCode: UInt16(kVK_LeftArrow), modifierFlags: [.option])?.key == .leftArrow
        && KeyCombination(keyCode: 200, modifierFlags: [.command]) == nil,
      "recorder maps known key codes and rejects unknown ones")

    // ======================= Shortcut capture view (local, synthetic events) =======================

    func keyEvent(
      _ type: NSEvent.EventType, keyCode: UInt16, flags: NSEvent.ModifierFlags
    ) -> NSEvent? {
      NSEvent.keyEvent(
        with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
        keyCode: keyCode)
    }

    let captureView = ShortcutCaptureNSView(frame: CGRect(x: 0, y: 0, width: 140, height: 26))
    var captured: [KeyCombination] = []
    var cancelCount = 0
    var beepCount = 0
    captureView.onCapture = { captured.append($0) }
    captureView.onCancel = { cancelCount += 1 }
    captureView.beep = { beepCount += 1 }
    captureView.layoutSubtreeIfNeeded()
    check(captureView.acceptsFirstResponder, "capture view accepts first responder")
    check(captureView.promptText == "按下快捷键…", "capture view starts with the prompt text")
    check(captureView.bounds.width == 140 && captureView.bounds.height == 26, "capture view keeps its frame")

    if let event = keyEvent(.keyDown, keyCode: 8, flags: [.command, .shift]) {
      captureView.keyDown(with: event)
    }
    check(
      captured == [KeyCombination(key: .c, modifiers: [.command, .shift])] && cancelCount == 0,
      "capture view records command+shift+C from a key down")
    check(captureView.promptText == "按下快捷键…", "capture view resets the prompt after capture")

    if let event = keyEvent(.keyDown, keyCode: UInt16(kVK_Escape), flags: []) {
      captureView.keyDown(with: event)
    }
    check(captured.count == 1 && cancelCount == 1, "bare Escape cancels recording without capturing")

    if let event = keyEvent(.keyDown, keyCode: UInt16(kVK_Escape), flags: [.command, .shift]) {
      captureView.keyDown(with: event)
    }
    check(
      captured.last == reserved && captured.count == 2,
      "modified Escape is captured so the model can reject or accept it")

    if let event = keyEvent(.keyDown, keyCode: 200, flags: [.command]) {
      captureView.keyDown(with: event)
    }
    check(beepCount == 1 && captured.count == 2, "unsupported key codes beep without capturing")

    if let event = keyEvent(.flagsChanged, keyCode: UInt16(kVK_Command), flags: [.command]) {
      captureView.flagsChanged(with: event)
    }
    check(captureView.promptText == "⌘…", "modifier press updates the capture prompt")
    if let event = keyEvent(.flagsChanged, keyCode: UInt16(kVK_Shift), flags: [.command, .shift]) {
      captureView.flagsChanged(with: event)
    }
    check(captureView.promptText == "⇧⌘…", "second modifier extends the capture prompt")
    if let event = keyEvent(.flagsChanged, keyCode: UInt16(kVK_Shift), flags: []) {
      captureView.flagsChanged(with: event)
    }
    check(captureView.promptText == "按下快捷键…", "releasing modifiers restores the capture prompt")

    captureView.focus()
    check(captureView.window == nil, "capture view focus is a safe no-op without a window")

    if let event = keyEvent(.keyDown, keyCode: 49, flags: []) {
      captureView.keyDown(with: event)
    }
    check(
      captured.last == KeyCombination(key: .space, modifiers: []) && captured.count == 3,
      "capture view reports bare Space so conflict handling can reject it")

    // ======================= Cleanup =======================

    for created in suites {
      created.cleanUp()
    }

    if failures.isEmpty {
      print("PASS [preferences] \(count) checks")
      return 0
    }
    print("FAILED [preferences] \(failures.count)/\(count) checks")
    return 1
  }
}

#if PREFERENCES_CHECKS_MAIN
  @main struct PreferencesChecksMain {
    static func main() {
      exit(PreferencesChecks.run())
    }
  }
#endif
