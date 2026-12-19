// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

/// Non-activating floating approval card so confirming never steals focus from the target app.
@MainActor final class ApprovalPanel: NSPanel {
  private var timerTask: Task<Void, Never>?
  private var onDecision: ((Bool) -> Void)?

  init() {
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 420, height: 156),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 3)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  func present(detail: String, timeoutSeconds: Int = 15, anchorPanel: NSPanel?, onDecision: @escaping (Bool) -> Void) {
    dismiss()
    self.onDecision = onDecision
    let model = ApprovalCardModel(detail: detail, remaining: timeoutSeconds)
    let view = ApprovalCardView(
      model: model,
      onDeny: { [weak self] in self?.finish(false) },
      onAllow: { [weak self] in self?.finish(true) }
    )
    let host = NSHostingView(rootView: view)
    contentView = host
    let size = host.fittingSize
    let frameSize = NSSize(width: max(380, size.width), height: max(140, size.height))
    position(size: frameSize, below: anchorPanel)
    orderFrontRegardless()

    timerTask = Task { [weak self] in
      for sec in stride(from: timeoutSeconds - 1, through: 0, by: -1) {
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        guard let self else { return }
        model.remaining = sec
      }
      self?.finish(false)
    }
  }

  func dismiss() {
    timerTask?.cancel()
    timerTask = nil
    onDecision = nil
    orderOut(nil)
  }

  private func finish(_ allowed: Bool) {
    let cb = onDecision
    dismiss()
    cb?(allowed)
  }

  private func position(size: NSSize, below anchorPanel: NSPanel?) {
    let screen = anchorPanel?.screen ?? NSScreen.main ?? NSScreen.screens.first
    guard let safe = screen?.visibleFrame.insetBy(dx: 12, dy: 12) else { return }
    let x: CGFloat
    let y: CGFloat
    if let anchor = anchorPanel, anchor.isVisible {
      x = min(max(anchor.frame.midX - size.width / 2, safe.minX), safe.maxX - size.width)
      y = max(safe.minY, anchor.frame.minY - size.height - 10)
    } else {
      x = safe.midX - size.width / 2
      y = safe.maxY - size.height - 24
    }
    setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
  }
}

@MainActor private final class ApprovalCardModel: ObservableObject {
  let detail: String
  @Published var remaining: Int
  init(detail: String, remaining: Int) {
    self.detail = detail
    self.remaining = remaining
  }
}

private struct ApprovalCardView: View {
  @ObservedObject var model: ApprovalCardModel
  let onDeny: () -> Void
  let onAllow: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("确认这一步操作", systemImage: "hand.tap")
          .font(.headline)
        Spacer()
        Text("\(model.remaining)s 后跳过")
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Text(model.detail)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(4)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 10) {
        Spacer()
        Button("跳过", action: onDeny)
          .buttonStyle(.bordered)
        Button("允许", action: onAllow)
          .buttonStyle(.borderedProminent)
      }
    }
    .padding(14)
    .frame(width: 400)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(.white.opacity(0.24), lineWidth: 1)
    )
  }
}
