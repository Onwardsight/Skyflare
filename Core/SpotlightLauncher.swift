// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Carbon.HIToolbox
import Cocoa

// Opens macOS applications through the real Spotlight UI (⌘Space).
//
// Flow: press ⌘Space -> confirm the focused UI element is Spotlight's search field ->
// type the English application name with real Unicode key events -> wait for results ->
// verify the selected application result -> open once using Return
// -> confirm Spotlight dismissed and the requested app became frontmost.
// Setting AXValue alone does not drive Spotlight's search, so the query is typed.

enum SpotlightLaunchError: LocalizedError, Equatable {
  case accessibilityDenied
  case focusNotConfirmed
  case fieldNotReady
  case inputNotAccepted
  case resultNotFound
  case appNotActivated

  var errorDescription: String? {
    switch self {
    case .accessibilityDenied: return "未获辅助功能权限，无法使用聚焦搜索"
    case .focusNotConfirmed: return "⌘Space 未唤起聚焦搜索框"
    case .fieldNotReady: return "聚焦搜索框无法清空或尚未就绪"
    case .inputNotAccepted: return "聚焦搜索框未接受输入"
    case .resultNotFound: return "聚焦结果中未找到匹配的应用"
    case .appNotActivated: return "已定位应用结果，但未能确认应用已打开"
    }
  }
}

enum SpotlightLauncher {
  static let bundleIdentifier = "com.apple.Spotlight"

  /// English query name for Spotlight. System Settings is forced to English because
  /// its localized bundle name differs; other apps use their bundle file name when it
  /// is printable ASCII. Returns nil when no safe English name exists.
  static func englishName(_ app: URL, id: String) -> String? {
    let raw: String
    if id == "com.apple.systempreferences" {
      raw = "System Settings"
    } else {
      raw = app.deletingPathExtension().lastPathComponent
    }
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name.count <= 90,
      name.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }),
      name.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return name
  }

  // MARK: - Spotlight inspection

  private static func spotlightApplication() -> NSRunningApplication? {
    NSWorkspace.shared.runningApplications.first {
      !$0.isTerminated && $0.bundleIdentifier == bundleIdentifier
    }
  }

  private static func isSearchField(_ element: AXUIElement, pid: pid_t) -> Bool {
    var elementPID: pid_t = 0
    guard AXUIElementGetPid(element, &elementPID) == .success, elementPID == pid,
      ["AXTextField", "AXSearchField", "AXComboBox"].contains(element.str("AXRole")),
      !element.str("AXSubrole").contains("Secure"),
      element.read("AXEnabled") as? Bool != false,
      element.read("AXHidden") as? Bool != true
    else { return false }
    if let frame = element.bounds, !frame.isEmpty { return true }
    return false
  }

  static func isSharedHostSearch(bundle: String?, path: String?, identifier: String,
    subrole: String, focused: Bool) -> Bool {
    bundle == "com.apple.campo" && path == "/System/Applications/Siri AI.app"
      && identifier == "SpotlightSearchField" && subrole == "AXSearchField" && focused
  }

  /// Returns Spotlight's search field only when it really owns keyboard focus.
  static func focusedSearchField() -> (pid: pid_t, field: AXUIElement)? {
    // On macOS 27 Spotlight shares a process with Siri. Never accept a generic Siri field.
    if let raw = AXUIElementCreateSystemWide().read("AXFocusedUIElement"),
      CFGetTypeID(raw) == AXUIElementGetTypeID() {
      let field = raw as! AXUIElement
      var pid: pid_t = 0
      if AXUIElementGetPid(field, &pid) == .success,
        let host = NSRunningApplication(processIdentifier: pid),
        isSharedHostSearch(bundle: host.bundleIdentifier, path: host.bundleURL?.path,
          identifier: field.str("AXIdentifier"), subrole: field.str("AXSubrole"),
          focused: field.read("AXFocused") as? Bool == true), isSearchField(field, pid: pid) {
        return (pid, field)
      }
    }
    guard let app = spotlightApplication(), app.processIdentifier > 0 else { return nil }
    let pid = app.processIdentifier
    let appRef = AXUIElementCreateApplication(pid)
    if let raw = appRef.read("AXFocusedUIElement"), CFGetTypeID(raw) == AXUIElementGetTypeID() {
      let field = raw as! AXUIElement
      if isSearchField(field, pid: pid) { return (pid, field) }
      return nil
    }
    // Fallback for systems that do not expose AXFocusedUIElement on the Spotlight app:
    // accept a unique focused text field inside Spotlight's windows.
    let windows: [AXUIElement]
    if let list = appRef.read("AXWindows") as? [AXUIElement], !list.isEmpty {
      windows = list
    } else if let raw = appRef.read("AXFocusedWindow"), CFGetTypeID(raw) == AXUIElementGetTypeID() {
      windows = [raw as! AXUIElement]
    } else {
      windows = []
    }
    var focused: [AXUIElement] = []
    var visited = 0
    func walk(_ element: AXUIElement, _ depth: Int) {
      guard depth < 16, visited < 300, focused.count < 2 else { return }
      visited += 1
      if isSearchField(element, pid: pid), element.read("AXFocused") as? Bool == true {
        focused.append(element)
      }
      for child in (element.read("AXChildren") as? [AXUIElement] ?? []).prefix(60) {
        walk(child, depth + 1)
      }
    }
    for window in windows.prefix(4) { walk(window, 0) }
    guard focused.count == 1 else { return nil }
    return (pid, focused[0])
  }

  // MARK: - Key events

  private static func keyEvents(keyCode: CGKeyCode, flags: CGEventFlags) -> (CGEvent, CGEvent)? {
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false)
    else { return nil }
    down.flags = flags
    up.flags = flags
    return (down, up)
  }

  private static func wait(_ timeout: TimeInterval, _ condition: () throws -> Bool) async throws
    -> Bool
  {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    repeat {
      try Task.checkCancellation()
      if try condition() { return true }
      if ProcessInfo.processInfo.systemUptime >= deadline { return false }
      try await Task.sleep(for: .milliseconds(45))
    } while true
  }

  private static func sendGlobalKey(_ keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
    guard let (down, up) = keyEvents(keyCode: keyCode, flags: flags) else { return false }
    InputArbiter.post(down)
    InputArbiter.post(up)
    return true
  }

  private static func dismissSpotlight(pid: pid_t) async {
    if let (down, up) = keyEvents(keyCode: CGKeyCode(kVK_Escape), flags: []) {
      try? InputArbiter.postPair(down, up, to: pid)
    }
    if (try? await wait(0.5, { focusedSearchField() == nil })) == true { return }
    // The targeted Escape was not handled; only then use a global Escape while our field
    // is still the focused Spotlight field.
    if focusedSearchField() != nil { _ = sendGlobalKey(CGKeyCode(kVK_Escape), flags: []) }
    _ = try? await wait(0.5, { focusedSearchField() == nil })
  }

  private static func dismissIfOurs(pid: pid_t, query: String) async {
    if let current = focusedSearchField(), current.pid == pid, current.field.str("AXValue") == query {
      await dismissSpotlight(pid: pid)
    }
  }

  // MARK: - Result verification

  private struct AppResult {
    let element: AXUIElement
    let selected: Bool
    let selectionKnown: Bool
  }

  private static func urlString(_ element: AXUIElement) -> URL? {
    guard let raw = element.read("AXURL") else { return nil }
    if let url = raw as? URL { return url }
    if let string = raw as? String {
      if let url = URL(string: string), url.isFileURL { return url }
      if string.hasPrefix("/") { return URL(fileURLWithPath: string) }
    }
    return nil
  }

  /// Traverses Spotlight's own windows and returns the first app result whose .app bundle
  /// identifier matches, preferring a selected row. No result is trusted by its title alone.
  private static func appResult(pid: pid_t, bundleID: String, selectedRow: inout AXUIElement?) -> AppResult? {
    let appRef = AXUIElementCreateApplication(pid)
    let windows: [AXUIElement]
    if let list = appRef.read("AXWindows") as? [AXUIElement], !list.isEmpty {
      windows = list
    } else if let raw = appRef.read("AXFocusedWindow"), CFGetTypeID(raw) == AXUIElementGetTypeID() {
      windows = [raw as! AXUIElement]
    } else {
      return nil
    }
    var bundleCache: [String: String?] = [:]
    func bundleIdentifier(of url: URL) -> String? {
      if let cached = bundleCache[url.path] { return cached }
      let identifier = Bundle(url: url)?.bundleIdentifier
      bundleCache[url.path] = identifier
      return identifier
    }
    func selection(of element: AXUIElement) -> (value: Bool, known: Bool) {
      var cursor: AXUIElement? = element
      for _ in 0..<3 {
        guard let current = cursor else { break }
        if let selected = current.read("AXSelected") as? Bool { return (selected, true) }
        if let parent = current.read("AXParent"), CFGetTypeID(parent) == AXUIElementGetTypeID() {
          let element: AXUIElement = parent as! AXUIElement
          cursor = element
        } else {
          break
        }
      }
      return (false, false)
    }
    var first: AppResult?
    var visited = 0
    var selectedResult: AppResult?
    let deadline = ProcessInfo.processInfo.systemUptime + 1.2
    func walk(_ element: AXUIElement, _ depth: Int) {
      guard depth < 22, visited < 600, selectedResult == nil,
        ProcessInfo.processInfo.systemUptime < deadline, !Task.isCancelled
      else { return }
      visited += 1
      // Shared Spotlight hosts may expose only a selected application cell.
      if element.str("AXRole") == "AXCell", element.read("AXSelected") as? Bool == true,
        element.str("AXIdentifier").hasSuffix(",Bundle:com.apple.applications"),
        let title = (element.read("AXChildren") as? [AXUIElement])?.first?.str("AXValue"),
        AppCatalog.builtinAliases[title.lowercased()] == bundleID {
        selectedRow = element
      }
      if let url = urlString(element), url.pathExtension.lowercased() == "app",
        let identifier = bundleIdentifier(of: url), identifier == bundleID
      {
        let state = selection(of: element)
        let result = AppResult(element: element, selected: state.value, selectionKnown: state.known)
        if state.value && state.known {
          selectedResult = result
          return
        }
        if first == nil { first = result }
      }
      for child in (element.read("AXChildren") as? [AXUIElement] ?? []).prefix(80) {
        walk(child, depth + 1)
        if selectedResult != nil { return }
      }
    }
    for window in windows.prefix(4) {
      walk(window, 0)
      if selectedResult != nil { break }
    }
    return selectedResult ?? first
  }

  // MARK: - Search

  static func matchesApp(_ url: URL, expected: URL, id: String) -> Bool {
    url.isFileURL && expected.isFileURL && url.pathExtension.lowercased() == "app"
      && url.standardizedFileURL.path == expected.standardizedFileURL.path
      && Bundle(url: url)?.bundleIdentifier == id
  }

  private static func focusedApp() -> NSRunningApplication? {
    guard let raw = AXUIElementCreateSystemWide().read("AXFocusedApplication"),
      CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(raw as! AXUIElement, &pid) == .success else { return nil }
    return NSRunningApplication(processIdentifier: pid)
  }

  static func matchesSelection(identifier: String, title: String, selected: Bool, id: String) -> Bool {
    selected && identifier.hasPrefix("Identifier:ResultCell,")
      && identifier.hasSuffix(",Bundle:com.apple.applications")
      && AppCatalog.builtinAliases[title.lowercased()] == id && AppCatalog.isAllowed(bundle: id)
  }

  @discardableResult
  static func search(_ query: String, id: String) async throws -> String {
    guard AXIsProcessTrusted() else { throw SpotlightLaunchError.accessibilityDenied }
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 90,
      trimmed.rangeOfCharacter(from: .newlines) == nil
    else { throw SpotlightLaunchError.inputNotAccepted }

    // Start from a clean state: dismiss any previously open Spotlight first.
    if let open = focusedSearchField() {
      await dismissSpotlight(pid: open.pid)
      guard focusedSearchField() == nil else { throw SpotlightLaunchError.focusNotConfirmed }
    }

    // 1. Open Spotlight with the real ⌘Space hotkey.
    guard sendGlobalKey(CGKeyCode(kVK_Space), flags: .maskCommand) else {
      throw SpotlightLaunchError.focusNotConfirmed
    }
    guard try await wait(2.5, { focusedSearchField() != nil }),
      let opened = focusedSearchField()
    else { throw SpotlightLaunchError.focusNotConfirmed }
    let pid = opened.pid

    // 2. Confirm the focused field is empty. Clear leftovers with real key events.
    if !opened.field.str("AXValue").isEmpty {
      if let (selectDown, selectUp) = keyEvents(keyCode: CGKeyCode(kVK_ANSI_A), flags: .maskCommand) {
        try? InputArbiter.postPair(selectDown, selectUp, to: pid)
      }
      if let (deleteDown, deleteUp) = keyEvents(keyCode: CGKeyCode(kVK_Delete), flags: []) {
        try? InputArbiter.postPair(deleteDown, deleteUp, to: pid)
      }
      guard
        try await wait(0.8, {
          focusedSearchField().map { $0.pid == pid && $0.field.str("AXValue").isEmpty } ?? false
        })
      else { throw SpotlightLaunchError.fieldNotReady }
    }
    guard let active = focusedSearchField(), active.pid == pid, active.field.str("AXValue").isEmpty
    else {
      await dismissSpotlight(pid: pid)
      throw SpotlightLaunchError.focusNotConfirmed
    }

    // 3. Type the English app name with real Unicode key events (AXValue alone does not
    //    trigger Spotlight's search).
    let activity = InputArbiter.userActivityCount()
    let keyboard = try KeyboardInput(target: pid)
    do {
      try await keyboard.type(trimmed, characterDelay: 0.02)
    } catch {
      await dismissIfOurs(pid: pid, query: trimmed)
      throw SpotlightLaunchError.inputNotAccepted
    }
    guard
      try await wait(2.5, {
        guard let current = focusedSearchField(), current.pid == pid else { return false }
        return current.field.str("AXValue").trimmingCharacters(in: .whitespacesAndNewlines) == trimmed
      })
    else {
      await dismissIfOurs(pid: pid, query: trimmed)
      throw SpotlightLaunchError.inputNotAccepted
    }

    // With no AXURL, accept only a stable selected application row in the system
    // search field. Verify the actual executable location after Spotlight dismisses.
    guard let expected = AppCatalog.url(for: id), englishName(expected, id: id) == trimmed,
      matchesApp(expected, expected: expected, id: id) else { throw SpotlightLaunchError.resultNotFound }
    var previous: AXUIElement?
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while ProcessInfo.processInfo.systemUptime < deadline {
      try Task.checkCancellation()
      guard activity == InputArbiter.userActivityCount() else { throw CancellationError() }
      guard let current = focusedSearchField(), current.pid == pid,
        current.field.str("AXValue") == trimmed else { throw SpotlightLaunchError.focusNotConfirmed }
      var row: AXUIElement?
      let result = appResult(pid: pid, bundleID: id, selectedRow: &row)
      var target: AXUIElement?
      if let result, let url = urlString(result.element), matchesApp(url, expected: expected, id: id) {
        target = result.element
      } else if result == nil, let row, urlString(row) == nil,
        current.field.str("AXIdentifier") == "SpotlightSearchField",
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.campo",
        let name = (row.read("AXChildren") as? [AXUIElement])?.first?.str("AXValue"),
        matchesSelection(identifier: row.str("AXIdentifier"), title: name,
          selected: row.read("AXSelected") as? Bool == true, id: id) {
        target = row
      }
      if let target, let previous, CFEqual(previous, target) {
        try Task.checkCancellation()
        guard activity == InputArbiter.userActivityCount(), let field = focusedSearchField(),
          field.pid == pid, field.field.str("AXValue") == trimmed else { throw CancellationError() }
        if result == nil || result?.selected == true {
          guard result != nil || target.read("AXSelected") as? Bool == true,
            let (down, up) = keyEvents(keyCode: CGKeyCode(kVK_Return), flags: [])
          else { throw SpotlightLaunchError.focusNotConfirmed }
          try InputArbiter.postPair(down, up, to: pid)
        } else {
          // Only an exact URL match may be pressed without selection.
          _ = AXUIElementPerformAction(target, "AXPress" as CFString)
        }
        guard try await wait(5, {
          guard activity == InputArbiter.userActivityCount() else { throw CancellationError() }
          guard focusedSearchField() == nil, let app = focusedApp(), app.bundleIdentifier == id,
            let url = app.bundleURL else { return false }
          return matchesApp(url, expected: expected, id: id)
        }) else { throw SpotlightLaunchError.appNotActivated }
        return "已通过聚焦打开 " + trimmed
      }
      previous = target
      try await Task.sleep(for: .milliseconds(150))
    }
    await dismissIfOurs(pid: pid, query: trimmed)
    throw SpotlightLaunchError.resultNotFound
  }
}
