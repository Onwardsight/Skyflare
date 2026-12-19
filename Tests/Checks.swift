// SPDX-FileCopyrightText: 2026 OnwardSight
// SPDX-License-Identifier: GPL-3.0-only

import Cocoa

@main struct Checks {
  static func main() async throws {
    var count = 0
    func check(_ passed: Bool, _ desc: String) {
      precondition(passed, desc)
      count += 1
    }
    for (name, args) in [
      ("shell", "{}"), ("open_app", #"{"app":"Terminal"}"#),
      ("navigate_url", #"{"url":"file:///tmp/test"}"#),
      ("navigate_url", #"{"url":"javascript:alert(1)"}"#),
      ("click_element", #"{"target":"付款"}"#),
      ("wait", #"{"ms":true}"#), ("wait", #"{"ms":5001}"#),
      ("wait", #"{"ms":"500"}"#), ("get_active_window", #"{"extra":1}"#),
      ("type_text", #"{"target":"密码","text":"a"}"#),
      ("press_key", #"{"key":"cmd+delete"}"#), ("find_element", "{}"),
    ] { check((try? Call.decode(name, args)) == nil, name) }
    for t in Tool.allCases { check(JSONSerialization.isValidJSONObject(t.schema), t.rawValue) }
    check(SafetyEngine.confirmation(Call(.press_key, ["key": "return"])), "submit")
    check(SafetyEngine.confirmation(Call(.type_text)), "cloud mutation")
    check(
      (try? Call.decode(
        "mark_screen",
        ##"{"x":10,"y":0,"width":40,"height":90,"style":"ellipse","color":"#123456","label":"入口","stroke":3,"seconds":5}"##
      )) != nil, "mark")
    check(
      (try? Call.decode(
        "mark_screen",
        ##"{"x":10,"y":0,"width":40,"height":90,"style":"web","color":"#123456","label":"入口","stroke":3,"seconds":5}"##
      )) == nil, "style")
    check((try? Decision.decode("open_app", #"{"app":"Firefox"}"#)) == nil, "purpose required")
    var parser = StreamParser()
    try parser.consume(
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"open_app","arguments":"{\"app\":"}}]}}]}"#
    )
    check((try? parser.result()) == nil, "partial")
    try parser.consume(
      #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"Safari\",\"purpose\":\"打开浏览器\",\"expected\":\"前台可见\"}"}}]},"finish_reason":"tool_calls"}]}"#
    )
    try parser.consume(#"data: {"choices":[],"usage":{"total_tokens":123}}"#)
    check(
      try parser.result().call == Call(.open_app, ["app": "Safari"]) && parser.tokens == 123,
      "stream")
    final class Mock: Planner {
      var plans: [Call] = []
      var goals = [String]()
      func next(
        _ goal: String, _ state: SceneState, _ records: [ResultRecord], _ metrics: inout Metrics
      ) async throws -> Decision {
        goals.append(goal)
        guard !plans.isEmpty else { throw Failure("无更多步骤") }
        return Decision(call: plans.removeFirst(), purpose: "测试", expected: "测试")
      }
    }
    let mock = Mock()
    let agent = AgentCore(
      planner: mock, log: { _ in }, report: { _ in }, approve: { _ in false }, visual: { _ in })
    let finish = Call(.finish_task, ["step": "1", "evidence": "已观察到目标窗口"])
    mock.plans = [Call(.get_active_window), finish]
    try await agent.run("打开 Firefox")
    check(mock.goals == ["打开 Firefox", "打开 Firefox"], "simple task uses planner for both steps")
    mock.plans = [finish]
    do {
      try await agent.run("检查")
      fatalError("evidence")
    } catch { check(error.localizedDescription.contains("完成依据"), "evidence") }
    mock.plans = [Call(.wait, ["ms": "2000"])]
    do {
      try await bounded(1) { try await agent.run("等待") }
      fatalError("deadline")
    } catch { check(error.localizedDescription == "操作超时", "timeout") }
    mock.plans = Array(repeating: Call(.wait, ["ms": "50"]), count: 4)
    do {
      try await agent.run("等待")
      fatalError("loop")
    } catch { check(error.localizedDescription.contains("重复"), "repeat") }
    mock.plans = [Call(.wait, ["ms": "900"]), Call(.open_app, ["app": "Firefox"])]
    let job = Task { try await agent.run("停止") }
    try await pause(150)
    job.cancel()
    _ = try? await job.value
    check(mock.plans.count == 1, "stop")

    // --- 0.3 轨道 B 新增边界测试 ---
    check(AppCatalog.resolve("Terminal") == nil, "blacklist terminal")
    check(AppCatalog.resolve("iTerm2") == nil, "blacklist iterm")
    check(AppCatalog.resolve("1Password") == nil, "blacklist 1password")
    check(AppCatalog.resolve("火狐浏览器") == "org.mozilla.firefox", "alias firefox")
    check(AppCatalog.resolve("谷歌浏览器") == "com.google.Chrome", "alias chrome")
    check(AppCatalog.resolve("微信") == "com.tencent.xinWeChat", "alias wechat")
    check(AppCatalog.isBrowser(bundle: "com.apple.Safari"), "browser check")

    let doctor = Doctor.check()
    check(doctor.items.count == 5, "doctor items with speech")
    check(!doctor.bundlePath.isEmpty, "doctor bundlePath")
    check(AppCatalog.resolve("Script Editor") == nil, "blacklist script editor")
    check(AppCatalog.resolve("Automator") == nil, "blacklist automator")
    check(!Apps.isControllable("com.apple.systempreferences"), "system settings view only")
    check(Apps.isControllable("com.apple.ScriptEditor2") == false, "script editor not controllable")

    check(InstantRouter.match("打开 Firefox")?.first == Call(.open_app, ["app": "Firefox"]), "instant open")
    check(InstantRouter.match("切换到 Safari")?.first == Call(.activate_app, ["app": "Safari"]), "instant switch activate")
    check(InstantRouter.match("向下滚动")?.first == Call(.scroll, ["lines": "-5"]), "instant scroll")
    check(InstantRouter.match("向下滚动 12 行")?.first == Call(.scroll, ["lines": "-12"]), "instant scroll lines")
    check(InstantRouter.match("清除标记")?.first == Call(.clear_marks), "instant clear")
    check(InstantRouter.match("打开 Firefox 并搜索人工智能") == nil, "instant reject complex")

    check(!SafetyEngine.privateText("年度报告 2026"), "year 2026 not private")
    check(!SafetyEngine.privateText("search_input_box_desktop_header_container_v2"), "long search id not private")
    check(!SafetyEngine.privateText("how-to-build-mac-app-2026-swiftui"), "url slug not private")
    check(!SafetyEngine.credentialField("search_input_box_desktop_header_container_v2"), "long search id not credential")
    check(SafetyEngine.credentialField("请输入密码"), "password field detected")
    check(SafetyEngine.privateText("482910"), "6-digit otp private")
    check(SafetyEngine.privateText("sk-1234567890abcdef"), "api key private")
    check(SafetyEngine.privateText("aB3dE6gH9jK2mN5pQ8sT1vW4yZ7cF0hL"), "high-entropy 32-char token private")
    check(SafetyEngine.redactSensitive("key=sk-1234567890abcdef") == "key=[已脱敏]", "redact key")

    check(
      PerceptionEngine.classifyNode(
        role: "AXTextField", subrole: "AXSecureTextField", title: "", description: "",
        placeholder: "", domID: "", identifier: "", visible: true)
        == .blockWindow("可见密码框 (AXTextField)"), "visible secure field blocks window")
    check(
      PerceptionEngine.classifyNode(
        role: "AXTextField", subrole: "AXSecureTextField", title: "", description: "",
        placeholder: "", domID: "", identifier: "", visible: false) == .dropNode,
      "hidden secure field dropped without blocking window")
    check(
      PerceptionEngine.classifyNode(
        role: "AXSearchField", subrole: "", title: "搜索", description: "", placeholder: "搜索或输入网址",
        domID: "search_input_box_desktop_header_container_v2", identifier: "", visible: true)
        == .allow, "normal search field allowed")
    check(
      PerceptionEngine.classifyNode(
        role: "AXLink", subrole: "", title: "忘记密码", description: "", placeholder: "", domID: "",
        identifier: "", visible: true) == .dropNode, "forgot password link dropped locally")
    check(
      PerceptionEngine.classifyNode(
        role: "AXButton", subrole: "", title: "SkydiveLite_Release_Build_2026_arm64",
        description: "", placeholder: "", domID: "", identifier: "", visible: true) == .allow,
      "long release button allowed")

    let normalOpen = Call(.open_app, ["app": "Safari"])
    check(SafetyEngine.evaluate(normalOpen) == .fastPath, "open_app fastPath")

    let ollamaCfg = Config(base: "http://127.0.0.1:11434/v1", model: "qwen2.5:7b", provider: .ollama)
    check((try? ollamaCfg.endpoint())?.path.hasSuffix("/v1/chat/completions") == true, "local ollama http allowed")
    let fullEndpointCfg = Config(base: "https://api.deepseek.com/chat/completions", model: "deepseek-flash", provider: .deepseek)
    check((try? fullEndpointCfg.endpoint())?.absoluteString == "https://api.deepseek.com/chat/completions", "no double chat/completions")
    let insecureCfg = Config(base: "http://example.com/v1", model: "gpt-4o", provider: .custom)
    check((try? insecureCfg.endpoint()) == nil, "remote http rejected")

    var compatParser = StreamParser()
    try compatParser.consume(": keep-alive")
    try compatParser.consume(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"open_app","arguments":"{\"app\":\"Safari\",\"purpose\":\"打开\",\"expected\":\"可见\"}"}}]},"finish_reason":"stop"}]}"#)
    try compatParser.consume(#"data: {"usage":{"total_tokens":42}}"#)
    check((try? compatParser.result().call) == Call(.open_app, ["app": "Safari"]) && compatParser.tokens == 42, "stream compat stop & usage-only")

    let instantMock = Mock()
    let dryAgent = AgentCore(
      planner: instantMock, log: { _ in }, report: { _ in }, approve: { _ in false },
      visual: { _ in }, mode: .dryRun, instantRouting: true)
    try await dryAgent.run("打开 Safari")
    check(instantMock.goals.isEmpty, "instant dryRun skips planner")

    var clearVisualCount = 0
    let clearAgent = AgentCore(
      planner: instantMock, log: { _ in }, report: { _ in }, approve: { _ in false },
      visual: { if case .clear = $0 { clearVisualCount += 1 } }, mode: .guide, instantRouting: true)
    try await clearAgent.run("清除标记")
    check(clearVisualCount == 1 && instantMock.goals.isEmpty, "instant clear_marks in guide mode")

    var dryApprove = 0
    let dryFalseFinishMock = Mock()
    dryFalseFinishMock.plans = [Call(.open_app, ["app": "Safari"]), Call(.finish_task, ["step": "1", "evidence": "已打开"])]
    let dryNoFalseAgent = AgentCore(
      planner: dryFalseFinishMock, log: { _ in }, report: { _ in },
      approve: { _ in dryApprove += 1; return true }, visual: { _ in }, mode: .dryRun, instantRouting: false)
    try await dryNoFalseAgent.run("打开 Safari")
    check(dryApprove == 0, "dryRun never triggers approve")
    check(ResultRecord(tool: .open_app, ok: true, message: "ok", ms: 0, simulated: true).simulated == true, "simulated record flag")

    // --- 0.3 协助 Astra 的底层回归测试 ---
    let sysAX = AXUIElementCreateSystemWide()
    var domNode = Node(ref: sysAX, role: "AXButton", label: "提交", web: true, focus: false, rect: nil, depth: 1)
    domNode.domIdentifier = "submit-btn"
    domNode.title = "提交"
    var idNode = Node(ref: AXUIElementCreateApplication(1), role: "AXButton", label: "提交", web: true, focus: false, rect: nil, depth: 1)
    idNode.identifier = "secondary-submit"
    idNode.title = "提交"
    let routerNode = Node(ref: AXUIElementCreateApplication(2), role: "AXButton", label: "AX86U 路由器", web: true, focus: false, rect: nil, depth: 1, title: "AX86U 路由器")
    let dup1 = Node(ref: AXUIElementCreateApplication(3), role: "AXButton", label: "确认", web: true, focus: false, rect: CGRect(x: 0, y: 0, width: 40, height: 20), depth: 1, title: "确认")
    let dup2 = Node(ref: AXUIElementCreateApplication(4), role: "AXButton", label: "确认", web: true, focus: true, rect: CGRect(x: 0, y: 30, width: 40, height: 20), depth: 1, title: "确认")
    let state = SceneState(pid: 1, bundle: "com.apple.Safari", name: "Safari", title: "Test", page: "https://example.com", nodes: [domNode, idNode, routerNode, dup1, dup2], window: nil, sensitive: false)
    check((try? state.locate("AXDOMIdentifier:submit-btn"))?.domIdentifier == "submit-btn", "locate domId")
    check((try? state.locate("AXIdentifier:secondary-submit"))?.identifier == "secondary-submit", "locate identifier")
    check((try? state.locate("AXButton:提交")) == nil, "locate ambiguous same-role throws")
    check((try? state.locate("AX86U 路由器", button: true))?.label == "AX86U 路由器", "locate AX-prefixed label")
    check((try? state.locate("确认", button: true)) == nil, "ambiguous focus does not silently win")

    check(InputArbiter.eventTag != 0, "arbiter eventTag non-zero")
    InputArbiter.releaseAll()

    let gate = FrameGate(cols: 8, rows: 8, threshold: 6)
    let frame1 = [UInt8](repeating: 100, count: 64)
    check(gate.feed(luma: frame1, width: 8, height: 8) == CGRect(x: 0, y: 0, width: 8, height: 8), "gate first frame")
    check(gate.feed(luma: frame1, width: 8, height: 8) == nil, "gate identical frame")
    var frame2 = frame1
    frame2[2 * 8 + 3] = 104
    check(gate.feed(luma: frame2, width: 8, height: 8) == nil, "gate below threshold preserves baseline")
    frame2[2 * 8 + 3] = 108
    let dirty = gate.feed(luma: frame2, width: 8, height: 8)
    check(dirty != nil && dirty!.contains(CGPoint(x: 3, y: 2)), "gate dirty rect")

    check(Apps.isControllable("com.apple.Notes"), "notes controllable")
    check(Apps.isControllable("com.apple.finder"), "finder controllable")

    let tabNode = Node(ref: AXUIElementCreateApplication(5), role: "AXTabButton", label: "所有 iCloud", web: false, focus: false, rect: nil, depth: 1, title: "所有 iCloud")
    let notesState = SceneState(pid: 2, bundle: "com.apple.Notes", name: "备忘录", title: "备忘录", page: "", nodes: [tabNode], window: nil, sensitive: false)
    check((try? notesState.locate("所有 iCloud", button: true))?.role == "AXTabButton", "locate AXTabButton in Notes")

    check(ModelGateway.buildUserContent(contextJSON: "{}", imageDataURL: nil) as? String == "{}", "text-only user content")
    let mm = ModelGateway.buildUserContent(contextJSON: "{}", imageDataURL: "data:image/jpeg;base64,AAA") as? [[String: Any]]
    check(mm?.count == 2 && (mm?[1]["type"] as? String) == "image_url", "multimodal user content")

    let arbiter = InputArbiter()
    check(!arbiter.interruptOnUserInput, "physical mouse does not interrupt by default")
    if let wikiTarget = URL(string: "https://wikipedia.org") {
      check(
        ActionEngine.urlMatchesNavigation(
          target: wikiTarget, current: "https://zh.wikipedia.org/wiki/%E4%B8%AD%E5%8D%8E%E4%BA%BA%E6%B0%91%E5%85%B1%E5%92%8C%E5%9B%BD"),
        "wikipedia subdomain redirect matched")
    }

    print("PASS", count)
  }
}
