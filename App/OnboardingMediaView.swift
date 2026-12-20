// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import AppKit
import AVFoundation

// MARK: - Media lookup

enum OnboardingMedia {
  static func url(_ name: String, _ ext: String) -> URL? {
    if let direct = Bundle.main.url(forResource: name, withExtension: ext) { return direct }
    return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "OnboardingMedia")
  }
  static func image(_ name: String) -> NSImage? {
    if let url = Bundle.main.url(forResource: name, withExtension: "jpg") ?? Bundle.main.url(forResource: name, withExtension: "png"),
      let image = NSImage(contentsOf: url) { return image }
    if let url = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: "OnboardingMedia")
      ?? Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "OnboardingMedia"),
      let image = NSImage(contentsOf: url) { return image }
    return NSImage(named: name)
  }
}

// MARK: - Sky backdrop & shared style

struct OnboardingSky: View {
  var body: some View {
    ZStack {
      LinearGradient(
        stops: [
          .init(color: Color(red: 0.043, green: 0.067, blue: 0.208), location: 0.03),
          .init(color: Color(red: 0.090, green: 0.114, blue: 0.302), location: 0.25),
          .init(color: Color(red: 0.333, green: 0.318, blue: 0.608), location: 0.50),
          .init(color: Color(red: 0.384, green: 0.302, blue: 0.565), location: 0.72),
          .init(color: Color(red: 0.741, green: 0.545, blue: 0.592), location: 0.95),
        ], startPoint: .top, endPoint: .bottom)
      Canvas { ctx, size in
        // Deterministic soft stars; no per-frame work.
        for index in 0..<90 {
          let seed = Double(index) * 12.9898
          let x = abs(sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1) * size.width
          let y = abs(sin(seed * 1.7) * 24634.6345).truncatingRemainder(dividingBy: 1) * size.height * 0.7
          let radius = 0.6 + (abs(sin(seed * 2.3)) * 1.1)
          let alpha = 0.16 + abs(cos(seed * 0.7)) * 0.34
          ctx.fill(
            Path(ellipseIn: CGRect(x: x, y: y, width: radius * 2, height: radius * 2)),
            with: .color(.white.opacity(alpha)))
        }
      }
      RadialGradient(
        colors: [Color(red: 0.98, green: 0.72, blue: 0.62).opacity(0.28), .clear],
        center: .init(x: 0.5, y: 1.0), startRadius: 10, endRadius: 560
      ).blendMode(.screen)
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
  }
}

struct OnboardingGlassCard<Content: View>: View {
  var padding: CGFloat = 22
  @ViewBuilder var content: Content
  var body: some View {
    content
      .padding(padding)
      .background {
        RoundedRectangle(cornerRadius: 26, style: .continuous)
          .fill(.white.opacity(0.075))
          .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
              .strokeBorder(
                LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.8))
      }
  }
}

struct OnboardingButtonStyle: ButtonStyle {
  var prominent = false
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, 20)
      .frame(minHeight: 40)
      .background {
        if prominent {
          Capsule().fill(
            Color(red: 0.36, green: 0.62, blue: 0.98)
              .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.4)
          )
        } else {
          Capsule().fill(.white.opacity(configuration.isPressed ? 0.2 : 0.1))
            .overlay(Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 1))
        }
      }
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .opacity(enabled ? 1 : 0.6)
      .contentShape(Capsule())
  }
}

struct OnboardingPageHeader: View {
  let title: String
  let subtitle: String
  var body: some View {
    VStack(spacing: 6) {
      Text(title)
        .font(.system(size: 28, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
      if !subtitle.isEmpty {
        Text(subtitle)
          .font(.system(size: 15))
          .foregroundStyle(.white.opacity(0.7))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// MARK: - Welcome

struct OnboardingWelcomePage: View {
  var begin: () -> Void
  var preview: () -> Void
  @AppStorage("skyflare.onboarding.videoMuted") private var muted = true
  @State private var videoURL: URL?
  @State private var failed = false

  var body: some View {
    VStack(spacing: 14) {
      ZStack(alignment: .topTrailing) {
        Group {
          if let videoURL, !failed {
            LoopingVideoView(url: videoURL, muted: muted) { failed = true }
          } else {
            WelcomeStillsFallback()
          }
        }
        .frame(width: 560, height: 369)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.38), radius: 24, y: 12)
        Button {
          muted.toggle()
        } label: {
          Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(12)
        .accessibilityLabel(muted ? "开启欢迎视频声音" : "静音欢迎视频")
      }
      Text("欢迎使用 Skyflare")
        .font(.system(size: 34, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
        .padding(.top, 4)
      Text("说出或输入你的想法，让 Skyflare 帮你操作电脑。")
        .font(.system(size: 16))
        .foregroundStyle(.white.opacity(0.72))
        .multilineTextAlignment(.center)
      HStack(spacing: 12) {
        Button("先试一试") { preview() }
          .buttonStyle(OnboardingButtonStyle(prominent: false))
        Button("开始设置") { begin() }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .keyboardShortcut(.defaultAction)
      }
      .padding(.top, 2)
      Text("体验在本机运行，暂不需要授权。")
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.5))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task { await prepareVideo() }
  }

  private func prepareVideo() async {
    guard let url = OnboardingMedia.url("SkydiveWelcome", "mov") else {
      failed = true
      return
    }
    let asset = AVURLAsset(url: url)
    let playable = (try? await asset.load(.isPlayable)) ?? false
    if playable { videoURL = url } else { failed = true }
  }
}

struct LoopingVideoView: NSViewRepresentable {
  let url: URL
  let muted: Bool
  var onFailure: () -> Void = {}

  func makeCoordinator() -> Coordinator { Coordinator(onFailure: onFailure) }
  func makeNSView(context: Context) -> PlayerHostView {
    let view = PlayerHostView()
    view.configure(url: url, failure: context.coordinator.fail)
    view.player?.isMuted = muted
    return view
  }
  func updateNSView(_ nsView: PlayerHostView, context: Context) {
    nsView.player?.isMuted = muted
    context.coordinator.onFailure = onFailure
  }
  static func dismantleNSView(_ nsView: PlayerHostView, coordinator: Coordinator) {
    nsView.stop()
  }
  final class Coordinator {
    var onFailure: () -> Void
    init(onFailure: @escaping () -> Void) { self.onFailure = onFailure }
    func fail() {
      DispatchQueue.main.async { [weak self] in self?.onFailure() }
    }
  }
}

final class PlayerHostView: NSView {
  var player: AVQueuePlayer?
  private var looper: AVPlayerLooper?
  private var playerLayer: AVPlayerLayer?
  private var observer: NSObjectProtocol?
  private var loopStatus: NSKeyValueObservation?
  private var itemStatus: NSKeyValueObservation?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }
  required init?(coder: NSCoder) { nil }

  func configure(url: URL, failure: @escaping () -> Void) {
    stop()
    wantsLayer = true
    layer?.backgroundColor = NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.2, alpha: 1).cgColor
    let item = AVPlayerItem(url: url)
    let queue = AVQueuePlayer()
    queue.isMuted = true
    queue.automaticallyWaitsToMinimizeStalling = false
    looper = AVPlayerLooper(player: queue, templateItem: item)
    let layer = AVPlayerLayer(player: queue)
    layer.videoGravity = .resizeAspectFill
    layer.frame = bounds
    layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
    self.layer?.addSublayer(layer)
    playerLayer = layer
    player = queue
    observer = NotificationCenter.default.addObserver(
      forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main
    ) { [weak queue] note in
      guard let item = note.object as? AVPlayerItem, queue?.currentItem === item else { return }
      failure()
    }
    // A load/decode failure may occur before playback starts, without an end notification.
    loopStatus = looper?.observe(\.status, options: [.initial, .new]) { loop, _ in
      if loop.status == .failed { failure() }
    }
    itemStatus = queue.observe(\.currentItem?.status, options: [.initial, .new]) { player, _ in
      if player.currentItem?.status == .failed { failure() }
    }
    queue.play()
  }

  override func layout() {
    super.layout()
    playerLayer?.frame = bounds
  }

  func stop() {
    loopStatus = nil
    itemStatus = nil
    looper?.disableLooping()
    player?.pause()
    player?.removeAllItems()
    player = nil
    looper = nil
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    playerLayer?.removeFromSuperlayer()
    playerLayer = nil
  }
  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }
}

/// Falls back to the stills/contact sheet when HEVC playback is unavailable.
struct WelcomeStillsFallback: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var index = 0
  private let names = ["poster", "modeling", "listening", "door", "flight", "aircraft"]

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Color(red: 0.06, green: 0.085, blue: 0.21)
        if let image = OnboardingMedia.image(names[index % names.count]) {
          Image(nsImage: image).resizable().scaledToFill()
            .frame(width: geo.size.width, height: geo.size.height).clipped()
            .transition(.opacity)
        } else if let sheet = OnboardingMedia.image("ContactSheet") {
          Image(nsImage: sheet).resizable().scaledToFit().padding(10)
        } else {
          VStack(spacing: 8) {
            Image(systemName: "airplane").font(.system(size: 44)).foregroundStyle(.white.opacity(0.8))
            Text("欢迎使用 Skyflare").foregroundStyle(.white.opacity(0.8))
          }
        }
      }
      .animation(reduce ? nil : .easeInOut(duration: 0.5), value: index)
    }
    .task {
      guard !reduce else { return }
      while !Task.isCancelled {
        do { try await Task.sleep(nanoseconds: 2_700_000_000) } catch { break }
        if Task.isCancelled { break }
        index = (index + 1) % names.count
      }
    }
  }
}

// MARK: - Keyboard shortcut step

struct SystemShortcutGuard {
  /// Combinations owned by macOS that the recorder flags instead of saving.
  static let reserved: Set<String> = [
    "command+space", "option+command+escape", "command+control+q",
  ]
  /// Common menu equivalents that pass through so the user can still quit or close windows.
  static let passThrough: Set<String> = [
    "command+q", "command+w", "command+h", "command+m", "command+tab", "command+grave",
    "command+shift+3", "command+shift+4", "command+shift+5",
  ]
  static func isSystemReserved(_ combination: KeyCombination) -> Bool {
    reserved.contains(combination.canonicalString)
  }
}

enum OnboardingKeyboardLayout {
  static let size = CGSize(width: 1150, height: 530)
  private static let map: [UInt16: CGRect] = {
    var m: [UInt16: CGRect] = [:]
    m[53] = CGRect(x: 85, y: 76, width: 86, height: 61)  // esc
    let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
    for (index, code) in functionKeys.enumerated() {
      m[code] = CGRect(x: 180 + CGFloat(index) * 69, y: 76, width: 58, height: 61)
    }
    let rowY: [CGFloat] = [146, 214, 282, 351, 417]
    let rowH: CGFloat = 59
    m[50] = CGRect(x: 85, y: rowY[0], width: 76, height: rowH)  // ~
    let numbers: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]
    for (index, code) in numbers.enumerated() {
      m[code] = CGRect(x: 168 + CGFloat(index) * 67, y: rowY[0], width: 58, height: rowH)
    }
    m[51] = CGRect(x: 972, y: rowY[0], width: 98, height: rowH)  // delete
    m[48] = CGRect(x: 85, y: rowY[1], width: 76, height: rowH)  // tab
    let qwerty: [UInt16] = [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30]
    for (index, code) in qwerty.enumerated() {
      m[code] = CGRect(x: 168 + CGFloat(index) * 67, y: rowY[1], width: 58, height: rowH)
    }
    m[42] = CGRect(x: 972, y: rowY[1], width: 98, height: rowH)  // backslash
    m[57] = CGRect(x: 85, y: rowY[2], width: 76, height: rowH)  // caps
    let home: [UInt16] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39]
    for (index, code) in home.enumerated() {
      m[code] = CGRect(x: 168 + CGFloat(index) * 67, y: rowY[2], width: 58, height: rowH)
    }
    m[36] = CGRect(x: 905, y: rowY[2], width: 165, height: rowH)  // return
    m[56] = CGRect(x: 85, y: rowY[3], width: 116, height: rowH)  // left shift
    let bottomLetters: [UInt16] = [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]
    for (index, code) in bottomLetters.enumerated() {
      m[code] = CGRect(x: 210 + CGFloat(index) * 66, y: rowY[3], width: 56, height: rowH)
    }
    m[60] = CGRect(x: 868, y: rowY[3], width: 202, height: rowH)  // right shift
    m[63] = CGRect(x: 85, y: rowY[4], width: 78, height: rowH)  // globe / fn
    m[59] = CGRect(x: 168, y: rowY[4], width: 70, height: rowH)  // control
    m[58] = CGRect(x: 243, y: rowY[4], width: 70, height: rowH)  // option
    m[55] = CGRect(x: 318, y: rowY[4], width: 82, height: rowH)  // command
    m[49] = CGRect(x: 405, y: rowY[4], width: 285, height: rowH)  // space
    m[54] = CGRect(x: 700, y: rowY[4], width: 82, height: rowH)  // right command
    m[61] = CGRect(x: 787, y: rowY[4], width: 70, height: rowH)  // right option
    m[123] = CGRect(x: 866, y: rowY[4], width: 56, height: rowH)  // left
    m[126] = CGRect(x: 927, y: rowY[4], width: 56, height: rowH / 2)  // up
    m[125] = CGRect(x: 927, y: rowY[4] + rowH / 2, width: 56, height: rowH / 2)  // down
    m[124] = CGRect(x: 988, y: rowY[4], width: 56, height: rowH)  // right
    return m
  }()

  /// Normalized (0...1) rect inside the keyboard image for a hardware keyCode.
  static func normalizedRect(for keyCode: UInt16) -> CGRect? {
    guard let rect = map[keyCode] else { return nil }
    return CGRect(
      x: rect.minX / size.width, y: rect.minY / size.height,
      width: rect.width / size.width, height: rect.height / size.height)
  }
}

struct KeyboardShortcutPage: View {
  @ObservedObject var c: Control
  @State private var pressedKeys: Set<UInt16> = []
  @State private var pressedModifiers: KeyboardModifiers = []
  @State private var monitor: Any?
  @State private var message = ""
  @State private var isError = false
  @State private var current = KeyCombination(key: .space, modifiers: [.control])

  private var highlightedKeys: Set<UInt16> {
    var keys = pressedKeys
    if pressedModifiers.contains(.command) { keys.formUnion([55, 54]) }
    if pressedModifiers.contains(.option) { keys.formUnion([58, 61]) }
    if pressedModifiers.contains(.control) { keys.formUnion([59, 62]) }
    if pressedModifiers.contains(.shift) { keys.formUnion([56, 60]) }
    return keys
  }

  var body: some View {
    VStack(spacing: 14) {
      OnboardingPageHeader(
        title: "Skyflare 快捷键",
        subtitle: "按下你想用来唤出 Skyflare 的快捷键。")
      ZStack {
        if let image = OnboardingMedia.image("OnboardingKeyboard") {
          Image(nsImage: image).resizable().scaledToFit()
        } else {
          RoundedRectangle(cornerRadius: 16).fill(.white.opacity(0.08)).aspectRatio(1150.0 / 530.0, contentMode: .fit)
        }
        GeometryReader { geo in
          ForEach(Array(highlightedKeys), id: \.self) { code in
            if let rect = OnboardingKeyboardLayout.normalizedRect(for: code) {
              RoundedRectangle(cornerRadius: rect.width * geo.size.width * 0.18, style: .continuous)
                .fill(Color(red: 0.36, green: 0.62, blue: 0.98).opacity(0.62))
                .overlay(
                  RoundedRectangle(cornerRadius: rect.width * geo.size.width * 0.18, style: .continuous)
                    .strokeBorder(.white.opacity(0.8), lineWidth: 1.2))
                .frame(width: rect.width * geo.size.width, height: rect.height * geo.size.height)
                .position(x: rect.midX * geo.size.width, y: rect.midY * geo.size.height)
                .shadow(color: Color(red: 0.36, green: 0.62, blue: 0.98).opacity(0.65), radius: 9)
            }
          }
        }
        .allowsHitTesting(false)
      }
      .aspectRatio(1150.0 / 530.0, contentMode: .fit)
      .frame(maxWidth: 700)
      .shadow(color: .black.opacity(0.25), radius: 18, y: 8)

      HStack(spacing: 10) {
        Text("当前快捷键")
          .font(.caption).foregroundStyle(.white.opacity(0.6))
        Text(current.displayString)
          .font(.system(size: 14, weight: .semibold, design: .monospaced))
          .foregroundStyle(.white)
          .padding(.horizontal, 12).padding(.vertical, 5)
          .background(.white.opacity(0.12), in: Capsule())
        Spacer()
        Button("使用默认快捷键") {
          let fallback = ShortcutAction.activate.defaultShortcut
          if c.shortcuts.set(fallback, for: .activate) == nil {
            current = fallback
            message = "快捷键已设置为 \(fallback.displayString)。"
            isError = false
          }
        }
        .buttonStyle(OnboardingButtonStyle(prominent: false))
      }
      .frame(maxWidth: 700)

      Text(message.isEmpty ? "之后可以在设置中修改快捷键。" : message)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isError ? Color(red: 1, green: 0.62, blue: 0.55) : .white.opacity(0.72))
        .frame(minHeight: 18)
    }
    .onAppear {
      current = c.shortcuts.shortcut(for: .activate)
      startMonitor()
    }
    .onDisappear { stopMonitor() }
  }

  private func startMonitor() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
      handle(event)
    }
  }
  private func stopMonitor() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    pressedKeys = []
    pressedModifiers = []
  }

  private func handle(_ event: NSEvent) -> NSEvent? {
    switch event.type {
    case .flagsChanged:
      pressedModifiers = KeyboardModifiers(nsFlags: event.modifierFlags)
      let modifierKeys: Set<UInt16> = [54, 55, 56, 58, 59, 60, 61, 62, 63]
      pressedKeys = pressedKeys.filter { !modifierKeys.contains($0) }
      return event
    case .keyUp:
      pressedKeys.remove(event.keyCode)
      return event
    case .keyDown:
      if event.isARepeat { return nil }
      pressedKeys.insert(event.keyCode)
      let modifiers = KeyboardModifiers(nsFlags: event.modifierFlags)
      guard !modifiers.intersection([.command, .control, .option]).isEmpty else { return event }
      guard let combination = KeyCombination(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
      else { return event }
      if SystemShortcutGuard.passThrough.contains(combination.canonicalString) { return event }
      if combination == ShortcutPreferences.reservedEmergencyStop
        || SystemShortcutGuard.isSystemReserved(combination)
      {
        message = "\(combination.displayString) 已被占用，请选择其他快捷键。"
        isError = true
        return nil
      }
      if let conflict = c.shortcuts.conflict(for: combination, action: .activate) {
        message = conflict.message
        isError = true
        return nil
      }
      if c.shortcuts.set(combination, for: .activate) == nil {
        current = combination
        message = "快捷键已设置为 \(combination.displayString)。"
        isError = false
      }
      return nil
    default:
      return event
    }
  }
}

// MARK: - Account / model step

struct OnboardingAccountPage: View {
  @ObservedObject var c: Control
  @State private var state: OnboardingAccountState = .signedOut
  @State private var detail = ""
  @State private var checking = false

  private var stateTitle: String {
    switch state {
    case .signedOut: return "连接模型"
    case .signingIn: return "正在保存配置"
    case .checking: return "正在检查模型"
    case .verified: return "模型已就绪"
    case .unavailable: return "无法验证模型"
    }
  }
  private var stateSubtitle: String {
    switch state {
    case .signedOut: return "Skyflare 使用你配置的模型接口进行决策。"
    case .signingIn: return "正在读取已保存的接口、模型和密钥…"
    case .checking: return "正在检查接口、模型名称和已保存的密钥。"
    case .verified: return "配置检查通过，请继续。"
    case .unavailable: return "可在下方修改，或继续并稍后配置。"
    }
  }
  private var badgeColor: Color {
    switch state {
    case .verified: return Color(red: 0.35, green: 0.85, blue: 0.52)
    case .unavailable: return Color.orange
    case .signedOut, .signingIn, .checking: return Color(red: 0.45, green: 0.67, blue: 0.98)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 14) {
        Image("HUDLogo").resizable().scaledToFit().frame(width: 54, height: 54)
          .padding(6)
          .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        VStack(alignment: .leading, spacing: 4) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(stateTitle)
              .font(.system(size: 24, weight: .semibold, design: .rounded))
              .foregroundStyle(.white)
            Spacer(minLength: 8)
            Text(state.badgeTitle)
              .font(.system(size: 11, weight: .semibold, design: .monospaced))
              .foregroundStyle(badgeColor)
              .padding(.horizontal, 10).padding(.vertical, 5)
              .background(badgeColor.opacity(0.15), in: Capsule())
          }
          Text(stateSubtitle)
            .font(.system(size: 13))
            .foregroundStyle(.white.opacity(0.68))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      ScrollView {
        ModelsSection(c: c)
          .padding(.horizontal, 4)
          .padding(.vertical, 6)
      }
      .frame(maxHeight: 320)
      .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 16, style: .continuous)
          .strokeBorder(.white.opacity(0.08), lineWidth: 1))
      HStack(spacing: 12) {
        Text("无需登录账号。Skyflare 检查本地保存的模型配置，仅在开始任务时发起请求。")
          .font(.system(size: 11))
          .foregroundStyle(.white.opacity(0.56))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        Button(checking ? "正在检查…" : (state == .verified ? "重新检查" : "检查配置")) {
          Task { await runCheck() }
        }
        .buttonStyle(OnboardingButtonStyle(prominent: true))
        .disabled(checking)
      }
      if !detail.isEmpty {
        Text(detail)
          .font(.system(size: 12))
          .foregroundStyle(state == .verified ? Color(red: 0.6, green: 0.95, blue: 0.72) : Color(red: 1, green: 0.78, blue: 0.55))
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task { await runCheck() }
  }

  @MainActor
  private func runCheck() async {
    guard !checking else { return }
    checking = true
    let defaults = UserDefaults.standard
    let enabled = defaults.bool(forKey: "enabled")
    let provider = ProviderPreset(rawValue: defaults.string(forKey: "provider") ?? "") ?? .deepseek
    let endpoint = (defaults.string(forKey: "endpoint") ?? provider.defaultBase)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let model = (defaults.string(forKey: "model") ?? provider.defaultModel)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !endpoint.isEmpty, !model.isEmpty else {
      state = .signedOut
      detail = "请在上方填写接口地址和模型名称，保存密钥后重新检查。也可以继续并稍后配置。"
      checking = false
      return
    }
    state = .signingIn
    try? await Task.sleep(nanoseconds: 280_000_000)
    state = .checking
    let config = Config(base: endpoint, model: model, provider: provider)
    do {
      let url = try config.endpoint()
      let local = ["127.0.0.1", "localhost"].contains(url.host)
      let optionalKey = provider == .ollama && local
      if !optionalKey { _ = try Vault.load(endpoint) }
      if enabled {
        state = .verified
        detail = "接口、模型和密钥已保存，实际请求仅在开始任务时发送。"
      } else {
        state = .signedOut
        detail = "接口、模型和密钥已就绪，请在上方开启「允许所有任务使用云端/本地模型决策」，然后重新检查。也可以继续并稍后配置。"
      }
    } catch {
      state = .unavailable
      detail = (error as? LocalizedError)?.errorDescription ?? "无法检查模型配置，请稍后重试。"
    }
    checking = false
  }
}

// MARK: - Microphone step

enum OnboardingCue {
  @MainActor private static var player: AVAudioPlayer?
  @MainActor static func play(_ name: String) {
    guard let url = OnboardingMedia.url(name, "caf") else { return }
    player = try? AVAudioPlayer(contentsOf: url)
    player?.play()
  }
}

struct OnboardingMicrophonePage: View {
  var continueWithoutVoice: () -> Void
  @State private var status = AVCaptureDevice.authorizationStatus(for: .audio)
  @State private var message = ""
  @State private var cueTask: Task<Void, Never>?

  private var isAuthorized: Bool {
    if case .authorized = status { return true }
    return false
  }
  private var primaryTitle: String {
    switch status {
    case .notDetermined: return "允许使用麦克风"
    case .authorized: return "试用语音提示"
    case .denied, .restricted: return "打开麦克风设置"
    @unknown default: return "暂不使用语音"
    }
  }

  var body: some View {
    VStack(spacing: 18) {
      ZStack {
        Circle()
          .fill(
            RadialGradient(
              colors: [Color(red: 0.45, green: 0.72, blue: 1).opacity(0.85), Color(red: 0.2, green: 0.36, blue: 0.85).opacity(0.35)],
              center: .center, startRadius: 4, endRadius: 74))
          .frame(width: 132, height: 132)
          .blur(radius: 1)
        Circle().fill(.white.opacity(0.09)).frame(width: 118, height: 118)
          .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1))
        Image(systemName: isAuthorized ? "waveform" : "mic.fill")
          .font(.system(size: 42, weight: .medium))
          .foregroundStyle(.white)
      }
      .frame(height: 138)
      OnboardingPageHeader(
        title: "使用语音与 Skyflare 交流",
        subtitle: "通过语音向电脑发出指令。")
      Text(statusText)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(isAuthorized ? Color(red: 0.6, green: 0.95, blue: 0.72) : .white.opacity(0.7))
        .multilineTextAlignment(.center)
        .frame(minHeight: 20)
      if !message.isEmpty {
        Text(message)
          .font(.system(size: 13))
          .foregroundStyle(.white.opacity(0.82))
          .padding(.horizontal, 14).padding(.vertical, 7)
          .background(.white.opacity(0.1), in: Capsule())
      }
      VStack(spacing: 10) {
        Button(primaryTitle) { primaryAction() }
          .buttonStyle(OnboardingButtonStyle(prominent: true))
          .disabled(isAuthorized && status != .authorized)
        Button("暂不使用语音") { continueWithoutVoice() }
          .buttonStyle(OnboardingButtonStyle(prominent: false))
      }
      .padding(.top, 2)
      Text("你可以稍后在系统设置中启用语音。只有按下麦克风按钮或语音快捷键时才会使用麦克风。")
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.5))
        .multilineTextAlignment(.center)
        .frame(maxWidth: 460)
    }
    .onAppear { status = AVCaptureDevice.authorizationStatus(for: .audio) }
    .onDisappear { cueTask?.cancel() }
  }

  private var statusText: String {
    switch status {
    case .authorized: return "麦克风权限已开启。"
    case .denied, .restricted: return "使用语音需要麦克风权限。"
    case .notDetermined: return "使用语音需要麦克风权限。"
    @unknown default: return "使用语音需要麦克风权限。"
    }
  }

  private func primaryAction() {
    switch status {
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .audio) { granted in
        DispatchQueue.main.async {
          status = AVCaptureDevice.authorizationStatus(for: .audio)
          message = granted ? "麦克风已就绪。" : "请允许麦克风访问以使用语音。"
        }
      }
    case .authorized:
      OnboardingCue.play("start")
      message = "正在聆听…（仅为示例提示）"
      cueTask?.cancel()
      cueTask = Task { @MainActor in
        try? await Task.sleep(nanoseconds: 850_000_000)
        if Task.isCancelled { return }
        OnboardingCue.play("end")
        message = "麦克风已就绪。"
      }
    case .denied, .restricted:
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
        NSWorkspace.shared.open(url)
      }
    @unknown default:
      break
    }
  }
}

// MARK: - Finish, checkmark, parachute and launcher transition

struct ReadyCheckmark: View, Animatable {
  var progress: Double
  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }
  var body: some View {
    GeometryReader { geo in
      let w = geo.size.width, h = geo.size.height
      Path { path in
        path.move(to: CGPoint(x: w * 0.16, y: h * 0.52))
        path.addLine(to: CGPoint(x: w * 0.41, y: h * 0.77))
        path.addLine(to: CGPoint(x: w * 0.86, y: h * 0.22))
      }
      .trim(from: 0, to: CGFloat(max(0.001, min(1, progress))))
      .stroke(
        Color(red: 0.4, green: 0.9, blue: 0.55),
        style: StrokeStyle(lineWidth: max(5, w * 0.09), lineCap: .round, lineJoin: .round))
      .shadow(color: Color(red: 0.4, green: 0.9, blue: 0.55).opacity(0.5 * progress), radius: 10)
    }
  }
}

/// Lightweight Canvas parachute (7 gold/red cells) used as the optional finale visual.
struct ParachuteCanopyView: View {
  var descent: Double = 0
  var body: some View {
    Canvas { ctx, size in
      let w = size.width, h = size.height
      let canopyRect = CGRect(x: w * 0.12, y: h * 0.02 + descent * h * 0.08, width: w * 0.76, height: h * 0.42)
      let cells = 7
      let cellWidth = canopyRect.width / CGFloat(cells)
      for index in 0..<cells {
        let x = canopyRect.minX + CGFloat(index) * cellWidth
        var cell = Path()
        cell.move(to: CGPoint(x: x, y: canopyRect.maxY))
        cell.addQuadCurve(
          to: CGPoint(x: x + cellWidth, y: canopyRect.maxY),
          control: CGPoint(x: x + cellWidth / 2, y: canopyRect.minY - 10))
        cell.closeSubpath()
        let gold = index.isMultiple(of: 2)
        let color = gold
          ? Color(red: 1, green: 0.79, blue: 0.16)
          : Color(red: 0.97, green: 0.23, blue: 0.1)
        ctx.fill(cell, with: .linearGradient(
          Gradient(colors: [color.opacity(0.95), color.opacity(0.62)]),
          startPoint: CGPoint(x: x, y: canopyRect.minY),
          endPoint: CGPoint(x: x, y: canopyRect.maxY)))
        ctx.stroke(cell, with: .color(.black.opacity(0.18)), lineWidth: 0.8)
      }
      // Suspension lines to a small payload icon anchor.
      let anchor = CGPoint(x: w * 0.5, y: h * 0.86)
      for index in stride(from: 0, through: cells, by: 2) {
        let x = canopyRect.minX + CGFloat(index) * cellWidth
        var line = Path()
        line.move(to: CGPoint(x: x, y: canopyRect.maxY - 2))
        line.addLine(to: anchor)
        ctx.stroke(line, with: .color(.white.opacity(0.32)), lineWidth: 0.9)
      }
    }
  }
}

struct OnboardingFinishPage: View {
  @ObservedObject var c: Control
  var open: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var drawn = false
  @State private var landed = false

  var body: some View {
    VStack(spacing: 14) {
      ZStack {
        ParachuteCanopyView(descent: landed ? 0.4 : 0.0)
          .frame(width: 250, height: 170)
          .opacity(0.95)
        ReadyCheckmark(progress: drawn ? 1 : 0)
          .frame(width: 58, height: 58)
          .padding(16)
          .background(.white.opacity(0.1), in: Circle())
          .overlay(Circle().strokeBorder(.white.opacity(0.24), lineWidth: 1))
          .offset(y: 18)
      }
      .frame(height: 186)
      Text("Skyflare 已准备就绪")
        .font(.system(size: 36, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
      HStack(spacing: 8) {
        Text("按下")
          .foregroundStyle(.white.opacity(0.68))
        Text(c.shortcuts.shortcut(for: .activate).displayString)
          .font(.system(size: 16, weight: .semibold, design: .monospaced))
          .foregroundStyle(.white)
          .padding(.horizontal, 12).padding(.vertical, 5)
          .background(.white.opacity(0.14), in: Capsule())
          .overlay(Capsule().strokeBorder(.white.opacity(0.24), lineWidth: 1))
        Text("启动 Skyflare。")
          .foregroundStyle(.white.opacity(0.68))
      }
      .font(.system(size: 15))
      Text("你可以稍后在设置中修改快捷键。⇧⌘Esc 可随时停止任务。")
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.52))
      Button("打开 Skyflare") { open() }
        .buttonStyle(OnboardingButtonStyle(prominent: true))
        .keyboardShortcut(.defaultAction)
        .padding(.top, 4)
    }
    .onAppear {
      if reduce {
        drawn = true
        landed = true
      } else {
        withAnimation(.easeOut(duration: 0.65)) { landed = true }
        withAnimation(.easeOut(duration: 0.5).delay(0.2)) { drawn = true }
      }
    }
  }
}

struct OpeningLauncherPage: View {
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var landed = false
  var body: some View {
    VStack(spacing: 18) {
      Spacer()
      Text("正在打开 Skyflare…")
        .font(.system(size: 24, weight: .semibold, design: .rounded))
        .foregroundStyle(.white)
      ZStack(alignment: .bottom) {
        VStack(spacing: 7) {
          HStack(spacing: 12) {
            Image("HUDLogo").resizable().scaledToFit().frame(width: 28, height: 28)
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.16)).frame(width: 190, height: 30)
              .overlay(alignment: .leading) {
                Text("随时准备就绪…").font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).padding(.leading, 12)
              }
          }
          Capsule().fill(.white.opacity(0.16)).frame(width: 190, height: 6)
          Capsule().fill(.white.opacity(0.12)).frame(width: 120, height: 5)
        }
        .offset(y: 14)
        Group {
          if let cursor = OnboardingMedia.image("LauncherCursor") {
            Image(nsImage: cursor).resizable().scaledToFit().frame(width: 264, height: 264)
              .frame(width: 88, height: 88).clipped()
          } else {
            Image("HUDLogo").resizable().scaledToFit().frame(width: 88, height: 88)
          }
        }
          .offset(y: landed ? -38 : -190)
          .scaleEffect(landed ? 0.42 : 1)
          .opacity(landed ? 0.92 : 1)
          .shadow(color: Color(red: 0.78, green: 0.95, blue: 0.21).opacity(0.45), radius: 18)
      }
      .frame(height: 230)
      Text("正在启动悬浮栏和主窗口。")
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.55))
      Spacer()
    }
    .onAppear {
      withAnimation(reduce ? nil : .easeInOut(duration: 0.65)) { landed = true }
    }
  }
}
