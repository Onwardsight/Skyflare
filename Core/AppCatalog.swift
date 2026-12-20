// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

struct ResolvedApp: Equatable {
  let bundleID: String
  let url: URL?
  let displayName: String
}

/// Resolves app names and Chinese/English aliases to bundle identifiers while blocking high-risk apps.
enum AppCatalog {
  static let browsers: Set<String> = [
    "com.apple.Safari",
    "org.mozilla.firefox",
    "com.google.Chrome",
    "com.microsoft.edgemac",
    "company.thebrowser.Browser",
    "com.brave.Browser",
  ]

  static let editor = "com.apple.TextEdit"

  /// High-risk apps (terminals, password managers, script/disk tools) that must never be automated.
  static let blockedBundles: Set<String> = [
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "dev.warp.Warp-Stable",
    "com.mitchellh.ghostty",
    "net.kovidgoyal.kitty",
    "org.alacritty",
    "com.github.wez.wezterm",
    "co.zeit.hyper",
    "org.tabby",
    "com.apple.keychainaccess",
    "com.1password.1password",
    "com.agilebits.onepassword7",
    "com.bitwarden.desktop",
    "com.lastpass.LastPass",
    "com.apple.ScriptEditor2",
    "com.apple.Automator",
    "com.apple.shortcuts",
    "com.apple.DiskUtility",
    "com.apple.ActivityMonitor",
  ]

  /// Apps allowed to open/view but never operated automatically by AX/CGEvent.
  static let viewOnlyBundles: Set<String> = [
    "com.apple.systempreferences",
  ]

  static let blockedNames: Set<String> = [
    "terminal", "终端", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "wezterm",
    "hyper", "tabby", "keychain access", "钥匙串访问", "1password", "bitwarden", "lastpass",
    "script editor", "脚本编辑器", "automator", "自动操作", "shortcuts", "快捷指令",
    "disk utility", "磁盘工具", "activity monitor", "活动监视器",
  ]

  static let builtinAliases: [String: String] = [
    "safari": "com.apple.Safari",
    "safari 浏览器": "com.apple.Safari",
    "safari浏览器": "com.apple.Safari",
    "safari browser": "com.apple.Safari",
    "设置": "com.apple.systempreferences",
    "settings": "com.apple.systempreferences",
    "firefox": "org.mozilla.firefox",
    "火狐": "org.mozilla.firefox",
    "火狐浏览器": "org.mozilla.firefox",
    "chrome": "com.google.Chrome",
    "谷歌浏览器": "com.google.Chrome",
    "google chrome": "com.google.Chrome",
    "arc": "company.thebrowser.Browser",
    "edge": "com.microsoft.edgemac",
    "brave": "com.brave.Browser",
    "textedit": editor,
    "文本编辑": editor,
    "finder": "com.apple.finder",
    "访达": "com.apple.finder",
    "calculator": "com.apple.calculator",
    "计算器": "com.apple.calculator",
    "notes": "com.apple.Notes",
    "备忘录": "com.apple.Notes",
    "mail": "com.apple.mail",
    "邮件": "com.apple.mail",
    "calendar": "com.apple.iCal",
    "日历": "com.apple.iCal",
    "music": "com.apple.Music",
    "音乐": "com.apple.Music",
    "preview": "com.apple.Preview",
    "预览": "com.apple.Preview",
    "wechat": "com.tencent.xinWeChat",
    "微信": "com.tencent.xinWeChat",
    "system settings": "com.apple.systempreferences",
    "系统设置": "com.apple.systempreferences",
  ]

  private static let discoveredLock = NSLock()
  private static var cachedApps: [String: ResolvedApp]?
  private static var cachedByBundle: [String: URL]?
  private static var lastScanTime: TimeInterval = 0

  static func isBrowser(bundle: String) -> Bool {
    browsers.contains(bundle)
  }

  static func isAllowed(bundle: String) -> Bool {
    !bundle.isEmpty && !blockedBundles.contains(bundle)
  }

  static func isControllable(bundle: String) -> Bool {
    isAllowed(bundle: bundle) && !viewOnlyBundles.contains(bundle)
  }

  static func invalidateCache() {
    discoveredLock.lock()
    cachedApps = nil
    cachedByBundle = nil
    lastScanTime = 0
    discoveredLock.unlock()
  }

  static func resolve(_ name: String) -> String? {
    resolveApp(name)?.bundleID
  }

  static func resolveApp(_ name: String) -> ResolvedApp? {
    var key = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if key.lowercased().hasSuffix(".app") {
      key = String(key.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let lower = key.lowercased()
    guard !lower.isEmpty, !blockedNames.contains(lower) else { return nil }

    if let direct = builtinAliases[lower] {
      guard isAllowed(bundle: direct) else { return nil }
      return ResolvedApp(bundleID: direct, url: url(for: direct), displayName: key)
    }

    if lower.contains("."), isAllowed(bundle: key) {
      if let appURL = url(for: key) {
        return ResolvedApp(bundleID: key, url: appURL, displayName: key)
      }
    }

    for running in NSWorkspace.shared.runningApplications where !running.isTerminated {
      guard let id = running.bundleIdentifier, isAllowed(bundle: id) else { continue }
      if running.localizedName?.lowercased() == lower || id.lowercased() == lower {
        return ResolvedApp(
          bundleID: id, url: running.bundleURL ?? url(for: id),
          displayName: running.localizedName ?? key)
      }
    }

    let map = discoveredApps(allowRefresh: true)
    if let hit = map[lower], isAllowed(bundle: hit.bundleID) {
      return hit
    }
    return nil
  }

  static func url(for bundleID: String) -> URL? {
    guard isAllowed(bundle: bundleID) else { return nil }
    if let wsURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
      return wsURL
    }
    _ = discoveredApps(allowRefresh: false)
    discoveredLock.lock()
    defer { discoveredLock.unlock() }
    return cachedByBundle?[bundleID]
  }

  private static func discoveredApps(allowRefresh: Bool) -> [String: ResolvedApp] {
    discoveredLock.lock()
    let now = ProcessInfo.processInfo.systemUptime
    if let cachedApps, !allowRefresh || (now - lastScanTime) < 5.0 {
      discoveredLock.unlock()
      return cachedApps
    }
    discoveredLock.unlock()

    var nameMap = [String: ResolvedApp]()
    var bundleMap = [String: URL]()
    let fm = FileManager.default
    let homeApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
    let roots = [
      "/Applications",
      "/System/Applications",
      "/System/Applications/Utilities",
      "/System/Volumes/Preboot/Cryptexes/App/System/Applications",
      homeApps,
    ]

    func register(_ appURL: URL) {
      guard let bundle = Bundle(url: appURL), let id = bundle.bundleIdentifier, isAllowed(bundle: id)
      else { return }
      let stem = appURL.deletingPathExtension().lastPathComponent
      let localizedDisplay = fm.displayName(atPath: appURL.path)
        .replacingOccurrences(of: #"\.app$"#, with: "", options: .regularExpression)
      let infoDisplay = bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String
        ?? bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
      let infoName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
      let display = infoDisplay ?? localizedDisplay
      let resolved = ResolvedApp(bundleID: id, url: appURL, displayName: display)

      bundleMap[id] = bundleMap[id] ?? appURL
      for candidate in [stem, localizedDisplay, infoDisplay, infoName].compactMap({ $0 }) {
        let k = candidate.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !k.isEmpty, !blockedNames.contains(k), nameMap[k] == nil {
          nameMap[k] = resolved
        }
      }
    }

    for root in roots {
      guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
      for entry in entries {
        let entryURL = URL(fileURLWithPath: root).appendingPathComponent(entry)
        if entry.hasSuffix(".app") {
          register(entryURL)
        } else {
          var isDir: ObjCBool = false
          if fm.fileExists(atPath: entryURL.path, isDirectory: &isDir), isDir.boolValue,
            let subEntries = try? fm.contentsOfDirectory(atPath: entryURL.path)
          {
            for sub in subEntries where sub.hasSuffix(".app") {
              register(entryURL.appendingPathComponent(sub))
            }
          }
        }
      }
    }

    discoveredLock.lock()
    cachedApps = nameMap
    cachedByBundle = bundleMap
    lastScanTime = now
    discoveredLock.unlock()
    return nameMap
  }
}
