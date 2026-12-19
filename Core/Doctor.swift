// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa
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

  var summary: String {
    let passed = items.filter(\.ok).count
    return "\(passed)/\(items.count) 项通过 · \(codeSignSummary)"
  }
}

enum Doctor {
  private static let volatilePathMarkers = [
    "/DerivedData/", "/tmp/", "/private/tmp/", "/Downloads/", "/var/folders/",
  ]

  static func check() -> DoctorReport {
    let ax = AXIsProcessTrusted()
    let screen = CGPreflightScreenCaptureAccess()
    let input = probeInputMonitoring()
    let bundlePath = Bundle.main.bundlePath
    let sign = inspectCodeSign(bundlePath: bundlePath)
    let speech = LocalSpeechInput.permissionStatus()

    let items: [DoctorReport.CheckItem] = [
      .init(
        id: "ax",
        title: "辅助功能 (Accessibility)",
        ok: ax,
        detail: ax ? "已授权，可读取与操作控件" : "未授权，仅可打开应用与屏幕标记"
      ),
      .init(
        id: "screen",
        title: "屏幕录制 (Screen Recording)",
        ok: screen,
        detail: screen ? "已授权，可按需截屏与帧门控" : "未授权，按需截图与视觉识别不可用"
      ),
      .init(
        id: "input",
        title: "输入监控 (Input Monitoring)",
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
        detail: "\(sign.summary) · \(bundlePath)\(sign.guidance.isEmpty ? "" : " · \(sign.guidance)")"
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
      signingGuidance: sign.guidance
    )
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
        summary: "临时签名 (ad-hoc)", isAdHoc: true, cdHashPrefix: "", isVolatilePath: volatile,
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
      notes.append("临时签名 (ad-hoc, CDHash \(cdHashPrefix.isEmpty ? "未知" : cdHashPrefix))：每次重编会更换哈希导致辅助功能/录屏授权失效，请改用固定证书")
    }
    if volatile {
      notes.append("当前位于易变目录，建议固定安装至 /Applications/Skyflare.app")
    }

    let summary: String
    if isAdHoc {
      summary = "临时签名 (ad-hoc\(cdHashPrefix.isEmpty ? "" : " · \(cdHashPrefix)"))"
    } else if let certName, let teamID {
      summary = "稳定签名 (\(certName) · \(teamID))"
    } else if let certName {
      summary = "稳定签名 (\(certName))"
    } else if let identifier = dict[kSecCodeInfoIdentifier as String] as? String {
      summary = "已签名 (\(identifier))"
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
