// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// Reserved integration boundaries. No background service is started.
protocol SpeechInput { func transcripts() -> AsyncStream<String> }
protocol SpeechOutput { func speak(_ chunks: AsyncStream<String>) async throws }
protocol BargeIn { func interrupts() -> AsyncStream<Void> }
protocol LiveVision { func observations() -> AsyncStream<String> }
protocol Coordination { func delegate(_ goal: String) async throws -> String }
protocol LongTermMemory { func recall(_ goal: String) async throws -> [String] }
protocol Workflow { func next(previous: ResultRecord?) async throws -> Call? }
protocol DesktopClient {
  func observe() async throws -> String
  func request(_ call: Call) async throws -> ResultRecord
}
