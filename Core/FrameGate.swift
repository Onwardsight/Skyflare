// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

/// Change-gated frame sampler using a coarse luma grid (inspired by Freefall FrameGate).
final class FrameGate {
  let cols: Int
  let rows: Int
  let threshold: Int
  private var last: [UInt8]?

  init(cols: Int = 256, rows: Int = 160, threshold: Int = 6) {
    self.cols = max(1, cols)
    self.rows = max(1, rows)
    self.threshold = max(1, threshold)
  }

  func reset() {
    last = nil
  }

  /// Feeds a grayscale luma buffer; returns dirty rect in pixel coordinates or nil if unchanged.
  /// Preserves the previous baseline when unchanged so slow cumulative drift is not lost.
  func feed(luma: [UInt8], width: Int, height: Int) -> CGRect? {
    guard width > 0, height > 0, luma.count >= width * height else { return nil }
    let gridW = min(cols, width)
    let gridH = min(rows, height)
    var sample = [UInt8](repeating: 0, count: gridW * gridH)

    for gy in 0..<gridH {
      let py = (gy * height) / gridH
      for gx in 0..<gridW {
        let px = (gx * width) / gridW
        sample[gy * gridW + gx] = luma[py * width + px]
      }
    }

    guard let prev = last, prev.count == sample.count else {
      last = sample
      return CGRect(x: 0, y: 0, width: width, height: height)
    }

    var minX = gridW
    var minY = gridH
    var maxX = -1
    var maxY = -1

    for gy in 0..<gridH {
      for gx in 0..<gridW {
        let idx = gy * gridW + gx
        let diff = abs(Int(sample[idx]) - Int(prev[idx]))
        if diff > threshold {
          if gx < minX { minX = gx }
          if gy < minY { minY = gy }
          if gx > maxX { maxX = gx }
          if gy > maxY { maxY = gy }
        }
      }
    }

    guard maxX >= minX, maxY >= minY else { return nil }
    last = sample

    let x = (minX * width) / gridW
    let y = (minY * height) / gridH
    let x2 = min(width, ((maxX + 1) * width + gridW - 1) / gridW)
    let y2 = min(height, ((maxY + 1) * height + gridH - 1) / gridH)
    return CGRect(x: x, y: y, width: max(1, x2 - x), height: max(1, y2 - y))
  }

  /// Convenience wrapper that downsamples a CGImage into a luma buffer.
  func feed(image: CGImage) -> CGRect? {
    let w = image.width
    let h = image.height
    guard w > 0, h > 0 else { return nil }
    var luma = [UInt8](repeating: 0, count: w * h)
    guard
      let ctx = CGContext(
        data: &luma,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w,
        space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: CGImageAlphaInfo.none.rawValue
      )
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return feed(luma: luma, width: w, height: h)
  }
}
