// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

/// Coordinates in the canvas are local, top left. Prefer a free side, then least overlap.
enum AnnotationEngine {
  static func place(_ size: CGSize, by target: CGRect, in bounds: CGRect, avoiding: [CGRect]) -> CGRect {
    let safe = bounds.insetBy(dx: 10, dy: 10)
    let w = min(size.width, safe.width), h = min(size.height, safe.height)
    let cx = target.midX - w / 2, cy = target.midY - h / 2
    var candidates = [(target.maxX + 16, cy), (target.minX - w - 16, cy),
                      (cx, target.maxY + 16), (cx, target.minY - h - 16)]
    for obstacle in avoiding {
      candidates.append((obstacle.minX, obstacle.minY - h - 10))
      candidates.append((obstacle.minX, obstacle.maxY + 10))
      candidates.append((obstacle.minX - w - 10, obstacle.minY))
      candidates.append((obstacle.maxX + 10, obstacle.minY))
    }
    func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }
    func cost(_ rect: CGRect) -> CGFloat {
      avoiding.reduce(4 * area(target.intersection(rect))) {
        $0 + area(rect.intersection($1.insetBy(dx: -8, dy: -8)))
      }
    }
    return candidates.map { x, y in
      CGRect(x: min(max(x, safe.minX), max(safe.minX, safe.maxX - w)),
             y: min(max(y, safe.minY), max(safe.minY, safe.maxY - h)), width: w, height: h)
    }.min { cost($0) < cost($1) } ?? .zero
  }

  /// Wraps monospaced code at a fixed column width and caps the number of lines so a long
  /// code block can never widen or overflow its glass note on any display size.
  static func wrapCode(
    _ source: String, columns: Int = 46, maxLines: Int = 12
  ) -> (text: String, truncated: Bool) {
    let cols = max(8, columns)
    let limit = max(1, maxLines)
    var lines = [String]()
    for raw in source.components(separatedBy: "\n") {
      if raw.isEmpty {
        lines.append("")
        continue
      }
      var rest = raw
      while !rest.isEmpty {
        let chunk = String(rest.prefix(cols))
        lines.append(chunk)
        rest = String(rest.dropFirst(chunk.count))
      }
    }
    if lines.count > limit {
      let head = lines.prefix(limit).map { line in
        line.count >= cols ? String(line.prefix(cols - 1)) + "…" : line
      }
      return (head.joined(separator: "\n"), true)
    }
    return (lines.joined(separator: "\n"), false)
  }
}

/// No WebView, remote attachments or actionable links in model-supplied content.
struct AnnotationText: View {
  let value: String
  let accent: NSColor
  private func inline(_ text: String) -> AttributedString {
    var result = (try? AttributedString(markdown: text, options: .init(
      interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    result.link = nil
    return result
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(Array(value.components(separatedBy: "```").enumerated()), id: \.offset) { index, part in
        if index.isMultiple(of: 2) {
          Text(inline(part.trimmingCharacters(in: .whitespacesAndNewlines))).font(SkyMotion.reading(14))
        } else {
          let wrapped = AnnotationEngine.wrapCode(part.trimmingCharacters(in: .whitespacesAndNewlines))
          Text(verbatim: wrapped.text + (wrapped.truncated ? "\n…" : ""))
            .font(.system(size: 12, design: .monospaced))
            .lineLimit(12)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .padding(7).background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        }
      }
    }
    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 17).padding(.vertical, 12)
    .overlay(alignment: .leading) {
      Capsule().fill(Color(nsColor: accent)).frame(width: 3, height: 18).padding(.leading, 7)
    }
    .modifier(Frost(radius: 15))
    .allowsHitTesting(false)
  }
}

/// Observe the specific AX window only for the lifetime of this annotation. Reports its new
/// frame after move/resize and reports closure when the window goes away (closed/minimized).
@MainActor final class AnnotationAnchor {
  private var observer: AXObserver?
  private let onChange: (CGRect) -> Void
  private let onGone: () -> Void
  init?(
    window: AXUIElement, onChange: @escaping (CGRect) -> Void, onGone: @escaping () -> Void
  ) {
    self.onChange = onChange
    self.onGone = onGone
    var pid: pid_t = 0
    guard AXUIElementGetPid(window, &pid) == .success,
      AXObserverCreate(pid, { _, element, notification, data in
        guard let data else { return }
        let name = (notification as String?) ?? ""
        MainActor.assumeIsolated {
          let anchor = Unmanaged<AnnotationAnchor>.fromOpaque(data).takeUnretainedValue()
          anchor.handle(element: element, notification: name)
        }
      }, &observer) == .success, let observer
    else { return nil }
    let context = Unmanaged.passUnretained(self).toOpaque()
    var registered = false
    for event in [
      kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification,
      kAXWindowMiniaturizedNotification,
    ] {
      if AXObserverAddNotification(observer, window, event as CFString, context) == .success {
        registered = true
      }
    }
    guard registered else { return nil }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
  }
  private func handle(element: AXUIElement, notification: String) {
    if notification == (kAXUIElementDestroyedNotification as String)
      || notification == (kAXWindowMiniaturizedNotification as String)
    {
      onGone()
      return
    }
    if let frame = element.bounds { onChange(frame) }
  }
  deinit {
    if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
  }
}
