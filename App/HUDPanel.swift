// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AppKit
import SwiftUI

/// Retain the panel in the host. The host owns execution and publishes task state here.
@MainActor final class HUDViewModel: ObservableObject {
  @Published var input = ""
  @Published var phase: ComposerPhase = .idle
  @Published var listening = false
  var voice: () -> Void = {}
  var clear: () -> Void = {}
  var dismiss: () -> Void = {}
  @Published var mode: RunMode = .drive
  @Published var running = false
  @Published var paused = false
  @Published var status = "就绪"
  @Published var logs: [String] = []
  @Published var manualAnnotate = false
  @Published var logsExpanded = false
  @Published var expandedWidth = false
  /// Compact mid-task requirement entry shown while a task is running.
  @Published var adding = false
  @Published var addition = ""
  var onInputChange: (String) -> Void = { _ in }
  var onRun: (String, RunMode) -> Void = { _, _ in }
  var onStop: () -> Void = {}
  var onTogglePause: () -> Void = {}
  var onAddRequirement: (String) -> Bool = { _ in false }
  var onSettings: () -> Void = {}
  var onManualAnnotate: (Bool) -> Void = { _ in }
  var onModeChange: (RunMode) -> Void = { _ in }

  func submit() {
    if running {
      onStop()
      return
    }
    let goal = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !goal.isEmpty else { return }
    if manualAnnotate { setManual(false) }
    onRun(goal, mode)
  }
  func setManual(_ enabled: Bool) {
    guard manualAnnotate != enabled else { return }
    manualAnnotate = enabled
    onManualAnnotate(enabled)
  }
}

@MainActor final class HUDPanel: NSPanel {
  typealias ViewModel = HUDViewModel
  let viewModel: HUDViewModel
  /// The host supplies the input binding separately because HUDActions.submit has no arguments.
  convenience init(actions: HUDActions, onInputChange: @escaping (String) -> Void) {
    self.init()
    bind(actions: actions, onInputChange: onInputChange)
  }
  func bind(actions: HUDActions, onInputChange: @escaping (String) -> Void) {
    viewModel.onInputChange = onInputChange
    viewModel.onRun = { text, mode in
      onInputChange(text)
      actions.setMode(mode)
      actions.submit()
    }
    viewModel.onModeChange = actions.setMode
    viewModel.onManualAnnotate = { _ in actions.toggleManualAnnotate() }
    viewModel.voice = actions.toggleVoice
    viewModel.clear = actions.clearMarks
    viewModel.onStop = actions.stop
    viewModel.onTogglePause = actions.togglePause
    viewModel.onAddRequirement = actions.addRequirement
    viewModel.onSettings = actions.openSettings
  }
  func update(_ state: HUDStateSnapshot) {
    let vm = viewModel
    if vm.input != state.input { vm.input = state.input }
    let phase = ComposerPhase.resolve(state)
    if vm.phase != phase {
      vm.phase = phase
      NSApp.dockTile.badgeLabel = state.running
        ? (state.awaitingApproval ? "?" : state.paused ? "Ⅱ" : "•") : nil
    }
    vm.listening = state.listening
    vm.running = state.running
    vm.paused = state.paused
    vm.status = state.listening ? "正在聆听" : state.status
    vm.logs = Array(state.logs.suffix(60))
    vm.mode = state.mode
    vm.manualAnnotate = state.manualAnnotate
    if !state.running {
      vm.adding = false
      vm.addition = ""
    }
  }
  private var anchor: CGPoint?
  private var positioned: Bool { anchor != nil }
  func dragHUD(_ event: NSEvent) {
    performDrag(with: event)
    anchor = CGPoint(x: frame.midX, y: frame.maxY)
    resize(preferred)
  }
  private var preferred = CGSize(width: 536, height: 58)
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  convenience init() { self.init(viewModel: HUDViewModel()) }
  init(viewModel: HUDViewModel) {
    self.viewModel = viewModel
    super.init(
      contentRect: NSRect(x: 0, y: 0, width: 536, height: 58),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    acceptsMouseMovedEvents = true
    animationBehavior = .none
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    isMovableByWindowBackground = false
    title = "Skyflare"
    let host = NSHostingView(
      rootView: HUDContent(
        model: viewModel,
        resize: { [weak self] h in
          self?.resize(h)
        }))
    host.sizingOptions = []
    viewModel.dismiss = { [weak self] in self?.hide() }
    contentView = host
    NotificationCenter.default.addObserver(
      self, selector: #selector(displaysChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }
  private var targetScreen: NSScreen? {
    if positioned, let screen { return screen }
    return NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
  }
  @objc private func displaysChanged() { resize(preferred) }
  private func resize(_ size: CGSize) {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
      let display = targetScreen
    else { return }
    preferred = size
    let safe = display.visibleFrame.insetBy(dx: 5, dy: 5)
    let w = min(ceil(size.width), safe.width)
    let h = min(ceil(size.height), safe.height)
    if anchor == nil { anchor = CGPoint(x: safe.midX, y: safe.maxY) }
    let x = (anchor?.x ?? safe.midX) - w / 2
    let top = anchor?.y ?? safe.maxY
    let next = NSRect(
      x: min(max(x, safe.minX), safe.maxX - w),
      y: min(max(top - h, safe.minY), safe.maxY - h), width: w, height: h)
    if frame != next {
      setFrame(next, display: true)
      invalidateShadow()
    }
  }
  func show() {
    guard !isVisible else { return }
    alphaValue = 1
    resize(preferred)
    if HUDMinimizeAnimator.shared.animateRestore(to: self) { return }
    orderFrontRegardless()
  }
  func hide() {
    viewModel.setManual(false)
    if viewModel.listening { viewModel.voice() }
    makeFirstResponder(nil)
    if HUDMinimizeAnimator.shared.animateMinimize(from: self) { return }
    orderOut(nil)
  }
  func toggle() { if isVisible { hide() } else { show() } }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53,
      (firstResponder as? NSTextView)?.hasMarkedText() != true
    {
      cancelOperation(nil)
      return
    }
    super.sendEvent(event)
  }
  override func cancelOperation(_ sender: Any?) {
    if viewModel.running {
      viewModel.onStop()
    } else if viewModel.manualAnnotate {
      viewModel.setManual(false)
    } else {
      hide()
    }
  }
  override func close() {
    viewModel.setManual(false)
    super.close()
  }
}

private struct HUDMaterial: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .hudWindow
    v.blendingMode = .behindWindow
    v.state = .active
    v.wantsLayer = true
    v.layer?.cornerCurve = .continuous
    v.layer?.cornerRadius = 18
    v.layer?.masksToBounds = true
    return v
  }
  func updateNSView(_ v: NSVisualEffectView, context: Context) {
    v.material = context.environment.colorScheme == .dark ? .hudWindow : .popover
  }
}

private struct HUDGrip: NSViewRepresentable {
  final class Grip: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { (window as? HUDPanel)?.dragHUD(event) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
  }
  func makeNSView(context: Context) -> Grip {
    let v = Grip()
    v.toolTip = "拖动悬浮栏"
    return v
  }
  func updateNSView(_ v: Grip, context: Context) {}
}
struct Frost: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var opaque
  @Environment(\.colorScheme) private var scheme
  var radius: CGFloat
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content.background {
      if opaque {
        shape.fill(Color(nsColor: .windowBackgroundColor))
      } else if #available(macOS 26, *) {
        shape.fill(.clear).glassEffect(.regular, in: shape)
      } else {
        HUDMaterial().clipShape(shape)
      }
    }.overlay {
      shape.strokeBorder(
        LinearGradient(
          colors: [
            .white.opacity(scheme == .dark ? 0.32 : 0.92),
            .primary.opacity(0.13),
          ], startPoint: .top, endPoint: .bottom), lineWidth: 0.6
      )
      .allowsHitTesting(false)
    }
  }
}

private struct ThinkingDots: View {
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduced)) { tick in
      Canvas { ctx, _ in
        let time = tick.date.timeIntervalSinceReferenceDate * 5
        for i in 0..<9 {
          let col = Double(i % 3), row = Double(i / 3)
          let wave = reduced ? 1 : 0.62 + 0.38 * cos(time - col * 1.1 - row * 0.6)
          let dot = CGRect(x: 1 + col * 4, y: 1 + row * 4, width: 2.6, height: 2.6)
          ctx.fill(Path(ellipseIn: dot), with: .color(.primary.opacity(wave)))
        }
      }
    }.frame(width: 12, height: 12).accessibilityHidden(true)
  }
}

private struct Beacon: View {
  @Environment(\.accessibilityReduceMotion) var still
  var body: some View {
    TimelineView(.animation(minimumInterval: 1 / 24, paused: still)) { time in
      let phase = still ? 0 : sin(time.date.timeIntervalSinceReferenceDate * 3)
      Image("HUDLogo")
        .renderingMode(.original)
        .resizable()
        .interpolation(.high)
        .scaledToFit()
        // The transparent margin surrounds the glass edge on all four sides.
        .frame(width: 65, height: 65)
        .frame(width: 55, height: 55)
        .rotationEffect(.degrees(phase * 5))
        .scaleEffect(1 + phase * 0.027)
    }.accessibilityHidden(true)
  }
}

struct HUDContent: View {
  @ObservedObject var model: HUDViewModel
  let resize: (CGSize) -> Void
  var rehearsal = false
  @Environment(\.accessibilityReduceMotion) var still
  @FocusState private var focused: Bool
  @State private var hovering = false
  @State private var tools = false
  @State private var notice = ""
  private var empty: Bool { model.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  private var animation: Animation? { still ? nil : SkyMotion.settle }
  private var status: String {
    if model.phase == .awaitingApproval { return "等待确认" }
    if model.paused { return "已暂停" }
    if model.status == "执行中" { return "正在执行" }
    return model.status
  }
  private func submitAddition() {
    let text = model.addition.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    if model.onAddRequirement(text) {
      model.addition = ""
      model.adding = false
    }
  }
  var body: some View {
    VStack(spacing: 5) {
      if model.running {
        VStack(spacing: -6) {
          Beacon().overlay(HUDGrip()).zIndex(1)
          if model.adding {
            HStack(spacing: 6) {
              TextField("向当前任务追加要求…", text: $model.addition)
                .textFieldStyle(.plain).font(.system(size: 12))
                .frame(width: 220).onSubmit { submitAddition() }
                .accessibilityLabel("追加要求内容")
              Button(action: submitAddition) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 16))
              }
              .disabled(model.addition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              .help("追加到当前任务").accessibilityLabel("提交追加要求")
              Button {
                model.adding = false
                model.addition = ""
              } label: {
                Image(systemName: "xmark.circle").font(.system(size: 13)).foregroundStyle(.secondary)
              }.help("取消追加").accessibilityLabel("取消追加")
              Button(action: model.onStop) {
                Image(systemName: "stop.circle.fill").font(.system(size: 17))
              }.accessibilityLabel("停止").help("停止任务")
            }.padding(.horizontal, 12).frame(height: 32).modifier(Frost(radius: 16))
          } else {
            HStack(spacing: 6) {
              if model.phase == .thinking && !model.paused { ThinkingDots() }
              Button {
                model.logsExpanded.toggle()
              } label: {
                Text(status).contentTransition(.opacity).font(SkyMotion.reading(12).weight(.medium)).lineLimit(1)
                  .frame(
                    width: min(
                      190,
                      ceil(
                        (status as NSString).size(withAttributes: [
                          .font: NSFont.systemFont(ofSize: 12, weight: .semibold)
                        ]).width) + 10))
              }.help("查看任务记录")
              Button(action: model.onTogglePause) {
                Image(systemName: model.paused ? "play.fill" : "pause.fill")
                  .font(.system(size: 9, weight: .semibold)).frame(width: 21, height: 22)
                  .contentShape(Rectangle())
              }.help(model.paused ? "继续任务" : "暂停任务").accessibilityLabel(
                model.paused ? "继续任务" : "暂停任务")
              Button {
                model.adding = true
              } label: {
                Image(systemName: "plus.bubble").font(.system(size: 11)).frame(width: 21, height: 22)
                  .contentShape(Rectangle())
              }.help("向当前任务追加要求").accessibilityLabel("向当前任务追加要求")
              Button(action: model.onStop) {
                Image(systemName: "stop.fill").font(.system(size: 7)).foregroundStyle(.background)
                  .frame(width: 17, height: 17).background(.primary, in: Circle())
              }.help("停止任务 ⇧⌘Esc").accessibilityLabel("停止")
            }.padding(.leading, 11).padding(.trailing, 6).frame(height: 29)
              .modifier(Frost(radius: 15))
          }
        }.transition(.scale(scale: 0.82, anchor: .top).combined(with: .opacity))
      } else {
        editor.transition(.scale(scale: 0.72, anchor: .top).combined(with: .opacity))
        if tools || model.manualAnnotate { controls }
        if !notice.isEmpty && !model.logsExpanded {
          Button {
            model.logsExpanded = true
          } label: {
            Text(notice).font(.callout).lineLimit(2).padding(.horizontal, 12).padding(.vertical, 6)
          }.modifier(Frost(radius: 15))
        }
      }
      if model.logsExpanded { logView }
    }.buttonStyle(.plain)
      .padding(7).fixedSize()
      .onGeometryChange(for: CGSize.self) {
        $0.size
      } action: { value in
        DispatchQueue.main.async { resize(value) }
      }
      .animation(animation, value: model.running)
      .animation(animation, value: tools)
      .animation(animation, value: model.expandedWidth)
      .animation(animation, value: model.input.count)
      .animation(animation, value: model.logsExpanded)
      .animation(animation, value: model.adding)
      .animation(animation, value: model.phase)
      .animation(still ? nil : SkyMotion.fade, value: notice)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .onChange(of: model.running) { _, running in
        if running {
          focused = false
          tools = false
          model.logsExpanded = false
        }
      }
      .task(id: model.status) {
        notice = ""
        guard !model.running, model.status != "就绪", !model.listening else { return }
        notice = model.status + (["未完成", "未配置", "语音不可用"].contains(model.status) ? " · 查看记录" : "")
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        notice = ""
      }
  }
  private var editor: some View {
    HStack(spacing: 4) {
      if rehearsal {
        Text(model.input).font(SkyMotion.reading(14)).frame(maxWidth: .infinity, alignment: .leading)
      } else {
      TextField(
        "想让 Skyflare 做什么？",
        text: Binding(
          get: { model.input },
          set: {
            model.input = $0
            model.onInputChange($0)
          }), axis: .vertical
      )
      .textFieldStyle(.plain).font(.system(size: 13.5, weight: .medium))
      .lineLimit(1...6).focused($focused).accessibilityLabel("任务指令")
      .onSubmit { if !model.running { model.submit() } }
      Button {
        model.expandedWidth.toggle()
      } label: {
        Image(systemName: model.expandedWidth ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
          .font(.system(size: 11))
          .frame(width: 21, height: 25).contentShape(Rectangle())
      }.help(model.expandedWidth ? "收窄输入条" : "加宽输入条").accessibilityLabel("切换输入条宽度")
      if hovering || focused || tools || model.manualAnnotate || model.mode != .drive {
        Button {
          tools.toggle()
        } label: {
          Image(systemName: tools ? "chevron.up" : "ellipsis")
            .frame(width: 21, height: 25).contentShape(Rectangle())
        }.help("模式、批注、记录与设置").accessibilityLabel("更多工具")
      }
      Button(action: model.voice) {
        Group {
          if !model.listening, let mic = OnboardingMedia.image("composer-mic") {
            Image(nsImage: mic).renderingMode(.template).resizable().scaledToFit()
              .frame(width: 18, height: 18)
          } else {
            Image(systemName: model.listening ? "stop.circle.fill" : "mic")
          }
        }
          .font(.system(size: 15)).foregroundStyle(model.listening ? Color.red : Color.secondary)
          .frame(width: 24, height: 26).contentShape(Rectangle())
      }.accessibilityLabel(model.listening ? "停止听写" : "语音输入").help(
        model.listening ? "停止听写" : "语音输入")
      }
      if !empty {
        Button(action: model.submit) {
          Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
            .foregroundStyle(.background).frame(width: 24, height: 24).background(
              .primary, in: Circle())
        }.keyboardShortcut(.return, modifiers: .command).help("执行 ⌘↩").accessibilityLabel("执行")
      }
    }.padding(.leading, 16).padding(.trailing, empty ? 8 : 7).padding(.vertical, 7)
      .frame(width: model.expandedWidth ? 680 : min(620, 374 + CGFloat(model.input.count) * 5)).frame(minHeight: 44)
      .modifier(Frost(radius: 19))
      .overlay {
        RoundedRectangle(cornerRadius: 19).stroke(
          Color(nsColor: SkyMotion.lime), lineWidth: focused ? 2 : 0
        )
        .allowsHitTesting(false)
      }
      .overlay(alignment: .leading) { HUDGrip().frame(width: 14, height: 22) }
      .overlay(alignment: .topLeading) {
        if !rehearsal && (focused || hovering) {
          Button(action: model.dismiss) {
            Group {
              if let dismiss = OnboardingMedia.image("composer-dismiss") {
                Image(nsImage: dismiss).renderingMode(.template).resizable().scaledToFit()
              } else {
                Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
              }
            }
            .foregroundStyle(.secondary).frame(width: 20, height: 20)
          }.modifier(Frost(radius: 10)).offset(x: -5, y: -5).accessibilityLabel("隐藏悬浮窗")
        }
      }
      .onHover { hovering = $0 }
      .animation(animation, value: focused)
  }
  private var controls: some View {
    HStack(spacing: 9) {
      Picker(
        "模式",
        selection: Binding(
          get: { model.mode },
          set: {
            model.mode = $0
            model.onModeChange($0)
          })
      ) {
        Text("执行").tag(RunMode.drive)
        Text("引导").tag(RunMode.guide)
        Text("预演").tag(RunMode.dryRun)
      }.labelsHidden().pickerStyle(.segmented).controlSize(.small).frame(width: 174)
      Button {
        model.setManual(!model.manualAnnotate)
      } label: {
        Image(systemName: model.manualAnnotate ? "checkmark.circle.fill" : "pencil.tip")
          .foregroundStyle(model.manualAnnotate ? Color.accentColor : .primary)
      }.accessibilityLabel(model.manualAnnotate ? "结束批注" : "手动批注").help(
        model.manualAnnotate ? "结束批注" : "手动批注 · 左键水墨，右键擦除")
      Button(action: model.clear) { Image(systemName: "eraser") }.help("清除标记").accessibilityLabel(
        "清除标记")
      Button {
        model.logsExpanded.toggle()
      } label: {
        Image(systemName: "list.bullet")
      }
      .help("任务记录").accessibilityLabel("任务记录")
      Button {
        model.setManual(false)
        model.onSettings()
      } label: {
        Image(systemName: "gearshape")
      }
      .help("设置").accessibilityLabel("设置")
    }.padding(.horizontal, 12).frame(height: 36).modifier(Frost(radius: 18))
  }
  private var logView: some View {
    VStack(spacing: 5) {
      HStack {
        Text("任务记录").bold()
        Spacer()
        Button {
          model.logsExpanded = false
        } label: {
          Image(systemName: "xmark")
        }.accessibilityLabel("收起记录")
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 5) {
          if model.logs.isEmpty { Text("尚无操作记录").foregroundStyle(.secondary) }
          ForEach(Array(model.logs.suffix(18).enumerated()), id: \.offset) { _, entry in
            Text(entry).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)
      }.defaultScrollAnchor(.bottom).frame(height: 100)
    }.font(.callout).padding(12).frame(width: model.expandedWidth ? 680 : min(620, 374 + CGFloat(model.input.count) * 5)).modifier(Frost(radius: 18))
  }
}
