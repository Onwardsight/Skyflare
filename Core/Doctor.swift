// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa
import ScreenCaptureKit
import Security

/// Non-interactive preflight diagnostics for permissions, bundle identity, signing, and speech.
struct DoctorReport: Equatable {
  struct CheckItem: Equatable, Identifiable {
    let id: String
    let title: String
    let ok: Bool
    let detail: String
  }

  let items: [CheckItem]
  let canOperateControls: Bool
  let canCaptureScreen: Bool
  let canMonitorInput: Bool
  let bundlePath: String
  let codeSignSummary: String
  let isAdHocSigned: Bool
  let cdHashPrefix: String
  let signingGuidance: String
  /// Authoritative ScreenCaptureKit check used by Control, AgentCore and LocalOCR.
  let screenCapture: ScreenCaptureStatus
  /// Other installed copies of the same bundle identifier (for permission guidance).
  let otherCopies: [String]

  var summary: String {
    let passed = items.filter(\.ok).count
    return "\(passed)/\(items.count) 项通过 · \(codeSignSummary)"
  }
}

/// Result of the unified screen-recording check. The TCC preflight flag alone is not
/// trusted: ScreenCaptureKit must actually be able to enumerate capture content.
struct ScreenCaptureStatus: Equatable, Sendable {
  let preflight: Bool
  let capability: Bool
  let detail: String
  let checked: Bool

  /// Preflight-only value used before the first async capability probe completes.
  static func unchecked(preflight: Bool) -> ScreenCaptureStatus {
    ScreenCaptureStatus(
      preflight: preflight, capability: preflight,
      detail: preflight ? "等待 ScreenCaptureKit 能力核验…"
        : "未授权：请在系统设置 → 隐私与安全性 → 屏幕录制中开启当前副本的屏幕录制权限",
      checked: false)
  }

  var ok: Bool { capability }
  /// Preflight passed but ScreenCaptureKit still refuses: wrong copy, or a relaunch is needed.
  var needsRestartHint: Bool { preflight && !capability }
}

/// Single source of truth for permission checks across Doctor, Control, AgentCore and LocalOCR.
enum PermissionCenter {
  /// Real capability probe. Succeeds when the preflight flag is false but ScreenCaptureKit
  /// works (fixes stale TCC preflight), and fails when preflight is true but capture does not work.
  static func probeScreenCapture() async -> ScreenCaptureStatus {
    let preflight = CGPreflightScreenCaptureAccess()
    do {
      _ = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
      return ScreenCaptureStatus(
        preflight: preflight, capability: true, detail: "已授权，ScreenCaptureKit 可捕获窗口",
        checked: true)
    } catch {
      if preflight {
        return ScreenCaptureStatus(
          preflight: preflight, capability: false,
          detail:
            "系统预检已通过，但 ScreenCaptureKit 仍不可用：请确认授权给的是当前副本（\(Bundle.main.bundlePath)），退出并重新打开本应用后再检测；仍不可用请在系统设置中选中 Skyflare 点“−”移除旧条目，再点“+”重新添加当前副本并打开",
          checked: true)
      }
      return ScreenCaptureStatus(
        preflight: preflight, capability: false,
        detail:
          "未授权：请在系统设置 → 隐私与安全性 → 录屏与系统录音中为当前副本打开开关。若开关已打开仍显示未授权，通常是系统保留了旧副本或旧 CDHash 的授权记录：请选中 Skyflare 点“−”移除，再点“+”重新添加当前副本，然后重新打开本应用并点“重新检测”。当前副本：\(Bundle.main.bundlePath)",
        checked: true)
    }
  }

  static func screenCaptureAvailable() async -> Bool { await probeScreenCapture().capability }

  /// Message for LocalOCR / AgentCore when capture actually fails at runtime.
  static func screenCaptureFailureText() -> String {
    if CGPreflightScreenCaptureAccess() {
      return "屏幕录制预检已通过，但截图能力仍不可用：请确认授权给当前副本（\(Bundle.main.bundlePath)），退出并重新打开应用后再试"
    }
    return "视觉定位需要屏幕录制权限：请在系统设置中开启当前副本的屏幕录制，并重新检测"
  }

  static func requestAccessibilityPrompt() {
    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(options)
  }

  @discardableResult
  static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }
}

enum Doctor {
  private static let volatilePathMarkers = [
    "/DerivedData/", "/tmp/", "/private/tmp/", "/Downloads/", "/var/folders/",
  ]

  static func check(screenCapture: ScreenCaptureStatus? = nil) -> DoctorReport {
    let ax = AXIsProcessTrusted()
    let preflight = CGPreflightScreenCaptureAccess()
    let status = screenCapture ?? .unchecked(preflight: preflight)
    let screen = status.capability
    let input = probeInputMonitoring()
    let bundlePath = Bundle.main.bundlePath
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    let copies = bundleCopies(identifier: bundleID, excluding: bundlePath)
    let sign = inspectCodeSign(bundlePath: bundlePath)
    let speech = LocalSpeechInput.permissionStatus()

    let items: [DoctorReport.CheckItem] = [
      .init(
        id: "ax",
        title: "辅助功能权限",
        ok: ax,
        detail: ax ? "已授权，可读取与操作控件" : "未授权，仅可打开应用与屏幕标记"
      ),
      .init(
        id: "screen",
        title: "屏幕录制权限",
        ok: screen,
        detail: status.detail
      ),
      .init(
        id: "input",
        title: "输入监控权限",
        ok: input,
        detail: input ? "已授权，支持物理键鼠抢占与 Esc×2 急停" : "未授权，暂使用全局快捷键 ⇧⌘Esc 急停"
      ),
      .init(
        id: "speech",
        title: "语音与麦克风",
        ok: speech.isReady,
        detail: speech.detail
      ),
      .init(
        id: "sign",
        title: "当前副本与签名",
        ok: !sign.isAdHoc && !sign.isVolatilePath && !sign.summary.contains("无效"),
        detail:
          "\(sign.summary) · 当前副本：\(bundlePath)"
          + (sign.guidance.isEmpty ? "" : " · \(sign.guidance)")
          + (copies.isEmpty ? ""
            : " · 检测到其他同名副本：\(copies.joined(separator: "、"))；在系统设置中授权时请只选择当前副本")
      ),
    ]

    return DoctorReport(
      items: items,
      canOperateControls: ax,
      canCaptureScreen: screen,
      canMonitorInput: input,
      bundlePath: bundlePath,
      codeSignSummary: sign.summary,
      isAdHocSigned: sign.isAdHoc,
      cdHashPrefix: sign.cdHashPrefix,
      signingGuidance: sign.guidance,
      screenCapture: status,
      otherCopies: copies
    )
  }

  /// Installed or currently running copies of the same bundle identifier besides the
  /// current one. Running copies from project build folders also share preferences,
  /// Keychain items and global hotkeys, so they must be surfaced to the user.
  static func bundleCopies(identifier: String, excluding current: String = "") -> [String] {
    guard !identifier.isEmpty else { return [] }
    let fm = FileManager.default
    let roots = [
      "/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path,
    ]
    var result = Set<String>()
    for root in roots {
      guard let entries = try? fm.contentsOfDirectory(atPath: root) else { continue }
      for entry in entries where entry.hasSuffix(".app") {
        let path = root + "/" + entry
        guard path != current, let bundle = Bundle(path: path),
          bundle.bundleIdentifier == identifier else { continue }
        result.insert(path)
      }
    }
    for app in NSWorkspace.shared.runningApplications {
      guard app.bundleIdentifier == identifier, let path = app.bundleURL?.path,
        path != current, !app.isTerminated else { continue }
      result.insert(path)
    }
    return result.sorted()
  }

  /// Creates and immediately tears down a listen-only CGEventTap to probe Input Monitoring permission.
  private static func probeInputMonitoring() -> Bool {
    let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
    guard
      let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .listenOnly,
        eventsOfInterest: mask,
        callback: { _, _, event, _ in Unmanaged.passUnretained(event) },
        userInfo: nil
      )
    else { return false }
    CFMachPortInvalidate(tap)
    return true
  }

  private struct SignInfo {
    let summary: String
    let isAdHoc: Bool
    let cdHashPrefix: String
    let isVolatilePath: Bool
    let guidance: String
  }

  private static func inspectCodeSign(bundlePath: String) -> SignInfo {
    let volatile = volatilePathMarkers.contains { bundlePath.contains($0) }
    var code: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else {
      return SignInfo(
        summary: "未签名或无法读取", isAdHoc: true, cdHashPrefix: "", isVolatilePath: volatile,
        guidance: "请使用固定代码签名证书并安装到 /Applications")
    }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode
    else {
      return SignInfo(
        summary: "临时签名（ad-hoc）", isAdHoc: true, cdHashPrefix: "", isVolatilePath: volatile,
        guidance: "临时签名每次重编会更换 CDHash 导致 TCC 权限失效")
    }
    var info: CFDictionary?
    guard
      SecCodeCopySigningInformation(
        staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
      let dict = info as? [String: Any]
    else {
      return SignInfo(
        summary: "签名信息不可用", isAdHoc: true, cdHashPrefix: "", isVolatilePath: volatile,
        guidance: "签名信息不可用，请检查构建签名")
    }

    let rawFlags = (dict[kSecCodeInfoFlags as String] as? UInt32) ?? 0
    let isAdHoc = (rawFlags & SecCodeSignatureFlags.adhoc.rawValue) != 0
    let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String
    let cdHashData = dict[kSecCodeInfoUnique as String] as? Data
    let cdHashPrefix =
      cdHashData?.prefix(4).map { String(format: "%02x", $0) }.joined() ?? ""

    var certName: String?
    if let certs = dict[kSecCodeInfoCertificates as String] as? [SecCertificate],
      let leaf = certs.first
    {
      var common: CFString?
      if SecCertificateCopyCommonName(leaf, &common) == errSecSuccess, let common {
        certName = common as String
      }
    }

    var notes = [String]()
    if isAdHoc {
      notes.append("临时签名（ad-hoc，CDHash \(cdHashPrefix.isEmpty ? "未知" : cdHashPrefix)）：每次重编会更换哈希导致辅助功能/录屏授权失效，请改用固定证书")
    }
    if volatile {
      notes.append("当前位于易变目录，建议固定安装至 /Applications/Skyflare.app")
    }

    let summary: String
    if isAdHoc {
      summary = "临时签名（ad-hoc\(cdHashPrefix.isEmpty ? "" : " · \(cdHashPrefix)")）"
    } else if let certName, let teamID {
      summary = "稳定签名（\(certName) · \(teamID)）"
    } else if let certName {
      summary = "稳定签名（\(certName)）"
    } else if let identifier = dict[kSecCodeInfoIdentifier as String] as? String {
      summary = "已签名（\(identifier)）"
    } else {
      summary = "已签名"
    }

    return SignInfo(
      summary: summary,
      isAdHoc: isAdHoc,
      cdHashPrefix: cdHashPrefix,
      isVolatilePath: volatile,
      guidance: notes.joined(separator: "；")
    )
  }
}
