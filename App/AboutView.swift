// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

/// Centralized branding metadata for easy replacement with final app name, icon, and license.
enum AppBranding {
  static let displayName = "Skyflare"
  static let nameNote = "Control, reimagined."
  /// Reads the bundle version so preview builds show their own identity (for example
  /// "2.0 Alpha Preview 3") instead of a stale constant.
  static var versionDisplay: String {
    guard let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
      !short.isEmpty else { return "2.0.0" }
    if short.hasPrefix("2.0-alpha-preview.") {
      return "2.0 Alpha Preview " + short.dropFirst("2.0-alpha-preview.".count)
    }
    return short
  }
  static let licenseStatus = "GPL-3.0-only 开源"
}

private struct OpenSourceCredit: Identifiable {
  let id: String
  let name: String
  let repo: String
  let license: String
  let note: String
  let text: String
}

private let mitText = """
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""

private let credits: [OpenSourceCredit] = [
  OpenSourceCredit(
    id: "freefall",
    name: "Freefall",
    repo: "walidboulanouar/freefall",
    license: "MIT License",
    note: "实时交互、物理键鼠让权与本地语音打断设计参考",
    text: "Copyright (c) 2026 Freefall contributors\n\n" + mitText
  ),
  OpenSourceCredit(
    id: "open-skydive",
    name: "Open Skydive",
    repo: "Anil-matcha/open-skydive",
    license: "MIT License",
    note: "零 LLM 直达快路径与安全闸门设计参考",
    text: "Copyright (c) 2026 Open Skydive contributors\n\n" + mitText
  ),
  OpenSourceCredit(
    id: "ghost-os",
    name: "Ghost OS",
    repo: "ghostwright/ghost-os",
    license: "MIT License",
    note: "macOS AX 超时保护、焦点轮询与启动前体检设计参考",
    text: "Copyright (c) 2026 Ghostwright\n\n" + mitText
  ),
]

struct AboutView: View {
  @State private var expandedID: String?

  private var buildSuffix: String? {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
  }

  var body: some View {
    Form {
      Section {
        HStack(spacing: 16) {
          Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 6, y: 2)

          VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
              Text(AppBranding.displayName)
                .font(.title2.weight(.semibold))
              Text(AppBranding.versionDisplay)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
              if let buildSuffix {
                Text("构建 \(buildSuffix)")
                  .font(.caption2.monospacedDigit())
                  .foregroundStyle(.secondary)
              }
            }
            Text(AppBranding.nameNote)
              .font(.caption)
              .foregroundStyle(.secondary)
            Text(AppBranding.licenseStatus)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        .padding(.vertical, 4)
      }

      Section("开放源代码许可") {
        Text("本应用基于纯原生 Swift 与 macOS 系统框架构建，未内嵌第三方开源代码包；以下开源项目为架构与交互设计灵感来源，在此致谢并附其许可声明：")
          .font(.caption)
          .foregroundStyle(.secondary)

        ForEach(credits) { item in
          DisclosureGroup(
            isExpanded: Binding(
              get: { expandedID == item.id },
              set: { expandedID = $0 ? item.id : nil }
            )
          ) {
            Text(item.text)
              .font(.system(size: 11, design: .monospaced))
              .foregroundStyle(.secondary)
              .textSelection(.enabled)
              .padding(.top, 4)
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              HStack {
                Text(item.name).fontWeight(.medium)
                Spacer()
                Text(item.license).font(.caption).foregroundStyle(.secondary)
              }
              Text("\(item.repo) · \(item.note)")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
        }
      }

      Section {
        Text("独立开源项目，与 OpenAI 及 Apple 无任何关联。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
  }
}
