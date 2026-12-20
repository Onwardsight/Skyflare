// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import CoreGraphics
import Foundation

// Native "ink cursor" foundation recovered from Skydive's client layer:
// - CursorTrajectory plans smooth, timed pointer travel (quadratic curve + smoothstep).
// - InkTrail keeps a short, time-decaying trail of cursor samples.
// - InkRibbon turns sampled points into a tapered brush/ink outline.
//
// All types here are pure geometry/timing; AppKit rendering and event posting live in
// App/Overlay.swift, Core/MouseInput.swift and Core/ComputerUse.swift.

/// Speed presets mirroring Skydive's deliberate / balanced / fast pointer modes.
/// The point-per-second figures are Skyflare reference values, not extracted constants.
enum CursorSpeedPreset: String, CaseIterable, Sendable {
  case deliberate, balanced, fast

  var pointsPerSecond: CGFloat {
    switch self {
    case .deliberate: return 650
    case .balanced: return 1250
    case .fast: return 2800
    }
  }
}

/// A planned pointer movement from A to B. The path is a quadratic Bezier whose control
/// point is offset perpendicularly from the midpoint, producing a gentle arc. Progress is
/// eased with smoothstep so start and arrival are soft.
struct CursorTrajectory: Equatable, Sendable {
  static let minimumDuration: TimeInterval = 0.10
  static let maximumDuration: TimeInterval = 0.85

  let from: CGPoint
  let control: CGPoint
  let to: CGPoint
  let duration: TimeInterval
  /// True when the destination is reached immediately (no animation frames).
  let immediate: Bool

  /// Plans a move using a speed preset. Very fast moves (>= immediateThreshold points/s)
  /// are marked immediate, matching Skydive's "fast moves immediately" guidance.
  static func plan(
    from: CGPoint, to: CGPoint, speed: CGFloat = CursorSpeedPreset.balanced.pointsPerSecond,
    curve: CGFloat = 0.17, immediateThreshold: CGFloat = 2400,
    maximumDuration: TimeInterval = CursorTrajectory.maximumDuration
  ) -> CursorTrajectory {
    guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite,
      speed.isFinite, curve.isFinite, immediateThreshold.isFinite, maximumDuration.isFinite
    else { return .immediate(at: from) }
    let delta = CGPoint(x: to.x - from.x, y: to.y - from.y)
    let distance = hypot(delta.x, delta.y)
    guard distance > 0.01 else { return .immediate(at: to) }
    if speed <= 0 || speed >= immediateThreshold {
      return CursorTrajectory(from: from, control: to, to: to, duration: 0, immediate: true)
    }
    let raw = TimeInterval(distance / speed)
    let bounded = min(max(raw, minimumDuration), max(minimumDuration, maximumDuration))
    return plan(from: from, to: to, duration: bounded, curve: curve)
  }

  /// Plans a move with an explicit duration. Overlay uses this to keep the existing
  /// user-configurable pointer-speed multipliers.
  static func plan(
    from: CGPoint, to: CGPoint, duration: TimeInterval, curve: CGFloat = 0.17
  ) -> CursorTrajectory {
    guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite,
      duration.isFinite, curve.isFinite
    else { return .immediate(at: from) }
    let delta = CGPoint(x: to.x - from.x, y: to.y - from.y)
    let distance = hypot(delta.x, delta.y)
    guard distance > 0.01 else { return .immediate(at: to) }
    guard duration > 0 else {
      return CursorTrajectory(from: from, control: to, to: to, duration: 0, immediate: true)
    }
    let bend = min(100, distance * max(0, curve))
    let unitX = delta.x / max(1, distance)
    let unitY = delta.y / max(1, distance)
    let control = CGPoint(
      x: (from.x + to.x) / 2 + unitY * bend, y: (from.y + to.y) / 2 - abs(unitX) * bend)
    return CursorTrajectory(from: from, control: control, to: to, duration: duration, immediate: false)
  }

  static func immediate(at point: CGPoint) -> CursorTrajectory {
    CursorTrajectory(from: point, control: point, to: point, duration: 0, immediate: true)
  }

  /// Eased progress in 0...1 for an elapsed time in seconds.
  func progress(at elapsed: TimeInterval) -> CGFloat {
    guard !immediate, duration > 0 else { return 1 }
    guard elapsed.isFinite else { return elapsed > 0 ? 1 : 0 }
    let t = min(1, max(0, elapsed / duration))
    // Quintic easing gives zero velocity and acceleration at both endpoints.
    return CGFloat(t * t * t * (10 + t * (-15 + t * 6)))
  }

  /// Pointer position at an elapsed time in seconds.
  func point(at elapsed: TimeInterval) -> CGPoint {
    if immediate || duration <= 0 { return to }
    let u = progress(at: elapsed)
    let inv = 1 - u
    return CGPoint(
      x: inv * inv * from.x + 2 * inv * u * control.x + u * u * to.x,
      y: inv * inv * from.y + 2 * inv * u * control.y + u * u * to.y)
  }

  /// Samples excluding the starting point and including the destination. For an immediate
  /// move the result is a single destination sample.
  func samples(fps: Double = 60) -> [CGPoint] {
    guard !immediate, duration > 0, fps.isFinite, fps > 0 else { return [to] }
    let count = max(1, Int((duration * min(fps, 240)).rounded(.up)))
    return (1...count).map { index in
      point(at: duration * Double(index) / Double(count))
    }
  }

  /// Position, velocity and acceleration at an elapsed time. The quintic ease gives zero
  /// velocity and acceleration at both endpoints, so the derivative is continuous inside
  /// the flight and reaches rest exactly at arrival.
  func state(at elapsed: TimeInterval) -> CursorSample {
    guard !immediate, duration > 0, elapsed.isFinite else {
      return CursorSample(position: immediate ? to : from, velocity: .zero, acceleration: .zero)
    }
    let clamped = min(1, max(0, elapsed / duration))
    let t = clamped
    let s = t * t * t * (10 + t * (-15 + 6 * t))
    let ds = 30 * t * t * (1 - t) * (1 - t) / duration
    let dds = 60 * t * (1 - t) * (1 - 2 * t) / (duration * duration)
    let u = CGFloat(s), du = CGFloat(ds), ddu = CGFloat(dds)
    let position = point(at: elapsed)
    let first = CGPoint(
      x: 2 * (1 - u) * (control.x - from.x) + 2 * u * (to.x - control.x),
      y: 2 * (1 - u) * (control.y - from.y) + 2 * u * (to.y - control.y))
    let second = CGPoint(
      x: 2 * (to.x - 2 * control.x + from.x), y: 2 * (to.y - 2 * control.y + from.y))
    return CursorSample(
      position: position,
      velocity: CGPoint(x: first.x * du, y: first.y * du),
      acceleration: CGPoint(
        x: second.x * du * du + first.x * ddu, y: second.y * du * du + first.y * ddu))
  }
  func velocity(at elapsed: TimeInterval) -> CGPoint { state(at: elapsed).velocity }
  func acceleration(at elapsed: TimeInterval) -> CGPoint { state(at: elapsed).acceleration }
}

/// Position/velocity/acceleration sample used by flights and the cursor state machine.
struct CursorSample: Equatable, Sendable {
  var position: CGPoint
  var velocity: CGPoint
  var acceleration: CGPoint
}

/// A redirect that starts with the cursor's current velocity and acceleration and settles
/// at the new target with zero velocity and acceleration (quintic Hermite interpolation).
/// Mid-flight target changes therefore keep position, velocity and acceleration continuous
/// instead of restarting from rest at the current point.
struct CursorRedirect: Equatable, Sendable {
  let from: CGPoint
  let to: CGPoint
  let startVelocity: CGPoint
  let startAcceleration: CGPoint
  let duration: TimeInterval
  let immediate: Bool

  static func plan(
    from: CGPoint, to: CGPoint, startVelocity: CGPoint, startAcceleration: CGPoint,
    duration: TimeInterval
  ) -> CursorRedirect {
    let numbers = [
      from.x, from.y, to.x, to.y, startVelocity.x, startVelocity.y,
      startAcceleration.x, startAcceleration.y, CGFloat(duration),
    ]
    guard numbers.allSatisfy({ $0.isFinite }), duration > 0 else { return .immediate(at: to) }
    let still = hypot(startVelocity.x, startVelocity.y) < 1
      && hypot(startAcceleration.x, startAcceleration.y) < 1
    if hypot(to.x - from.x, to.y - from.y) < 0.01 && still { return .immediate(at: to) }
    return CursorRedirect(
      from: from, to: to, startVelocity: startVelocity, startAcceleration: startAcceleration,
      duration: duration, immediate: false)
  }
  static func immediate(at point: CGPoint) -> CursorRedirect {
    CursorRedirect(
      from: point, to: point, startVelocity: .zero, startAcceleration: .zero, duration: 0,
      immediate: true)
  }

  func state(at elapsed: TimeInterval) -> CursorSample {
    guard !immediate, duration > 0, elapsed.isFinite else {
      return CursorSample(position: to, velocity: .zero, acceleration: .zero)
    }
    let u = min(1, max(0, elapsed / duration))
    let u2 = u * u, u3 = u2 * u, u4 = u3 * u, u5 = u4 * u
    let t = CGFloat(u), d = CGFloat(duration)
    // Quintic Hermite basis for (p0, v0, a0, p1, v1=0, a1=0).
    let h0 = 1 - 10 * u3 + 15 * u4 - 6 * u5
    let h1 = u - 6 * u3 + 8 * u4 - 3 * u5
    let h2 = 0.5 * u2 - 1.5 * u3 + 1.5 * u4 - 0.5 * u5
    let h3 = 10 * u3 - 15 * u4 + 6 * u5
    let dh0 = -30 * u2 + 60 * u3 - 30 * u4
    let dh1 = 1 - 18 * u2 + 32 * u3 - 15 * u4
    let dh2 = u - 4.5 * u2 + 6 * u3 - 2.5 * u4
    let dh3 = 30 * u2 - 60 * u3 + 30 * u4
    let ddh0 = -60 * t + 180 * u2 - 120 * u3
    let ddh1 = -36 * t + 96 * u2 - 60 * u3
    let ddh2 = 1 - 9 * t + 18 * u2 - 10 * u3
    let ddh3 = 60 * t - 180 * u2 + 120 * u3
    let k0 = CGFloat(h0), k1 = CGFloat(h1) * d, k2 = CGFloat(h2) * d * d, k3 = CGFloat(h3)
    let position = CGPoint(
      x: from.x * k0 + startVelocity.x * k1 + startAcceleration.x * k2 + to.x * k3,
      y: from.y * k0 + startVelocity.y * k1 + startAcceleration.y * k2 + to.y * k3)
    let velocity = CGPoint(
      x: (from.x * CGFloat(dh0) + startVelocity.x * CGFloat(dh1) * d
        + startAcceleration.x * CGFloat(dh2) * d * d + to.x * CGFloat(dh3)) / d,
      y: (from.y * CGFloat(dh0) + startVelocity.y * CGFloat(dh1) * d
        + startAcceleration.y * CGFloat(dh2) * d * d + to.y * CGFloat(dh3)) / d)
    let acceleration = CGPoint(
      x: (from.x * CGFloat(ddh0) + startVelocity.x * CGFloat(ddh1) * d
        + startAcceleration.x * CGFloat(ddh2) * d * d + to.x * CGFloat(ddh3)) / (d * d),
      y: (from.y * CGFloat(ddh0) + startVelocity.y * CGFloat(ddh1) * d
        + startAcceleration.y * CGFloat(ddh2) * d * d + to.y * CGFloat(ddh3)) / (d * d))
    return CursorSample(position: position, velocity: velocity, acceleration: acceleration)
  }
  func point(at elapsed: TimeInterval) -> CGPoint { state(at: elapsed).position }
  func velocity(at elapsed: TimeInterval) -> CGPoint { state(at: elapsed).velocity }
  func acceleration(at elapsed: TimeInterval) -> CGPoint { state(at: elapsed).acceleration }
}

/// Pointer gesture drawn by the overlay. Dragging keeps the button held while the cursor
/// travels; pressing is a momentary down gesture such as a click.
enum CursorGesture: String, Equatable, Sendable {
  case pointing, pressing, dragging
}

struct CursorMotionFrame: Equatable, Sendable {
  var position: CGPoint
  var velocity: CGPoint
  var acceleration: CGPoint
  var gesture: CursorGesture
  var inFlight: Bool
  var target: CGPoint?
  var speed: CGFloat { hypot(velocity.x, velocity.y) }
}

/// Stateful cursor flight planner used by the overlay. A new target while moving is handed
/// to CursorRedirect with the current velocity/acceleration, so retargeting never invents a
/// stop at the old intermediate point. Finished flights rest with zero velocity.
struct CursorMotion: Sendable {
  private(set) var position: CGPoint
  private(set) var velocity: CGPoint = .zero
  private(set) var acceleration: CGPoint = .zero
  private(set) var gesture: CursorGesture
  private(set) var target: CGPoint?
  private(set) var inFlight = false
  private enum Flight {
    case idle
    case smooth(CursorTrajectory)
    case redirect(CursorRedirect)
  }
  private var flight: Flight = .idle
  private var startedAt: TimeInterval = 0
  private var lastStep: TimeInterval?

  init(at point: CGPoint, gesture: CursorGesture = .pointing) {
    position = point
    self.gesture = gesture
    target = point
  }

  mutating func setGesture(_ next: CursorGesture) {
    gesture = next
  }

  /// Retargets from the current position. When a flight is still active the new flight
  /// starts from the current state (continuous position, velocity and acceleration);
  /// otherwise a smooth trajectory is planned from rest.
  mutating func retarget(
    to point: CGPoint, at time: TimeInterval, duration: TimeInterval, curve: CGFloat = 0.17
  ) {
    guard point.x.isFinite, point.y.isFinite, time.isFinite else { cancel(); return }
    let current = step(to: time)
    target = point
    if !duration.isFinite || duration <= 0 {
      position = point
      velocity = .zero
      acceleration = .zero
      flight = .idle
      inFlight = false
      startedAt = time
      return
    }
    if current.inFlight {
      let next = CursorRedirect.plan(
        from: position, to: point, startVelocity: velocity,
        startAcceleration: acceleration, duration: duration)
      if next.immediate {
        position = point
        velocity = .zero
        acceleration = .zero
        flight = .idle
        inFlight = false
      } else {
        flight = .redirect(next)
        inFlight = true
        startedAt = time
      }
    } else {
      let next = CursorTrajectory.plan(from: position, to: point, duration: duration, curve: curve)
      if next.immediate {
        position = point
        velocity = .zero
        acceleration = .zero
        flight = .idle
        inFlight = false
      } else {
        flight = .smooth(next)
        inFlight = true
        velocity = .zero
        acceleration = .zero
        startedAt = time
      }
    }
    lastStep = time
  }

  @discardableResult
  mutating func step(to time: TimeInterval) -> CursorMotionFrame {
    guard time.isFinite else { return frame }
    let clock = max(time, lastStep ?? time)
    lastStep = clock
    let elapsed = max(0, clock - startedAt)
    switch flight {
    case .idle:
      velocity = .zero
      acceleration = .zero
    case .smooth(let path):
      let sample = path.state(at: elapsed)
      position = sample.position
      velocity = sample.velocity
      acceleration = sample.acceleration
      if path.immediate || elapsed >= path.duration {
        position = path.to
        velocity = .zero
        acceleration = .zero
        flight = .idle
        inFlight = false
      }
    case .redirect(let path):
      let sample = path.state(at: elapsed)
      position = sample.position
      velocity = sample.velocity
      acceleration = sample.acceleration
      if path.immediate || elapsed >= path.duration {
        position = path.to
        velocity = .zero
        acceleration = .zero
        flight = .idle
        inFlight = false
      }
    }
    return frame
  }

  var frame: CursorMotionFrame {
    CursorMotionFrame(
      position: position, velocity: velocity, acceleration: acceleration, gesture: gesture,
      inFlight: inFlight, target: target)
  }

  mutating func snap(to point: CGPoint) {
    position = point
    velocity = .zero
    acceleration = .zero
    target = point
    flight = .idle
    inFlight = false
    lastStep = nil
  }

  mutating func cancel() {
    velocity = .zero
    acceleration = .zero
    flight = .idle
    inFlight = false
    target = nil
    lastStep = nil
  }
}

/// Time-decayed trail of recent pointer samples. It is intentionally small and value-typed
/// so UI views can own one without locks.
struct InkTrail: Equatable, Sendable {
  struct Sample: Equatable, Sendable {
    let point: CGPoint
    let time: TimeInterval
  }

  let capacity: Int
  let lifetime: TimeInterval
  let minimumSpacing: CGFloat
  private(set) var samples: [Sample] = []

  init(capacity: Int = 42, lifetime: TimeInterval = 0.36, minimumSpacing: CGFloat = 0.75) {
    self.capacity = min(512, max(2, capacity))
    self.lifetime = lifetime.isFinite ? max(0.05, min(10, lifetime)) : 0.36
    self.minimumSpacing = minimumSpacing.isFinite ? max(0, minimumSpacing) : 0.75
  }

  var count: Int { samples.count }
  var isEmpty: Bool { samples.isEmpty }
  var newest: Sample? { samples.last }

  /// Appends a sample. Non-finite points and points closer than minimumSpacing to the last
  /// sample are ignored. Time moving backwards clears the old trail first.
  @discardableResult
  mutating func append(_ point: CGPoint, at time: TimeInterval) -> Bool {
    guard point.x.isFinite, point.y.isFinite, time.isFinite else { return false }
    if let last = samples.last {
      if time < last.time {
        samples.removeAll(keepingCapacity: true)
      } else if hypot(point.x - last.point.x, point.y - last.point.y) < minimumSpacing {
        return false
      }
    }
    samples.append(Sample(point: point, time: time))
    prune(now: time)
    if samples.count > capacity {
      samples.removeFirst(samples.count - capacity)
    }
    return true
  }

  mutating func prune(now: TimeInterval) {
    guard now.isFinite else { return }
    samples.removeAll { now - $0.time > lifetime }
  }

  mutating func clear() { samples.removeAll(keepingCapacity: true) }

  /// Samples still alive at the given time, oldest first.
  func liveSamples(at now: TimeInterval) -> [Sample] {
    guard now.isFinite else { return samples }
    return samples.filter { now - $0.time <= lifetime && $0.time <= now + 0.000_001 }
  }

  func points(at now: TimeInterval) -> [CGPoint] { liveSamples(at: now).map(\.point) }
}

/// Brush geometry shared by the live agent-cursor trail and manual ink annotations.
enum InkRibbon {
  enum WidthProfile: Sendable {
    /// Thin at both ends, full width in the middle (a hand-drawn pen stroke).
    case pen
    /// Old trail samples are thin and the head is full width.
    case trail
    /// Same width everywhere.
    case uniform
  }

  /// Chaikin corner cutting. It keeps the first and last points and smooths corners without
  /// requiring timestamps or pressure data.
  static func smoothed(_ points: [CGPoint], iterations: Int = 2) -> [CGPoint] {
    guard points.count >= 3, iterations > 0 else { return points }
    var result = points
    for _ in 0..<min(4, iterations) {
      var next = [CGPoint]()
      next.reserveCapacity(result.count * 2)
      next.append(result[0])
      for index in 0..<(result.count - 1) {
        let a = result[index]
        let b = result[index + 1]
        next.append(CGPoint(x: a.x * 0.75 + b.x * 0.25, y: a.y * 0.75 + b.y * 0.25))
        next.append(CGPoint(x: a.x * 0.25 + b.x * 0.75, y: a.y * 0.25 + b.y * 0.75))
      }
      next.append(result[result.count - 1])
      result = next
    }
    return result
  }

  /// Widths for each point, ordered from first to last. A single point gets base width.
  static func widths(count: Int, baseWidth: CGFloat, profile: WidthProfile) -> [CGFloat] {
    guard count > 0 else { return [] }
    let base = baseWidth.isFinite ? max(0.5, min(64, baseWidth)) : 4
    guard count > 1 else { return [base] }
    return (0..<count).map { index in
      let t = CGFloat(index) / CGFloat(count - 1)
      switch profile {
      case .uniform:
        return base
      case .pen:
        // Ends at ~42% width, middle at 100%. sin(pi*t) gives a smooth pen-like belly.
        let belly = CGFloat(sin(Double.pi * Double(min(1, max(0, t)))))
        return base * (0.42 + 0.58 * pow(belly, 0.7))
      case .trail:
        // Oldest sample is a hairline, newest is full width.
        return base * (0.14 + 0.86 * pow(t, 0.85))
      }
    }
  }

  /// Builds a closed ribbon outline around the smoothed point path.
  static func outline(
    for rawPoints: [CGPoint], baseWidth: CGFloat, profile: WidthProfile,
    smoothIterations: Int = 2
  ) -> CGPath {
    let path = CGMutablePath()
    let finite = rawPoints.filter { $0.x.isFinite && $0.y.isFinite }
    guard !finite.isEmpty else { return path }
    let points = smoothed(finite, iterations: smoothIterations)
    if points.count == 1 {
      let radius = max(0.5, min(64, baseWidth.isFinite ? baseWidth : 4)) / 2
      path.addEllipse(
        in: CGRect(x: points[0].x - radius, y: points[0].y - radius, width: radius * 2, height: radius * 2))
      return path
    }
    let halfWidths = widths(count: points.count, baseWidth: baseWidth, profile: profile).map { $0 / 2 }
    var left = [CGPoint]()
    var right = [CGPoint]()
    left.reserveCapacity(points.count)
    right.reserveCapacity(points.count)
    for index in points.indices {
      let previous = points[index == points.startIndex ? index : index - 1]
      let next = points[index == points.index(before: points.endIndex) ? index : index + 1]
      var tangent = CGPoint(x: next.x - previous.x, y: next.y - previous.y)
      let length = hypot(tangent.x, tangent.y)
      if length < 0.0001 { tangent = CGPoint(x: 1, y: 0) } else { tangent = CGPoint(x: tangent.x / length, y: tangent.y / length) }
      let normal = CGPoint(x: -tangent.y, y: tangent.x)
      let half = halfWidths[index]
      left.append(CGPoint(x: points[index].x + normal.x * half, y: points[index].y + normal.y * half))
      right.append(CGPoint(x: points[index].x - normal.x * half, y: points[index].y - normal.y * half))
    }
    path.move(to: left[0])
    for point in left.dropFirst() { path.addLine(to: point) }
    for point in right.reversed() { path.addLine(to: point) }
    path.closeSubpath()
    return path
  }
}
