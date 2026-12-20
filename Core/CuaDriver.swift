// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Foundation

// Bridge to the standalone trycua/cua `libs/cua-driver` CLI (MIT licensed Driver).
// Skyflare only talks to a user-installed `cua-driver mcp` process over stdio MCP; it never
// downloads, installs or bundles the driver, never uses the AGPL perception extension, and
// never enables the driver's unrestricted mode. Tool calls are allowlisted and stay behind
// Skyflare's own SafetyEngine when wired into task execution.

enum CuaDriverError: LocalizedError, Equatable {
  case missingExecutable(String)
  case launchFailed(String)
  case notConnected
  case disconnected(String)
  case timeout(String)
  case protocolError(String)
  case toolRefused(String)
  case toolFailed(String)

  var errorDescription: String? {
    switch self {
    case .missingExecutable(let path): return "未找到可执行的 cua-driver：\(path)"
    case .launchFailed(let reason): return "无法启动 cua-driver：\(reason)"
    case .notConnected: return "Cua Driver 尚未连接"
    case .disconnected(let reason): return reason
    case .timeout(let method): return "Cua Driver 响应超时（\(method)）"
    case .protocolError(let reason): return "Cua Driver 协议错误：\(reason)"
    case .toolRefused(let name): return "工具不在白名单中：\(name)"
    case .toolFailed(let message): return message
    }
  }
}

struct CuaDriverTool: Equatable, Sendable {
  let name: String
  let description: String
}

/// Tools Skyflare is willing to invoke through the bridge. Observation is the default; the
/// standard set only adds ordinary pointer/keyboard actions (which still need SafetyEngine
/// and user approval when connected to execution). Browser profiles, process killing,
/// clipboard, recording and file transfer stay out.
struct CuaDriverPolicy: Equatable, Sendable {
  var allowedTools: Set<String>

  static let observation = CuaDriverPolicy(allowedTools: [
    "list_apps", "list_windows", "get_window_state", "get_agent_cursor_state", "get_session",
    "get_accessibility_tree",
  ])
  static let standard = CuaDriverPolicy(allowedTools: observation.allowedTools.union([
    "click", "double_click", "right_click", "drag", "scroll", "move_cursor", "mouse_button_down",
    "mouse_button_up", "mouse_drag", "type_text", "press_key", "hotkey", "set_value",
    "perform_secondary_action", "select_text", "bring_to_front", "invoke_menu",
  ]))
  func allows(_ name: String) -> Bool { allowedTools.contains(name) }
}

/// Newline-delimited JSON-RPC transport. Injectable so protocol, cancellation and reconnect
/// behaviour can be exercised without installing the third-party binary.
protocol CuaDriverTransport: AnyObject {
  func start(executable: URL, arguments: [String], environment: [String: String]) throws
  func writeLine(_ line: String) throws
  var lines: AsyncThrowingStream<String, Error> { get }
  func terminate()
  var isRunning: Bool { get }
  var diagnostics: String { get }
}

final class ProcessCuaDriverTransport: CuaDriverTransport {
  private let lock = NSLock()
  private var process: Process?
  private var input: FileHandle?
  private var stderrTail: [String] = []
  private(set) var lines: AsyncThrowingStream<String, Error> = AsyncThrowingStream { $0.finish() }

  func start(executable: URL, arguments: [String], environment: [String: String]) throws {
    terminate()
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    for (key, value) in environment { env[key] = value }
    process.environment = env
    let stdinPipe = Pipe(), stdoutPipe = Pipe(), stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    do {
      try process.run()
    } catch {
      throw CuaDriverError.launchFailed(error.localizedDescription)
    }
    lock.lock()
    self.process = process
    self.input = stdinPipe.fileHandleForWriting
    lock.unlock()
    let outHandle = stdoutPipe.fileHandleForReading
    lines = AsyncThrowingStream { continuation in
      let queue = DispatchQueue(label: "com.onwardsight.skyflare.cua.stdout")
      queue.async {
        var buffer = Data()
        while true {
          // availableData returns as soon as bytes arrive; read(upToCount:) on a pipe blocks
          // until EOF or the full count, which stalls the MCP handshake of a live process.
          let chunk = outHandle.availableData
          if chunk.isEmpty { break }
          buffer.append(chunk)
          while let index = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer.subdata(in: buffer.startIndex..<index)
            buffer.removeSubrange(buffer.startIndex...index)
            if let line = String(data: lineData, encoding: .utf8),
              !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
              continuation.yield(line)
            }
          }
          if buffer.count > 16 * 1024 * 1024 {
            continuation.finish(throwing: CuaDriverError.protocolError("输出过长"))
            return
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in try? outHandle.close() }
    }
    let errHandle = stderrPipe.fileHandleForReading
    DispatchQueue(label: "com.onwardsight.skyflare.cua.stderr").async { [weak self] in
      while true {
        let data = errHandle.availableData
        if data.isEmpty { break }
        let text = String(decoding: data, as: UTF8.self)
        let safe = SafetyEngine.redactSensitive(String(text.suffix(1200)))
        guard let self else { continue }
        self.lock.lock()
        self.stderrTail.append(safe)
        if self.stderrTail.count > 12 { self.stderrTail.removeFirst(self.stderrTail.count - 12) }
        self.lock.unlock()
      }
    }
  }

  func writeLine(_ line: String) throws {
    lock.lock()
    let handle = input
    lock.unlock()
    guard let handle else { throw CuaDriverError.notConnected }
    do {
      try handle.write(contentsOf: Data((line + "\n").utf8))
    } catch {
      throw CuaDriverError.disconnected("无法写入 Cua Driver")
    }
  }

  func terminate() {
    lock.lock()
    let running = process
    let handle = input
    process = nil
    input = nil
    lock.unlock()
    try? handle?.close()
    if running?.isRunning == true { running?.terminate() }
  }

  var isRunning: Bool {
    lock.lock()
    defer { lock.unlock() }
    return process?.isRunning == true
  }
  var diagnostics: String {
    lock.lock()
    defer { lock.unlock() }
    return stderrTail.joined(separator: "\n")
  }
  deinit { terminate() }
}

/// Persistent MCP stdio session. Uses the legacy 2025-06-18 initialize flow, which the
/// upstream modern protocol explicitly retains. The process is started once and reused for
/// every call; an unexpected exit fails waiters and the next call reconnects once.
actor CuaDriverSession {
  private let makeTransport: () -> CuaDriverTransport
  private var transport: CuaDriverTransport?
  private var executable: URL?
  private var environment: [String: String] = [:]
  private var reader: Task<Void, Never>?
  private var nextID = 1
  private var pending: [Int: CheckedContinuation<[String: Any], Error>] = [:]
  private(set) var tools: [CuaDriverTool] = []
  private(set) var policy: CuaDriverPolicy
  private(set) var connected = false
  private(set) var negotiatedProtocol = ""

  init(
    transportFactory: @escaping () -> CuaDriverTransport = { ProcessCuaDriverTransport() },
    policy: CuaDriverPolicy = .observation
  ) {
    self.makeTransport = transportFactory
    self.policy = policy
  }

  func setPolicy(_ policy: CuaDriverPolicy) { self.policy = policy }

  /// Resolves an explicit path (file or .app bundle) or searches common install locations.
  /// Empty paths never execute a shell lookup.
  static func resolveExecutable(_ path: String) -> URL? {
    let fm = FileManager.default
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      let expanded = (trimmed as NSString).expandingTildeInPath
      let url = URL(fileURLWithPath: expanded)
      var isDirectory: ObjCBool = false
      guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
      if isDirectory.boolValue {
        let bundled = url.appendingPathComponent("Contents/MacOS/cua-driver")
        return fm.isExecutableFile(atPath: bundled.path) ? bundled : nil
      }
      return fm.isExecutableFile(atPath: url.path) ? url : nil
    }
    let candidates = [
      "/Applications/CuaDriver.app/Contents/MacOS/cua-driver",
      "/usr/local/bin/cua-driver", "/opt/homebrew/bin/cua-driver",
      NSString(string: "~/.local/bin/cua-driver").expandingTildeInPath,
      NSString(string: "~/.cua/bin/cua-driver").expandingTildeInPath,
    ]
    return candidates.first(where: { fm.isExecutableFile(atPath: $0) }).map { URL(fileURLWithPath: $0) }
  }

  func connect(executablePath: String, environment extra: [String: String] = [:]) async throws -> [CuaDriverTool] {
    if connected, let transport, transport.isRunning { return tools }
    teardown()
    guard let url = Self.resolveExecutable(executablePath) else {
      throw CuaDriverError.missingExecutable(executablePath.isEmpty ? "cua-driver" : executablePath)
    }
    var env = extra
    // Always launch in standard mode; never inherit unrestricted/bypass settings.
    env["CUA_DRIVER_PERMISSION_MODE"] = "standard"
    env.removeValue(forKey: "CUA_DRIVER_DANGEROUSLY_BYPASS_APPROVALS")
    env.removeValue(forKey: "CUA_DRIVER_CAPABILITY_MANIFEST_FILE")
    env.removeValue(forKey: "CUA_DRIVER_CAPABILITY_MANIFEST_APPROVED")
    let transport = makeTransport()
    do {
      // 0.79.x exposes the packed apps/computer/browser/recording surface by default; the
      // legacy tool surface (matching our observation/standard allowlists) is opt-in.
      try transport.start(executable: url, arguments: ["mcp", "--legacy-mcp"], environment: env)
    } catch {
      throw error
    }
    self.transport = transport
    executable = url
    environment = env
    startReader(transport)
    do {
      let initResult = try await request(
        "initialize",
        params: [
          "protocolVersion": "2025-06-18", "capabilities": [:],
          "clientInfo": ["name": "Skyflare", "version": "2.0.0"],
        ], timeout: 15)
      negotiatedProtocol = initResult["protocolVersion"] as? String ?? "2025-06-18"
      try sendNotification("notifications/initialized", params: [:])
      let listed = try await request("tools/list", params: [:], timeout: 15)
      let raw = listed["tools"] as? [[String: Any]] ?? []
      tools = raw.compactMap { item in
        guard let name = item["name"] as? String, !name.isEmpty else { return nil }
        return CuaDriverTool(
          name: name, description: String((item["description"] as? String ?? "").prefix(200)))
      }
      let allowed = tools.filter { policy.allows($0.name) }
      guard !allowed.isEmpty else {
        let offered = tools.prefix(8).map(\.name).joined(separator: "、")
        throw CuaDriverError.protocolError(
          "驱动未提供当前策略允许的工具（实际提供：\(offered.isEmpty ? "无" : offered)）")
      }
      connected = true
      return allowed
    } catch {
      teardown()
      throw error
    }
  }

  private func startReader(_ transport: CuaDriverTransport) {
    reader?.cancel()
    reader = Task { [weak self] in
      do {
        for try await line in transport.lines { await self?.receive(line) }
      } catch {}
      await self?.transportEnded(transport)
    }
  }

  private func receive(_ line: String) {
    guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
    else { return }
    guard let id = object["id"] as? Int else { return }
    if let method = object["method"] as? String {
      // Server-initiated request: answer ping, refuse everything else.
      if method == "ping" {
        try? sendRaw(["jsonrpc": "2.0", "id": id, "result": [:] as [String: Any]])
      } else {
        try? sendRaw([
          "jsonrpc": "2.0", "id": id,
          "error": ["code": -32601, "message": "unsupported"] as [String: Any],
        ])
      }
      return
    }
    guard let waiter = takePending(id) else { return }
    if let error = object["error"] as? [String: Any] {
      let message = SafetyEngine.redactSensitive(
        String((error["message"] as? String ?? "Cua Driver 返回错误").prefix(200)))
      waiter.resume(throwing: CuaDriverError.toolFailed(message))
    } else if let result = object["result"] as? [String: Any] {
      waiter.resume(returning: result)
    } else {
      waiter.resume(returning: [:])
    }
  }

  private func takePending(_ id: Int) -> CheckedContinuation<[String: Any], Error>? {
    pending.removeValue(forKey: id)
  }

  private func transportEnded(_ ended: CuaDriverTransport) {
    guard transport === ended else { return }
    connected = false
    reader = nil
    transport = nil
    let waiters = pending
    pending.removeAll()
    let tail = ended.diagnostics
    let message = tail.isEmpty
      ? "Cua Driver 连接已断开" : "Cua Driver 连接已断开：" + String(tail.suffix(160))
    for (_, waiter) in waiters {
      waiter.resume(throwing: CuaDriverError.disconnected(message))
    }
  }

  private func sendRaw(_ object: [String: Any]) throws {
    guard let transport else { throw CuaDriverError.notConnected }
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    guard let line = String(data: data, encoding: .utf8) else {
      throw CuaDriverError.protocolError("无法编码消息")
    }
    try transport.writeLine(line)
  }

  private func sendNotification(_ method: String, params: [String: Any]) throws {
    try sendRaw(["jsonrpc": "2.0", "method": method, "params": params])
  }

  private func request(
    _ method: String, params: [String: Any], timeout: TimeInterval
  ) async throws -> [String: Any] {
    guard let transport, transport.isRunning else { throw CuaDriverError.notConnected }
    let id = nextID
    nextID += 1
    let payload: [String: Any] = [
      "jsonrpc": "2.0", "id": id, "method": method, "params": params,
    ]
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<[String: Any], Error>) in
        pending[id] = continuation
        do {
          try sendRaw(payload)
        } catch {
          takePending(id)?.resume(throwing: error)
          return
        }
        Task { [weak self] in
          let nanos = UInt64(max(0.05, timeout) * 1_000_000_000)
          do { try await Task.sleep(nanoseconds: nanos) } catch { return }
          await self?.timeout(id: id, method: method)
        }
      }
    } onCancel: {
      Task { [weak self] in await self?.cancelRequest(id: id) }
    }
  }

  private func timeout(id: Int, method: String) {
    guard let waiter = takePending(id) else { return }
    try? sendRaw([
      "jsonrpc": "2.0", "method": "notifications/cancelled",
      "params": ["requestId": id, "reason": "timeout"],
    ])
    waiter.resume(throwing: CuaDriverError.timeout(method))
    // A hung driver is not trusted for later calls; drop it and reconnect on demand.
    teardown()
  }

  private func cancelRequest(id: Int) {
    guard let waiter = takePending(id) else { return }
    try? sendRaw([
      "jsonrpc": "2.0", "method": "notifications/cancelled",
      "params": ["requestId": id, "reason": "cancelled"],
    ])
    waiter.resume(throwing: CancellationError())
  }

  private func ensureConnected() async throws {
    if connected, let transport, transport.isRunning { return }
    guard let executable else { throw CuaDriverError.notConnected }
    let path = executable.path
    let env = environment
    _ = try await connect(executablePath: path, environment: env)
  }

  /// Calls an allowlisted tool after (re)connecting if the previous session ended. Waiter
  /// cancellation sends notifications/cancelled; a timeout kills the stuck session.
  func callTool(
    _ name: String, arguments: [String: Any] = [:], timeout: TimeInterval = 15
  ) async throws -> [String: Any] {
    try Task.checkCancellation()
    guard policy.allows(name) else { throw CuaDriverError.toolRefused(name) }
    try await ensureConnected()
    let result = try await request(
      "tools/call", params: ["name": name, "arguments": arguments], timeout: timeout)
    if let isError = result["isError"] as? Bool, isError {
      throw CuaDriverError.toolFailed(Self.text(from: result) ?? "Cua Driver 工具调用失败")
    }
    return result
  }

  nonisolated static func text(from result: [String: Any]) -> String? {
    if let content = result["content"] as? [[String: Any]] {
      let texts = content.compactMap { $0["text"] as? String }
      if !texts.isEmpty { return String(texts.joined(separator: "\n").prefix(400)) }
    }
    return nil
  }

  private func teardown() {
    connected = false
    reader?.cancel()
    reader = nil
    transport?.terminate()
    transport = nil
    executable = nil
    environment = [:]
    tools = []
    let waiters = pending
    pending.removeAll()
    for (_, waiter) in waiters { waiter.resume(throwing: CuaDriverError.notConnected) }
  }

  func close() { teardown() }
  deinit { transport?.terminate() }
}
