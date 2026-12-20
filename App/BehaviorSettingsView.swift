// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI

// Standalone SwiftUI component for behavior preferences (D06).
//
// - Native SwiftUI controls in the same Form / grouped style as SettingsViews.swift.
// - Uses only semantic colors and materials, so dark and light mode follow the system.
// - Does not modify SettingsViews.swift or the HUD. Codex mounts this view in the
//   settings scene and applies the persisted values where each behavior is implemented.
//
// Usage:
//   BehaviorSettingsView(preferences: AgentPreferences())

struct BehaviorSettingsView: View {
  @ObservedObject var preferences: AgentPreferences
  @AppStorage("skyflare.intro.finished") private var introFinished = false
  @State private var confirmReset = false

  var body: some View {
    Form {
      Section("新手引导") {
        Button("重新走一遍新手引导…") { confirmReset = true }
        Text("会重新显示新手引导流程，不影响模型、快捷键和系统权限。")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section("通用行为") {
        Toggle("任务完成时显示提示", isOn: $preferences.completionNotice)
        Text("任务结束后在悬浮条显示结果提示。")
          .font(.caption)
          .foregroundStyle(.secondary)
        Button("恢复默认值") {
          preferences.resetToDefaults()
        }
        .help("将全部行为偏好恢复为默认值")
        Text("仅恢复行为偏好，不影响 API、模型、权限与快捷键。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Section("操作速度") {
        Picker("操作速度", selection: $preferences.operationSpeed) {
          ForEach(OperationSpeed.allCases) { speed in
            Text(speed.title).tag(speed)
          }
        }
        Text(preferences.operationSpeed.detail)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Section("指针偏好") {
        Toggle("指针动画", isOn: $preferences.pointerAnimation)
        Text("关闭后跳过滑动动画，直接显示指针与动作标签。")
          .font(.caption)
          .foregroundStyle(.secondary)
        Picker("指针速度", selection: $preferences.pointerSpeed) {
          ForEach(PointerSpeed.allCases) { speed in
            Text(speed.title).tag(speed)
          }
        }
        Text(preferences.pointerSpeed.detail)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Section("HUD 偏好") {
        Toggle("HUD 自动收缩", isOn: $preferences.hudAutoCollapse)
        Text("空闲时自动收起为紧凑状态，重新悬停或聚焦时恢复。")
          .font(.caption)
          .foregroundStyle(.secondary)
        Picker("HUD 默认位置", selection: $preferences.hudDefaultPosition) {
          ForEach(HUDDefaultPosition.allCases) { position in
            Text(position.title).tag(position)
          }
        }
      }
      Section("语音偏好") {
        Toggle("语音反馈", isOn: $preferences.voiceFeedback)
        Text("任务完成或需要确认时播放语音提示，需要主程序接入本地语音输出。")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .confirmationDialog("重新开始新手引导？", isPresented: $confirmReset, titleVisibility: .visible) {
      Button("重新开始引导") {
        UserDefaults.standard.removeObject(forKey: "skyflare.onboarding.step")
        introFinished = false
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("会回到欢迎页；现有配置与系统授权保持不变。")
    }
  }
}
