// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import AVFoundation
import Foundation
import Speech

struct SpeechPermissionStatus: Equatable {
  let hasUsageDescriptions: Bool
  let speechStatus: SFSpeechRecognizerAuthorizationStatus
  let micStatus: AVAuthorizationStatus

  var isReady: Bool {
    hasUsageDescriptions && speechStatus == .authorized && micStatus == .authorized
  }

  var detail: String {
    guard hasUsageDescriptions else {
      return "缺少麦克风或语音识别用途说明，已禁用听写"
    }
    switch (speechStatus, micStatus) {
    case (.authorized, .authorized):
      return "已授权，支持按需语音输入"
    case (.denied, _), (.restricted, _), (_, .denied), (_, .restricted):
      return "语音识别或麦克风已被拒绝，请在系统设置中开启"
    default:
      return "按需授权（点击麦克风后首次请求）"
    }
  }
}

/// Native macOS speech output supporting immediate barge-in cancellation.
final class LocalSpeechOutput: NSObject, SpeechOutput, @unchecked Sendable {
  private let synthesizer = AVSpeechSynthesizer()

  func speak(_ chunks: AsyncStream<String>) async throws {
    try await withTaskCancellationHandler {
      for await chunk in chunks {
        try Task.checkCancellation()
        let text = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        synthesizer.speak(utterance)
      }
    } onCancel: {
      stopImmediate()
    }
  }

  func stopImmediate() {
    if synthesizer.isSpeaking {
      synthesizer.stopSpeaking(at: .immediate)
    }
  }
}

/// On-demand native speech input (never records automatically on app launch).
final class LocalSpeechInput: SpeechInput, @unchecked Sendable {
  private let lock = NSLock()
  private var session = UUID()
  private let audioEngine = AVAudioEngine()
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var continuation: AsyncStream<String>.Continuation?
  private var tapInstalled = false

  /// Non-interactive permission check; never triggers system prompts.
  static func permissionStatus() -> SpeechPermissionStatus {
    let hasDesc =
      Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil
      && Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil
    return SpeechPermissionStatus(
      hasUsageDescriptions: hasDesc,
      speechStatus: SFSpeechRecognizer.authorizationStatus(),
      micStatus: AVCaptureDevice.authorizationStatus(for: .audio)
    )
  }

  func transcripts() -> AsyncStream<String> {
    AsyncStream { cont in
      lock.lock()
      self.continuation = cont
      lock.unlock()
      cont.onTermination = { [weak self] _ in
        self?.stop()
      }
    }
  }

  func start(
    locale: Locale = Locale(identifier: "zh-CN"),
    onPartial: @escaping @Sendable (String) -> Void,
    onFinish: @escaping @Sendable () -> Void = {},
    onError: @escaping @Sendable (String) -> Void
  ) {
    stop()
    let status = Self.permissionStatus()
    guard status.hasUsageDescriptions else {
      onError("当前构建缺少麦克风或语音识别用途说明，已禁用听写")
      return
    }
    lock.lock()
    let id = session
    lock.unlock()

    Task { @MainActor [weak self] in
      let speechAuth = await withCheckedContinuation { continuation in
        SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
      }
      guard let self, self.isCurrentSession(id) else { return }
      guard speechAuth == .authorized else {
        onError("语音识别未授权，请在系统设置中开启语音识别权限")
        return
      }
      let allowed = await AVCaptureDevice.requestAccess(for: .audio)
      guard self.isCurrentSession(id) else { return }
      guard allowed else {
        onError("麦克风未授权，请在系统设置中开启麦克风权限")
        return
      }
      guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
        onError("本机语音识别服务当前不可用")
        return
      }

      let req = SFSpeechAudioBufferRecognitionRequest()
      req.shouldReportPartialResults = true
      if recognizer.supportsOnDeviceRecognition {
        req.requiresOnDeviceRecognition = true
      }

      let inputNode = self.audioEngine.inputNode
      let format = inputNode.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else {
        self.stop()
        onError("没有可用的麦克风")
        return
      }
      inputNode.removeTap(onBus: 0)
      inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
        req.append(buffer)
      }

      self.lock.lock()
      guard self.session == id else {
        self.lock.unlock()
        inputNode.removeTap(onBus: 0)
        return
      }
      self.request = req
      self.tapInstalled = true
      self.lock.unlock()

      do {
        self.audioEngine.prepare()
        try self.audioEngine.start()
      } catch {
        self.stop()
        onError("无法启动麦克风采集")
        return
      }

      let recTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
        DispatchQueue.main.async {
          guard let self, self.isCurrentSession(id) else { return }
          if let result {
            let text = result.bestTranscription.formattedString
            onPartial(text)
            self.lock.lock()
            let cont = self.continuation
            self.lock.unlock()
            cont?.yield(text)
          }
          if error != nil || result?.isFinal == true {
            self.stop()
            if error != nil { onError("听写已中断，请检查麦克风和语音服务") } else { onFinish() }
          }
        }
      }
      self.lock.lock()
      if self.session == id {
        self.task = recTask
      } else {
        recTask.cancel()
      }
      self.lock.unlock()
    }
  }

  private func isCurrentSession(_ id: UUID) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return session == id
  }

  func stop() {
    lock.lock()
    session = UUID()
    let shouldRemoveTap = tapInstalled
    tapInstalled = false
    let req = request
    request = nil
    let recTask = task
    task = nil
    lock.unlock()

    if audioEngine.isRunning {
      audioEngine.stop()
    }
    if shouldRemoveTap {
      audioEngine.inputNode.removeTap(onBus: 0)
      audioEngine.reset()
    }
    req?.endAudio()
    recTask?.cancel()
  }
}
