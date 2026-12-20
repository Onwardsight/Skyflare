// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

// Offline, repeatable micro-benchmark and deterministic subsystem checks.
// It never reads the desktop, Accessibility trees, screen, network, Keychain or user files.
// Compile and run from the project root:
//   xcrun swiftc Core/*.swift Tests/Benchmark.swift -o /tmp/skyflare-bench && /tmp/skyflare-bench
// The JSON report records pass/fail, failure reasons, elapsed time and cancellation latency.

final class BenchMouseSink: MouseEventSink, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [CGEventType] = []
  private var releaseCalls = 0
  var events: [CGEventType] {
    lock.lock(); defer { lock.unlock() }
    return stored
  }
  var releaseCount: Int {
    lock.lock(); defer { lock.unlock() }
    return releaseCalls
  }
  func post(_ event: CGEvent, to pid: pid_t) {
    lock.lock(); stored.append(event.type); lock.unlock()
  }
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    lock.lock(); stored.append(down.type); stored.append(up.type); lock.unlock()
  }
  func releaseAll() {
    lock.lock(); releaseCalls += 1; lock.unlock()
  }
}

final class BenchKeyboardSink: KeyboardEventSink, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [CGEventType] = []
  private var releaseCalls = 0
  var count: Int {
    lock.lock(); defer { lock.unlock() }
    return stored.count
  }
  var releaseCount: Int {
    lock.lock(); defer { lock.unlock() }
    return releaseCalls
  }
  func post(_ event: CGEvent, to pid: pid_t) {
    lock.lock(); stored.append(event.type); lock.unlock()
  }
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    lock.lock(); stored.append(down.type); stored.append(up.type); lock.unlock()
  }
  func releaseAll() {
    lock.lock(); releaseCalls += 1; lock.unlock()
  }
}

final class BenchClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: TimeInterval
  private var currentSnapshot: UserActivitySnapshot
  private var sleepTotal: TimeInterval = 0

  init(now: TimeInterval, snapshot: UserActivitySnapshot) {
    current = now
    currentSnapshot = snapshot
  }
  var now: TimeInterval {
    lock.lock(); defer { lock.unlock() }
    return current
  }
  var snapshot: UserActivitySnapshot {
    lock.lock(); defer { lock.unlock() }
    return currentSnapshot
  }
  var sleeps: TimeInterval {
    lock.lock(); defer { lock.unlock() }
    return sleepTotal
  }
  func advance(_ seconds: TimeInterval, bump: Bool = false) {
    lock.lock()
    current += max(0, seconds)
    sleepTotal += max(0, seconds)
    if bump {
      currentSnapshot.sequence += 1
      currentSnapshot.stamp(.click, at: current)
    }
    lock.unlock()
  }
}

@main struct Benchmark {
  static func uptime() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  static func round3(_ value: Double) -> Double {
    guard value.isFinite else { return 0 }
    return (value * 1000).rounded() / 1000
  }

  static func summarize(_ times: [Double]) -> [String: Any] {
    let sorted = times.sorted()
    guard !sorted.isEmpty else { return ["iterations": 0] }
    func percentile(_ p: Double) -> Double {
      let index = min(sorted.count - 1, max(0, Int(Double(sorted.count) * p)))
      return round3(sorted[index])
    }
    return [
      "iterations": sorted.count,
      "total_ms": round3(sorted.reduce(0, +) / 1000),
      "p50_us": percentile(0.5),
      "p95_us": percentile(0.95),
      "max_us": round3(sorted.last ?? 0),
    ]
  }

  static func measure(
    iterations: Int, _ body: (Int) throws -> Bool
  ) -> (passed: Bool, stats: [String: Any]) {
    var times = [Double]()
    times.reserveCapacity(iterations)
    var passed = true
    for index in 0..<iterations {
      let start = uptime()
      let ok: Bool
      do { ok = try body(index) } catch { ok = false }
      let elapsedUs = Double(uptime() - start) / 1000
      times.append(elapsedUs)
      if !ok { passed = false }
    }
    return (passed, summarize(times))
  }

  static func main() async {
    let started = uptime()
    var scenarios: [[String: Any]] = []
    var failureReasons: [String] = []

    func add(_ name: String, ok: Bool, reason: String = "ok", extras: [String: Any] = [:]) {
      var entry: [String: Any] = ["name": name, "ok": ok, "reason": ok ? "ok" : reason]
      if !ok { failureReasons.append("\(name): \(reason)") }
      for (key, value) in extras { entry[key] = value }
      scenarios.append(entry)
    }

    // 1. Safety validation throughput and rejection of invalid URLs.
    let validCalls: [Call] = [
      Call(.click_element, ["target": "搜索"]),
      Call(.type_text, ["target": "搜索框", "text": "人工智能"]),
      Call(.navigate_url, ["url": "https://example.com/docs"]),
      Call(.get_active_window),
    ]
    let safety = measure(iterations: 2000) { index in
      guard (try? SafetyEngine.check(validCalls[index % validCalls.count])) != nil else { return false }
      return (try? SafetyEngine.check(Call(.navigate_url, ["url": "file:///tmp/bench"]))) == nil
    }
    add("safety_validation", ok: safety.passed, reason: "valid tool call rejected or file URL allowed", extras: safety.stats)

    // 2. Zero-model instant router.
    let routed = ["向下滚动 3 行", "向上滚动", "新建文档", "全选", "查找", "地址栏", "等待 200 毫秒", "清除标记"]
    let router = measure(iterations: 2000) { index in
      guard let calls = InstantRouter.match(routed[index % routed.count]), calls.count == 1 else { return false }
      return (try? SafetyEngine.check(calls[0])) != nil
    }
    add("instant_router", ok: router.passed, reason: "fixed route did not match", extras: router.stats)

    // 3. Streaming tool-call parser with a fixed synthetic SSE stream.
    let streamLines = [
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"open_app","arguments":"{\"app\":"}}]}}]}"#,
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"Safari\",\"purpose\":\"打开浏览器\",\"expected\":\"前台可见\"}"}}]},"finish_reason":"tool_calls"}]}"#,
      #"data: {"choices":[],"usage":{"total_tokens":123}}"#,
      "data: [DONE]",
    ]
    let stream = measure(iterations: 400) { _ in
      var parser = StreamParser()
      do {
        for line in streamLines { try parser.consume(line) }
        let decision = try parser.result()
        return decision.call == Call(.open_app, ["app": "Safari"]) && parser.tokens == 123
      } catch { return false }
    }
    add("stream_parser", ok: stream.passed, reason: "synthetic stream parse mismatch", extras: stream.stats)

    // 4. Decision decoding.
    let decisionJSON = #"{"ms":200,"purpose":"等待页面加载","expected":"页面加载完成"}"#
    let decision = measure(iterations: 1000) { _ in
      (try? Decision.decode("wait", decisionJSON)) != nil
    }
    add("decision_decode", ok: decision.passed, reason: "wait decision decode failed", extras: decision.stats)

    // 5. Target locator on a synthetic AX node pool (no real AX calls).
    let pid: pid_t = 4242
    var nodes = [Node]()
    for index in 0..<240 {
      nodes.append(
        Node(
          ref: AXUIElementCreateApplication(pid), role: "AXButton", label: "选项 \(index)",
          web: false, focus: false, rect: CGRect(x: 10, y: CGFloat(index * 24), width: 80, height: 20),
          depth: 2))
    }
    let targetNode = Node(
      ref: AXUIElementCreateApplication(pid + 1), role: "AXButton", label: "提交订单", web: true,
      focus: false, rect: CGRect(x: 200, y: 300, width: 90, height: 28), depth: 3)
    let duplicateA = Node(
      ref: AXUIElementCreateApplication(pid + 2), role: "AXButton", label: "重复操作", web: true,
      focus: false, rect: CGRect(x: 200, y: 340, width: 90, height: 28), depth: 3)
    let duplicateB = Node(
      ref: AXUIElementCreateApplication(pid + 3), role: "AXButton", label: "重复操作", web: true,
      focus: false, rect: CGRect(x: 200, y: 376, width: 90, height: 28), depth: 3)
    nodes.append(contentsOf: [targetNode, duplicateA, duplicateB])
    var syntheticState = SceneState()
    syntheticState.pid = pid
    syntheticState.bundle = "com.apple.Safari"
    syntheticState.name = "Safari"
    syntheticState.title = "合成基准页面"
    syntheticState.page = "https://example.com/bench"
    syntheticState.nodes = nodes
    let locator = measure(iterations: 500) { index in
      switch index % 3 {
      case 0:
        return (try? syntheticState.locate("提交订单", button: true))?.ref == targetNode.ref
      case 1:
        do { _ = try syntheticState.locate("重复操作", button: true); return false }
        catch LocatorError.ambiguous { return true }
        catch { return false }
      default:
        do { _ = try syntheticState.locate("不存在的目标", button: true); return false }
        catch LocatorError.missing { return true }
        catch { return false }
      }
    }
    add("locator_synthetic_pool", ok: locator.passed, reason: "locator exact/ambiguous/missing result mismatch", extras: locator.stats)

    // 6. Model context assembly (pure state + synthetic display geometry).
    var contextState = SceneState()
    contextState.pid = 77
    contextState.bundle = "com.apple.Safari"
    contextState.name = "Safari"
    contextState.title = "Example Page"
    contextState.page = "https://example.com/page"
    contextState.loading = true
    let context = measure(iterations: 300) { _ in
      let built = ModelGateway.buildContext(
        goal: "检查页面", state: contextState, history: [], displays: [[0, 0, 100, 100]],
        windowBounds: CGRect(x: 0, y: 0, width: 100, height: 100), recentTasks: [],
        defaultBrowser: nil, multiDisplay: nil)
      let observation = built["observation"] as? String ?? ""
      return (built["currentApp"] as? [String: Any])?["bundle"] as? String == "com.apple.Safari"
        && observation.contains("加载中")
    }
    add("context_assembly", ok: context.passed, reason: "context fields missing", extras: context.stats)

    // 7. Vault normalization/error mapping (pure functions; no Keychain queries).
    let vaultOK = Vault.normalizedBase("  https://api.example.com/v1/// ") == "https://api.example.com/v1"
      && Vault.candidateBases("https://api.example.com/v1/").count == 2
      && Vault.keychainMessage(errSecAuthFailed).contains("签名")
      && Vault.keychainMessage(errSecUserCanceled).contains("取消")
      && Vault.keychainMessage(errSecInteractionNotAllowed).contains("锁定")
    add("vault_rules", ok: vaultOK, reason: "vault normalization or error mapping regressed")

    // 8. Onboarding skip/restore rules.
    let onboardingOK = OnboardingStep.visibleSteps.count == 8
      && OnboardingStep.practiceSteps.count == 4
      && OnboardingStep.microphone.next == .finish && OnboardingStep.finish.previous == .microphone
      && OnboardingStep.practiceSteps.allSatisfy {
        OnboardingStep.restoredStep(savedRaw: $0.rawValue, permissionsReady: true, finished: false) == .finish
      }
      && OnboardingAccountState.allCasesForTest.allSatisfy { !$0.badgeTitle.isEmpty }
    add("onboarding_rules", ok: onboardingOK, reason: "practice skipping or restore rule regressed")

    // 9. Cua Driver literal tool policy and Spotlight verification predicates.
    let policyOK = CuaDriverPolicy.observation.allowedTools.count == 6
      && CuaDriverPolicy.observation.allows("list_apps")
      && !CuaDriverPolicy.observation.allows("click")
      && CuaDriverPolicy.standard.allows("click")
    add("cua_policy", ok: policyOK, reason: "Cua observation/standard allowlist mismatch")
    let spotlightOK = SpotlightLauncher.isSharedHostSearch(
        bundle: "com.apple.campo", path: "/System/Applications/Siri AI.app",
        identifier: "SpotlightSearchField", subrole: "AXSearchField", focused: true)
      && !SpotlightLauncher.isSharedHostSearch(
        bundle: "com.apple.campo", path: "/System/Applications/Siri AI.app",
        identifier: "SpotlightSearchField", subrole: "AXSearchField", focused: false)
      && SpotlightLauncher.matchesSelection(
        identifier: "Identifier:ResultCell,Bundle:com.apple.applications", title: "Safari",
        selected: true, id: "com.apple.Safari")
      && SpotlightLauncher.englishName(
        URL(fileURLWithPath: "/System/Applications/System Settings.app"),
        id: "com.apple.systempreferences") == "System Settings"
    add("spotlight_predicates", ok: spotlightOK, reason: "Spotlight verification predicate regressed")

    // 10. Input pacing with a deterministic clock (simulated quiet wait).
    var activity = UserActivitySnapshot()
    activity.keyboardAt = 100.0
    let pacingClock = BenchClock(now: 100.0, snapshot: activity)
    let pacingGate = InputPacingGate(
      policy: .standard, snapshot: { pacingClock.snapshot }, now: { pacingClock.now },
      sleep: { seconds in pacingClock.advance(seconds) })
    var pacingWaitOK = abs(pacingGate.remainingQuietTime(for: .keyboard) - 0.24) < 0.001
    do { try await pacingGate.waitUntilQuiet(.keyboard) } catch { pacingWaitOK = false }
    pacingWaitOK = pacingWaitOK && abs(pacingClock.sleeps - 0.24) < 0.001
    add("input_pacing_simulated", ok: pacingWaitOK, reason: "quiet-period calculation mismatch",
        extras: ["simulated_wait_ms": round3(pacingClock.sleeps * 1000)])

    // 11. Local command executor batch with fake sinks (no real events posted).
    let immediateGate = InputPacingGate(policy: .off, snapshot: { UserActivitySnapshot() }, now: { 0 }, sleep: { _ in })
    let batchCommands: [DesktopCommand] = [
      .move(to: CGPoint(x: 20, y: 0), speed: 2000),
      .click(at: CGPoint(x: 20, y: 0), button: .left, count: 1),
      .press(key: .a, modifiers: [.command]),
      .scroll(vertical: 3, horizontal: 0, at: nil, unit: .line),
      .drag(from: CGPoint(x: 20, y: 0), to: CGPoint(x: 40, y: 0), via: [], speed: 4000),
      .text("hi", characterDelay: 0),
      .releaseAll,
    ]
    let batchStart = uptime()
    var batchOK = true
    var batchReceipts = 0
    for _ in 0..<10 {
      let mouseSink = BenchMouseSink(), keyboardSink = BenchKeyboardSink()
      do {
        let executor = try LocalCommandExecutor(
          target: pid, pacing: immediateGate, initialPointer: CGPoint(x: 0, y: 0),
          stepInterval: 0.01, mouseSink: mouseSink, keyboardSink: keyboardSink)
        let receipts = try await executor.run(batchCommands)
        batchReceipts += receipts.count
        if receipts.count != batchCommands.count || !receipts.allSatisfy(\.ok)
          || !mouseSink.events.contains(.leftMouseDown) || mouseSink.releaseCount < 1
          || keyboardSink.count < 4 || keyboardSink.releaseCount < 1
        { batchOK = false }
      } catch { batchOK = false }
    }
    let batchWallMs = Double(uptime() - batchStart) / 1_000_000
    add("local_executor_batch", ok: batchOK, reason: "synthetic command batch failed",
        extras: ["batches": 10, "commands_per_batch": batchCommands.count, "wall_ms": round3(batchWallMs)])

    // 12. Synthetic physical takeover: abort mid-move and release held input.
    let takeoverClock = BenchClock(now: 0, snapshot: UserActivitySnapshot())
    let takeoverGate = InputPacingGate(
      policy: .off, snapshot: { takeoverClock.snapshot }, now: { takeoverClock.now },
      sleep: { seconds in
        takeoverClock.advance(seconds, bump: true)
        try? await Task.sleep(nanoseconds: 1_000_000)
      })
    let takeoverMouse = BenchMouseSink(), takeoverKeyboard = BenchKeyboardSink()
    var takeoverOK = false
    do {
      let executor = try LocalCommandExecutor(
        target: pid, pacing: takeoverGate, initialPointer: CGPoint(x: 0, y: 0),
        stepInterval: 0.01, mouseSink: takeoverMouse, keyboardSink: takeoverKeyboard)
      _ = try await executor.run([.move(to: CGPoint(x: 500, y: 0), speed: 300)])
    } catch let error as LocalComputerUseError {
      if case .physicalInputTookOver(let step) = error {
        takeoverOK = step == 0 && takeoverMouse.events.count > 0 && takeoverMouse.events.count < 50
          && takeoverMouse.releaseCount >= 1 && takeoverKeyboard.releaseCount >= 1
      }
    } catch {}
    add("physical_takeover_synthetic", ok: takeoverOK, reason: "synthetic takeover did not stop/release input")

    // 13. Cancellation response latency for an in-flight local move (real clock).
    var cancelLatencies = [Double]()
    var cancelOK = true
    for _ in 0..<5 {
      let mouseSink = BenchMouseSink(), keyboardSink = BenchKeyboardSink()
      let sleepGate = InputPacingGate(
        policy: .off, snapshot: { UserActivitySnapshot() }, now: { 0 },
        sleep: { seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) })
      do {
        let executor = try LocalCommandExecutor(
          target: pid, pacing: sleepGate, initialPointer: CGPoint(x: 0, y: 0), stepInterval: 0.02,
          mouseSink: mouseSink, keyboardSink: keyboardSink)
        let task = Task { () -> Bool in
          do {
            _ = try await executor.run([.move(to: CGPoint(x: 500, y: 0), speed: 100)])
            return false
          } catch is CancellationError { return true } catch { return false }
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
        let cancelStart = uptime()
        task.cancel()
        let cancelled = await task.value
        cancelLatencies.append(Double(uptime() - cancelStart) / 1000)
        if !cancelled || mouseSink.releaseCount < 1 || keyboardSink.releaseCount < 1 { cancelOK = false }
      } catch { cancelOK = false }
    }
    add("cancel_local_move", ok: cancelOK, reason: "cancellation did not stop/release input",
        extras: ["cancel_latency": summarize(cancelLatencies)])

    // 14. PauseGate cancellation while paused.
    var gateLatencies = [Double]()
    var pauseOK = true
    let pauseGate = PauseGate()
    for _ in 0..<5 {
      pauseGate.setPaused(true)
      let task = Task { () -> Bool in
        do { try await pauseGate.waitIfPaused(); return false }
        catch is CancellationError { return true } catch { return false }
      }
      try? await Task.sleep(nanoseconds: 10_000_000)
      let cancelStart = uptime()
      task.cancel()
      let cancelled = await task.value
      gateLatencies.append(Double(uptime() - cancelStart) / 1000)
      if !cancelled || pauseGate.waitingCount != 0 { pauseOK = false }
    }
    pauseGate.reset()
    add("pause_gate_cancel", ok: pauseOK, reason: "paused waiter was not released on cancel",
        extras: ["cancel_latency": summarize(gateLatencies)])

    let totalMs = round3(Double(uptime() - started) / 1_000_000)
    let passed = scenarios.filter { ($0["ok"] as? Bool) == true }.count
    var report: [String: Any] = [
      "benchmark": "skyflare-offline",
      "version": 1,
      "note": "Deterministic local computation and synthetic sinks only; no network, real input, screen capture, Accessibility tree reads or Keychain access.",
      "os": ProcessInfo.processInfo.operatingSystemVersionString,
      "generated_at": ISO8601DateFormatter().string(from: Date()),
      "total_ms": totalMs,
      "scenarios": scenarios,
      "summary": ["total": scenarios.count, "passed": passed, "failed": scenarios.count - passed],
    ]
    if !failureReasons.isEmpty { report["failures"] = failureReasons }
    let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
    if passed != scenarios.count { exit(1) }
  }
}
