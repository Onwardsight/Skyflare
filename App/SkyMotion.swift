// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import QuartzCore

enum SkyMotion {
  static let lime = NSColor(srgbRed: 0.78, green: 0.95, blue: 0.21, alpha: 1)
  static let settle = Animation.interpolatingSpring(mass: 1, stiffness: 390, damping: 38, initialVelocity: 0)
  static let fade = Animation.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.18)
  static let flight = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.18, 1)
  static let arrival = 1.55
  static let dockDuration = 0.38
  static func reading(_ size: CGFloat) -> Font {
    NSFont(name: "OPPO Sans 4.0", size: size).map { Font($0) } ?? .system(size: size)
  }
}

/// One-shot frame clock. A new flight replaces the old one, even inside a frame callback.
@MainActor final class SkyFrames: NSObject {
  private var link: CADisplayLink?
  private var render: ((TimeInterval) -> Bool)?
  var isActive: Bool { link != nil }
  func stop() {
    link?.invalidate()
    link = nil
    render = nil
  }
  func start(on screen: NSScreen?, render: @escaping (TimeInterval) -> Bool) {
    stop()
    guard let screen else { _ = render(.infinity); return }
    self.render = render
    let link = screen.displayLink(target: self, selector: #selector(frame(_:)))
    self.link = link
    link.add(to: .main, forMode: .common)
  }
  @objc private func frame(_ sender: CADisplayLink) {
    guard link === sender else { return }
    if render?(sender.targetTimestamp) != true, link === sender { stop() }
  }
}
