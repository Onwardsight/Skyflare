// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// A static family of ink contours folds around the original translucent mark.
/// The displacement envelope vanishes at both margins. No idle render loop.
struct FlareHorizon: View {
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    ZStack {
      Canvas { context, size in
        let dark = scheme == .dark
        let pigment = dark ? Color(nsColor: SkyMotion.lime) : Color(red: 0.36, green: 0.51, blue: 0.06)
        for index in 0..<34 {
          let v = Double(index) / 33
          var path = Path()
          for n in 0...160 {
            let t = Double(n) / 160
            let envelope = pow(sin(.pi * t), 1.3)
            let fold = sin(t * 3.4 * .pi + v * 2.1) * 0.24
            let wave = (v - 0.5) * 0.32 + fold + cos(t * 6 * .pi - v) * 0.08
            let point = CGPoint(x: size.width * t, y: size.height * (0.55 + envelope * wave))
            if n == 0 { path.move(to: point) } else { path.addLine(to: point) }
          }
          context.stroke(path, with: .color(pigment.opacity(0.08 + v * 0.21)), lineWidth: 0.65)
        }
      }
      .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing))
      Image("HUDLogo").resizable().interpolation(.high).scaledToFit().frame(width: 100, height: 100)
    }
    .frame(height: 130).accessibilityHidden(true).allowsHitTesting(false)
  }
}

/// A single, interruptible intro. SwiftUI interpolates one time coordinate rather than
/// starting independent timers for the ribbons, mark and wordmark.
struct FlareWelcome: View {
  @Environment(\.accessibilityReduceMotion) private var systemReduced
  @State private var landed = false
  @State private var drift = 0.0
  @State private var started = false
  @State private var visible = false
  var begin: () -> Void
  var preview: () -> Void
  /// Optional overrides for direct-run test hosts. The live app follows the system setting
  /// and waits until its window is really on screen and the app is active before playing.
  var reduceMotion: Bool? = nil
  var waitsForVisibleActivation = true
  private var reduced: Bool { reduceMotion ?? systemReduced }

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 0)
      FlareArrival(progress: reduced || landed ? 1 : 0)
      Spacer(minLength: 22)
      HStack(spacing: 14) {
        Button("本机体验", action: preview).buttonStyle(.bordered)
        Button(action: begin) {
          Text("开始设置").font(SkyMotion.reading(15).weight(.medium)).foregroundStyle(.black)
            .frame(width: 124, height: 42).background(Color(nsColor: SkyMotion.lime), in: Capsule())
        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
      }.controlSize(.extraLarge)
      Text("本机体验无需授权，也不会调用模型。")
        .font(SkyMotion.reading(12)).foregroundStyle(.secondary)
        .padding(.top, 14).padding(.bottom, 44)
    }
    .background {
      FlareSky(opening: reduced || landed ? 1 : 0, drift: reduced ? 0 : drift)
        .ignoresSafeArea()
    }
    .background {
      WelcomeWindowProbe { visible = $0 }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
    .onContinuousHover { phase in
      guard !reduced else { return }
      let next: Double
      switch phase {
      case .active(let location): next = max(-1, min(1, (location.x - 300) / 300))
      case .ended: next = 0
      }
      guard abs(drift - next) > 0.045 || (next == 0 && drift != 0) else { return }
      withAnimation(SkyMotion.settle) { drift = next }
    }
    .onAppear {
      if reduced { landed = true }
      if !waitsForVisibleActivation { playOnce() }
    }
    .onChange(of: visible) { _, onScreen in if onScreen { playOnce() } }
    .onChange(of: reduced) { _, still in if still { landed = true } }
  }

  /// Plays the intro once, only after the window is first actually visible to the user.
  private func playOnce() {
    guard !reduced, !started else { return }
    started = true
    withAnimation(.linear(duration: SkyMotion.arrival)) { landed = true }
  }
}

/// Reports whether the hosting window is on screen, unoccluded, and the app is active.
/// Observes window/app notifications only; no polling or display link is created.
private struct WelcomeWindowProbe: NSViewRepresentable {
  let onChange: (Bool) -> Void
  func makeNSView(context: Context) -> Probe {
    let probe = Probe()
    probe.onChange = onChange
    return probe
  }
  func updateNSView(_ probe: Probe, context: Context) {
    probe.onChange = onChange
    probe.refresh()
  }
  final class Probe: NSView {
    var onChange: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var last: Bool?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observe()
    }
    private func observe() {
      observers.forEach(NotificationCenter.default.removeObserver)
      observers.removeAll()
      guard let window else {
        notify(false)
        return
      }
      let center = NotificationCenter.default
      for name in [
        NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
        NSWindow.didDeminiaturizeNotification, NSWindow.didBecomeKeyNotification,
      ] {
        observers.append(
          center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
          })
      }
      for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
        observers.append(
          center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
          })
      }
      refresh()
    }
    func refresh() {
      // macOS 27 no longer reports NSWindow.OcclusionState.visible for normal windows
      // (observed raw value 8192), so visibility is taken from isVisible/isMiniaturized.
      let live =
        window?.isVisible == true && !(window?.isMiniaturized ?? true) && NSApp.isActive
      notify(live)
    }
    private func notify(_ value: Bool) {
      guard last != value else { return }
      last = value
      let handler = onChange
      DispatchQueue.main.async { handler?(value) }
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
  }
}

struct FlareArrival: View, Animatable {
  @Environment(\.colorScheme) private var scheme
  var progress: Double
  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  private func ease(_ start: Double, _ end: Double) -> Double {
    let x = min(1, max(0, (progress - start) / (end - start)))
    return x * x * x * (10 + x * (-15 + 6 * x))
  }

  var body: some View {
    let gather = ease(0, 0.8)
    let mark = ease(0.12, 0.69)
    let title = ease(0.32, 0.76)
    let caption = ease(0.48, 0.98)
    VStack(spacing: 0) {
      ZStack {
        ribbons(gather: gather)
        Image("HUDLogo").resizable().interpolation(.high).scaledToFit()
          .frame(width: 154, height: 154)
          .rotationEffect(.degrees(-24 * (1 - mark)))
          .scaleEffect(0.54 + 0.46 * mark + 0.045 * sin(.pi * ease(0.4, 0.9)))
          .opacity(0.18 + mark * 0.82)
      }.frame(height: 242).accessibilityHidden(true)
      Text("Skyflare").font(.custom("GoogleSansText-Medium", size: 48))
        .tracking(-1.6).opacity(title).offset(y: 13 * (1 - title))
      Text("告诉我你想做什么，随时都能接手。")
        .font(SkyMotion.reading(17)).foregroundStyle(.secondary)
        .padding(.top, 10).opacity(caption).offset(y: 9 * (1 - caption))
    }
  }

  private func ribbons(gather: Double) -> some View {
    let dark = scheme == .dark
    let ink = dark ? Color(nsColor: SkyMotion.lime) : Color(red: 0.39, green: 0.58, blue: 0.01)
    let sweep = ease(0.02, 0.94)
    return Canvas { ctx, size in
      let center = CGPoint(x: size.width / 2, y: size.height / 2)
      for side in [-1.0, 1.0] {
        for i in 0..<38 {
          let f = Double(i) / 37
          let wave = (f - 0.5) * 120
          let reach = size.width / 2 + 12
          var line = Path()
          line.move(to: CGPoint(x: center.x + side * reach, y: center.y + side * (wave - 35)))
          line.addCurve(to: center,
            control1: CGPoint(x: center.x + side * reach * 0.55,
                              y: center.y + side * (145 - 170 * f) * (1.35 - gather * 0.35)),
            control2: CGPoint(x: center.x + side * (98 + wave),
                              y: center.y + side * (wave - 68 + 105 * (1 - gather))))
          let front = min(1, 0.05 + sweep * 1.3 - f * 0.18)
          if front > 0 {
            ctx.stroke(line.trimmedPath(from: 0, to: front),
                       with: .color(ink.opacity(0.07 + f * 0.20)), lineWidth: 0.72)
            if front < 1 && i.isMultiple(of: 6) {
              ctx.stroke(line.trimmedPath(from: max(0, front - 0.08), to: front),
                         with: .color(ink.opacity(0.85)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
          }
        }
      }
    }
  }
}

/// Layered, finite light fields. The pointer only steers the upper atmosphere.
/// All paths and stops live in normalized coordinates, independent of backing scale.
/// The opaque base and the dot texture are separate static layers; only the light field
/// itself is animatable, so SwiftUI does not rebuild the 1196-dot path on every frame.
private struct FlareSky: View {
  @Environment(\.colorScheme) private var scheme
  var opening: Double
  var drift: Double
  var body: some View {
    let dark = scheme == .dark
    let lime = Color(nsColor: SkyMotion.lime)
    let mint = Color(red: 0.27, green: 0.88, blue: 0.66)
    let pine = Color(red: 0.03, green: 0.29, blue: 0.22)
    let base = dark ? Color(red: 0.07, green: 0.09, blue: 0.08) : Color(red: 0.995, green: 1, blue: 0.98)
    ZStack(alignment: .topLeading) {
      base
      FlareSkyField(opening: opening, drift: drift, dark: dark, base: base, lime: lime, mint: mint, pine: pine)
      FlareSkyDots(dark: dark, lime: lime, pine: pine)
    }
    .clipped().allowsHitTesting(false).accessibilityHidden(true)
  }
}

private struct FlareSkyField: View, Animatable {
  var opening: Double
  var drift: Double
  let dark: Bool
  let base: Color
  let lime: Color
  let mint: Color
  let pine: Color
  var animatableData: AnimatablePair<Double, Double> {
    get { AnimatablePair(opening, drift) }
    set { opening = newValue.first; drift = newValue.second }
  }
  var body: some View {
    let t = opening
    Canvas { ctx, size in
      let w = size.width, h = size.height
      func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: w * x, y: h * y) }
      func pool(_ x: Double, _ y: Double, _ r: Double, _ tone: Color, _ opacity: Double) {
        // The gradient reaches zero alpha at endRadius; clipping the fill to that circle
        // keeps the same pixels while avoiding a full-screen gradient pass for each pool.
        let center = point(x, y)
        let radius = w * r
        let circle = Path(
          ellipseIn: CGRect(
            x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        ctx.fill(
          circle,
          with: .radialGradient(
            Gradient(colors: [tone.opacity(opacity), tone.opacity(0)]),
            center: center, startRadius: 0, endRadius: radius))
      }
      let shift = drift * 0.065
      pool(0.1 + shift, 0.03, 0.64, dark ? pine : mint, dark ? 0.76 : 0.53)
      pool(0.96 + shift, -0.08, 0.73, lime, dark ? 0.43 : 0.9)
      pool(0.38 + shift + t * 0.18, 0.26, 0.42, lime, dark ? 0.21 : 0.55)
      // A fan of narrow penumbras from a common source off the top edge.
      for i in 0..<18 {
        let f = Double(i) / 17
        let source = 0.84 + shift + 0.16 * (1 - t)
        let x = -0.7 + f * 1.95 + (1 - t) * 0.52 + shift
        var ray = Path()
        ray.move(to: point(source, -0.3))
        ray.addLine(to: point(x, 0.64))
        ray.addLine(to: point(x + 0.03 + 0.15 * pow(sin(f * 12), 2), 0.64))
        ray.closeSubpath()
        let alpha = (dark ? 0.09 : 0.25) * (0.6 + 0.4 * cos(f * 23 + t * 6))
        ctx.fill(ray, with: .linearGradient(Gradient(colors: [.white.opacity(alpha), .white.opacity(0)]),
          startPoint: point(0,0), endPoint: point(0,0.56)))
      }
      for i in 0..<3 {
        let k = Double(i)
        let edge = 0.37 + k * 0.055 + (1 - t) * 0.13
        var band = Path()
        band.move(to: point(0,edge - 0.13))
        band.addCurve(to: point(1,edge - 0.22),
          control1: point(0.35 + shift, edge + 0.22 - 0.1 * t),
          control2: point(0.62 + shift, edge - 0.18 + k * 0.09))
        band.addLine(to: point(1,1))
        band.addLine(to: point(0,1))
        band.closeSubpath()
        ctx.fill(band, with: .linearGradient(Gradient(colors: [base.opacity(0.28), base]),
          startPoint: point(0,edge - 0.12), endPoint: point(0,0.60)))
      }
      pool(0.5, 0.34, 0.23, dark ? mint : .white, dark ? 0.12 : 0.92)
    }
  }
}

private struct FlareSkyDots: View {
  let dark: Bool
  let lime: Color
  let pine: Color
  var body: some View {
    Canvas { ctx, _ in
      var dots = Path()
      for row in 0..<23 {
        for col in 0..<52 {
          let r = max(0, 0.98 - Double(row) * 0.035 - Double(col) * 0.011)
          if r > 0.18 {
            dots.addEllipse(in: CGRect(x: Double(col * 5), y: Double(row * 5), width: 2*r, height: 2*r))
          }
        }
      }
      ctx.fill(dots, with: .color((dark ? lime : pine).opacity(0.25)))
    }.frame(width: 260, height: 116)
  }
}
