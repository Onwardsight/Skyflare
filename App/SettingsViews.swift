// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

struct SettingsViews: View {
  @ObservedObject var c: Control
  @AppStorage("endpoint") var base = ProviderPreset.deepseek.defaultBase
  @AppStorage("model") var model = ProviderPreset.deepseek.defaultModel
  @AppStorage("enabled") var enabled = false
  @AppStorage("provider") var providerRaw = ProviderPreset.deepseek.rawValue
  @AppStorage("telemetry") var telemetry = false
  @AppStorage("vision") var sendVision = false
  @State var key = ""
  @State var feedback = ""

  private var provider: Binding<ProviderPreset> {
    Binding(
      get: { ProviderPreset(rawValue: providerRaw) ?? .deepseek },
      set: { next in
        providerRaw = next.rawValue
        base = next.defaultBase
        model = next.defaultModel
        c.provider = next
      }
    )
  }

  var body: some View {
    TabView {
      apiTab.tabItem { Label("API 与模型", systemImage: "network") }
      accessTab.tabItem { Label("系统权限与体检", systemImage: "hand.raised") }
      statsTab.tabItem { Label("性能统计", systemImage: "chart.bar") }
      AboutView().tabItem { Label("关于", systemImage: "info.circle") }
    }
    .frame(width: 520, height: 420)
  }

  private var apiTab: some View {
    Form {
      Section("模型提供方") {
        Picker("预设", selection: provider) {
          ForEach(ProviderPreset.allCases, id: \.self) { p in
            Text(p.rawValue).tag(p)
          }
        }
        TextField("API Base URL", text: $base)
        TextField("模型", text: $model)
        SecureField("API Key", text: $key, prompt: Text("仅保存在钥匙串"))
        HStack {
          Button("保存密钥") {
            do {
              _ = try Config(base: base, model: model, provider: provider.wrappedValue).endpoint()
              try Vault.save(key, base: base)
              key = ""
              feedback = "已保存到钥匙串"
            } catch { feedback = error.localizedDescription }
          }.disabled(key.isEmpty)
          if !feedback.isEmpty {
            Text(feedback).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      Section("决策与轨迹") {
        Toggle("允许所有任务使用云端/本地模型决策", isOn: $enabled)
        Toggle("向支持视觉的模型发送压缩窗口截图（需录屏权限）", isOn: $sendVision)
        Toggle("记录运行轨迹 (JSONL，不含截图)", isOn: $telemetry)
          .onChange(of: telemetry) { _, val in c.telemetryEnabled = val }
        Text("每一步仅发送任务、应用名、部分控件摘要与近期操作记录。请勿在含敏感信息窗口启用。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .disabled(c.running)
    .onChange(of: base) { _, _ in
      enabled = false
      feedback = ""
      key = ""
    }
  }

  private var accessTab: some View {
    Form {
      Section("Doctor 启动前体检") {
        ForEach(c.doctorReport.items) { item in
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
              .foregroundStyle(item.ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
              Text(item.title).fontWeight(.medium)
              Text(item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
          }
        }
      }
      Section("快捷授权") {
        HStack {
          Button("打开辅助功能设置") {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            openPrivacy("Accessibility")
          }
          Button("打开屏幕录制设置") {
            if !c.screen { _ = CGRequestScreenCaptureAccess() }
            openPrivacy("ScreenCapture")
          }
          Button("重新体检") { c.permissions() }
        }
      }
    }
    .formStyle(.grouped)
  }

  private var statsTab: some View {
    Form {
      Section("最近一次任务") {
        if !c.running && c.logs.isEmpty {
          Text("尚未执行任务").foregroundStyle(.secondary)
        }
        LabeledContent("总耗时", value: c.metrics.totalMS > 0 ? "\(c.metrics.totalMS) ms" : "—")
        LabeledContent("工具累计耗时", value: "\(c.metrics.toolMS) ms")
      }
      Section("模型请求") {
        LabeledContent("请求次数", value: String(c.metrics.requests))
        LabeledContent("总 Token", value: String(c.metrics.tokens))
        LabeledContent("最近首 Token 延迟", value: c.metrics.firstMS.map { "\($0) ms" } ?? "—")
        LabeledContent("最近完整响应", value: c.metrics.responseMS.map { "\($0) ms" } ?? "—")
      }
    }
    .formStyle(.grouped)
    .monospacedDigit()
  }

  private func openPrivacy(_ id: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + id) {
      NSWorkspace.shared.open(url)
    }
  }
}
