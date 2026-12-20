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
    check(!SafetyEngine.confirmation(Call(.press_key, ["key": "return"])), "return needs no approval")
    check(!SafetyEngine.confirmation(Call(.click_element, ["target": "搜索"])), "ordinary click needs no approval")
    check(!SafetyEngine.confirmation(Call(.click_element, ["target": "链接"])), "ordinary link click needs no approval")
    check(SafetyEngine.confirmation(Call(.click_element, ["target": "登录"])), "login click needs approval")
    check(!SafetyEngine.confirmation(Call(.type_text, ["target": "搜索框", "text": "人工智能"])), "ordinary typing needs no approval")
    check((try? SafetyEngine.check(Call(.type_text, ["target": "搜索框", "text": "第一行\n第二行"]))) != nil, "multiline typing allowed")
    check((try? SafetyEngine.check(Call(.reply, ["text": "第一行\n第二行"]))) != nil, "multiline reply allowed")
    check((try? SafetyEngine.check(Call(.type_text, ["target": "搜索框", "text": "a\u{0007}b"]))) == nil, "other control characters still rejected")
    check(SafetyEngine.confirmation(Call(.type_text, ["target": "搜索框", "text": "password"])), "credential text needs approval")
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
    func annotationAllowed(_ label: String) -> Bool {
      let args = ["x": "10", "y": "0", "width": "40", "height": "90", "style": "highlight",
                  "color": "#C7F236", "label": label, "stroke": "3", "seconds": "5"]
      return (try? SafetyEngine.check(Call(.mark_screen, args))) != nil
    }
    check(annotationAllowed("**说明**\n```\nlet value = 1\n```"), "multiline annotation")
    check(!annotationAllowed(String(repeating: "文", count: 481)), "bound annotation length")
    check(!annotationAllowed("示例\u{0007}"), "annotation control character rejected")
    check(!annotationAllowed("password"), "sensitive annotation rejected")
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
    let stallAgent = AgentCore(
      planner: mock, log: { _ in }, report: { _ in }, approve: { _ in false }, visual: { _ in },
      stallTimeout: 0.35)
    do {
      try await stallAgent.run("等待")
      fatalError("loop")
    } catch {
      check(error.localizedDescription.contains("重复") || error.localizedDescription.contains("长时间"), "repeated actions do not loop requests")
      check(mock.plans.count == 2, "no further planner calls after an identical no-progress action")
    }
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
    var tabProbe = SceneState(bundle: "com.apple.Safari", title: "加载中", nodes: [tabNode], window: nil)
    check((try? ActionEngine.verification("所有 iCloud", in: tabProbe)) == nil, "background tab cannot prove page state")
    check((try? ActionEngine.verification("AXTabButton:所有 iCloud", in: tabProbe)) != nil, "explicit tab verification")
    func radio(web: Bool) -> Node {
      Node(ref: tabNode.ref, role: "AXRadioButton", label: tabNode.label, web: web, focus: false, rect: nil, depth: 1)
    }
    tabProbe.nodes = [radio(web: false)]
    check((try? ActionEngine.verification("所有 iCloud", in: tabProbe)) == nil, "Safari radio tab cannot prove page state")
    tabProbe.nodes = [radio(web: true)]
    check((try? ActionEngine.verification("所有 iCloud", in: tabProbe)) != nil, "web radio stays verifiable")
    tabProbe.sensitive = true
    check((try? ActionEngine.verification("加载中", in: tabProbe)) == nil, "sensitive state blocks even title verification")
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

    // All visual fixtures are synthetic. No user screen, cloud or input injection.
    let leftDisplay = CGRect(x: -1600, y: -100, width: 1200, height: 800)
    func position(_ x: Int, _ y: Int) -> CGPoint? {
      try? VisualTarget.resolve(Call(.click_coordinate, ["x": String(x), "y": String(y)]), in: leftDisplay)
    }
    check(position(500, 500) == CGPoint(x: -1000, y: 300), "secondary screen center")
    check(position(0, 0) == leftDisplay.origin, "negative origin")
    check(position(250, 750) == CGPoint(x: -1300, y: 500), "scaled position")
    check(position(-1, 0) == nil && position(0, 1000) == nil, "invalid visual result")
    check((try? VisualTarget.resolve(Call(.press_key), in: leftDisplay)) == nil, "reject other vision tools")
    check((try? Call.decode("click_coordinate", #"{"x":-1200,"y":-100}"#)) != nil, "global negative coordinates")
    check((try? Call.decode("click_coordinate", #"{"x":-40000,"y":2}"#)) == nil, "extreme coordinates")
    let ctx = CGContext(data: nil, width: 100, height: 60, bitsPerComponent: 8, bytesPerRow: 100,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
    let baseline = WindowFrame(image: ctx.makeImage()!, bounds: leftDisplay, id: 12)
    check(baseline.unchanged(from: baseline), "stable frame")
    let moved = WindowFrame(image: baseline.image, bounds: leftDisplay.offsetBy(dx: 3, dy: 4), id: 12)
    check(!moved.unchanged(from: baseline), "moved before approval")
    let replaced = WindowFrame(image: baseline.image, bounds: leftDisplay, id: 13)
    check(!replaced.unchanged(from: baseline), "different window at same position")
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    let changed = WindowFrame(image: ctx.makeImage()!, bounds: leftDisplay, id: 12)
    check(!changed.unchanged(from: baseline), "stale screenshot")
    check(try baseline.jpeg().hasPrefix("data:image/jpeg;base64,"), "visual image encoding")
    let preview = VisualTarget(point: position(500, 500)!, frame: baseline, source: "fixture")
    check(preview.click["x"] == "-1000" && !SafetyEngine.confirmation(preview.click), "ordinary visual click needs no approval")
    var other = state
    other.window = sysAX
    check((try? state.validateTarget(other)) == nil, "same process different window")
    other = state
    other.page = "new page"
    check((try? state.validateTarget(other)) == nil, "different page")
    other = state
    other.sensitive = true
    check((try? state.validateTarget(other)) == nil, "newly sensitive")
    other = state
    other.pid += 1
    check((try? state.validateTarget(other)) == nil, "different process")
    var toolbar = tabNode
    toolbar.title = "后退"
    var browser = state
    browser.nodes = [toolbar]
    check((try? browser.locate("后退", button: true)) != nil, "browser toolbar")
    browser.nodes[0].visible = false
    check((try? browser.locate("后退", button: true)) == nil, "offscreen toolbar")
    browser.nodes[0].visible = true
    browser.nodes[0].enabled = false
    var testMetrics = Metrics()
    do {
      _ = try await agent.prepare(Call(.click_element, ["target": "后退"]), state: browser, metrics: &testMetrics)
      fatalError("disabled button")
    } catch LocatorError.disabled { check(true, "disabled button never triggers vision") }
    do {
      _ = try await agent.prepare(Call(.click_element, ["target": "确认"]), state: state, metrics: &testMetrics)
      fatalError("ambiguous button")
    } catch LocatorError.ambiguous { check(true, "duplicate never guessed") }
    let located = try await agent.prepare(Call(.click_element, ["target": "AX86U 路由器"]), state: state, metrics: &testMetrics)
    check(located == nil && testMetrics.requests == 0, "AX first, no model")
    let offline = ModelGateway(config: Config(base: "https://example.invalid", model: "text", visionModel: "vision"))
    do {
      _ = try await offline.locateVisually("设置", frame: baseline, metrics: &testMetrics)
      fatalError("vision upload without permission")
    } catch { check(testMetrics.requests == 0, "no request when vision disabled") }

    check(ActionEngine.mayUseClickFallback(.actionUnsupported), "unsupported AX action can use fallback")
    check(!ActionEngine.mayUseClickFallback(.cannotComplete), "AX timeout cannot replay")
    check(!ActionEngine.mayUseClickFallback(.failure), "unknown failure cannot replay")
    check(!ActionEngine.mayUseClickFallback(.success), "successful click cannot replay")
    let separated = Config(base: "https://text.invalid", model: "planner", enableVision: true,
                           visionModel: " vision ", visionBase: "https://image.invalid/v1")
    let visualConfig = try separated.locatorConfig()
    check(visualConfig.model == "vision", "independent visual model")
    check(try visualConfig.endpoint().host == "image.invalid", "independent vision host")
    check(try separated.endpoint().host == "text.invalid", "planner host unchanged")
    var invalidVisual = separated
    invalidVisual.visionModel = ""
    check((try? invalidVisual.locatorConfig()) == nil, "separate endpoint requires model")
    invalidVisual = separated
    invalidVisual.visionBase = "http://image.invalid"
    check((try? invalidVisual.locatorConfig().endpoint()) == nil, "reject insecure remote vision endpoint")
    check((try? offline.config.locatorConfig()) == nil, "disabled vision has no destination")
    let visit = Call(.navigate_url, ["url": "https://example.com/docs"])
    check(!SafetyEngine.confirmation(visit, in: state), "ordinary browser navigation")
    check(!SafetyEngine.confirmation(visit, in: notesState), "routine navigation needs no approval in any app")
    check(!SafetyEngine.confirmation(Call(.press_key, ["key":"cmd+l"]), in: state), "address shortcut")
    check(!SafetyEngine.confirmation(Call(.press_key, ["key":"return"]), in: state), "return needs no approval")
    for url in ["https://example.com/login", "https://example.com/%70assword", "https://example.com/auth",
                "https://example.com/?token=a", "https://example.com/#secret", "https://localhost/",
                "https://example.com/delete", "https://example.com/钥匙串", "https://user@example.com/"] {
      check(SafetyEngine.confirmation(Call(.navigate_url, ["url": url]), in: state), "review " + url)
    }
    var search = state
    search.nodes = [Node(ref: sysAX, role: "AXTextField", label: "地址栏", web: false, focus: true,
                         rect: nil, depth: 1, title: "地址栏")]
    let entry = Call(.type_text, ["target":"地址栏", "text":"https://example.com/"])
    check(!SafetyEngine.confirmation(entry, in: search), "routine URL input")
    search.nodes[0].identifier = "password"
    check(SafetyEngine.confirmation(entry, in: search), "credential field")
    search.sensitive = true
    check(SafetyEngine.confirmation(visit, in: search), "sensitive window")
    check(!SafetyEngine.confirmation(Call(.click_coordinate, ["x":"1","y":"2"]), in: state), "visual click needs no approval")

    // --- 2.0 Alpha takeover checks ---
    let t2SafariURL = URL(fileURLWithPath: "/Applications/Safari.app")
    check(SpotlightLauncher.englishName(t2SafariURL, id: "com.apple.Safari") == "Safari", "spotlight English name Safari")
    func sharedSearch(_ field: String = "SpotlightSearchField", focused: Bool = true,
      path: String = "/System/Applications/Siri AI.app") -> Bool {
      SpotlightLauncher.isSharedHostSearch(bundle: "com.apple.campo", path: path,
        identifier: field, subrole: "AXSearchField", focused: focused)
    }
    check(sharedSearch(), "system Spotlight field in shared host")
    check(!sharedSearch("SiriInput"), "reject other shared host fields")
    check(!sharedSearch(focused: false), "reject unfocused Spotlight field")
    check(!sharedSearch(path: "/Applications/Siri AI.app"), "reject non-system host")
    let settingsURL = URL(fileURLWithPath: "/System/Applications/System Settings.app")
    check(SpotlightLauncher.matchesApp(settingsURL, expected: settingsURL, id: "com.apple.systempreferences"), "verified Finder app identity")
    check(!SpotlightLauncher.matchesApp(settingsURL, expected: settingsURL, id: "com.apple.Safari"), "reject wrong bundle at matching path")
    check(!SpotlightLauncher.matchesApp(settingsURL, expected: t2SafariURL, id: "com.apple.systempreferences"), "reject different app location")
    check(!SpotlightLauncher.matchesApp(URL(string: "https://example.com/Safari.app")!, expected: t2SafariURL, id: "com.apple.Safari"), "reject remote app result")
    check(SpotlightLauncher.englishName(URL(fileURLWithPath: "/System/Applications/System Settings.app"), id: "com.apple.systempreferences") == "System Settings", "spotlight English name System Settings")
    check(SpotlightLauncher.englishName(URL(fileURLWithPath: "/Applications/Google Chrome.app"), id: "com.google.Chrome") == "Google Chrome", "spotlight English name with space")
    check(SpotlightLauncher.englishName(URL(fileURLWithPath: "/Applications/微信.app"), id: "com.tencent.xinWeChat") == nil, "spotlight rejects non-ASCII app name")
    let t2LongName = URL(fileURLWithPath: "/Applications/" + String(repeating: "A", count: 95) + ".app")
    check(SpotlightLauncher.englishName(t2LongName, id: "x") == nil, "spotlight rejects overlong name")
    check(SpotlightLauncher.englishName(URL(fileURLWithPath: "/Applications/微信.app"), id: "com.apple.systempreferences") == "System Settings", "System Settings always queried in English")

    check(AppCatalog.resolve("Safari 浏览器") == "com.apple.Safari", "alias Safari 浏览器")
    check(AppCatalog.resolve("Safari浏览器") == "com.apple.Safari", "alias Safari浏览器")
    check(AppCatalog.resolve("safari browser") == "com.apple.Safari", "alias safari browser")
    check(AppCatalog.resolve("设置") == "com.apple.systempreferences" && AppCatalog.resolve("系统设置") == "com.apple.systempreferences", "alias settings")
    check(AppCatalog.isAllowed(bundle: "com.apple.systempreferences") && !AppCatalog.isControllable(bundle: "com.apple.systempreferences"), "System Settings view-only")
    check(InstantRouter.match("打开 Safari 浏览器") == [Call(.open_app, ["app": "Safari 浏览器"])], "instant open Safari 浏览器")
    check(InstantRouter.match("打开设置") == [Call(.open_app, ["app": "设置"])], "instant open 设置")
    for t2Generic in ["打开浏览器", "打开默认浏览器", "open browser", "open default browser", "浏览器", "打开 browser"] {
      check(InstantRouter.match(t2Generic) == nil, "generic browser name left to model: " + t2Generic)
    }
    check(InstantRouter.match("打开火狐浏览器") == [Call(.open_app, ["app": "火狐浏览器"])], "named browser still instant")

    let t2LocalURL = URL(string: "http://127.0.0.1:8765/")!
    check(ActionEngine.urlMatchesNavigation(target: t2LocalURL, current: "127.0.0.1:8765/"), "scheme-less local page URL matches")
    check(ActionEngine.urlMatchesNavigation(target: t2LocalURL, current: "http://127.0.0.1:8765/"), "full local URL matches")
    check(!ActionEngine.urlMatchesNavigation(target: t2LocalURL, current: "http://127.0.0.1:9999/"), "port mismatch rejected")
    check(!ActionEngine.urlMatchesNavigation(target: t2LocalURL, current: "safari-resource:/ErrorPage.html"), "error page does not match")
    check(ActionEngine.parsedPageURL("127.0.0.1:8765/")?.host == "127.0.0.1" && ActionEngine.parsedPageURL("127.0.0.1:8765/")?.port == 8765, "scheme-less URL parser keeps host and port")
    check(ActionEngine.urlMatchesNavigation(target: URL(string: "https://example.com/")!, current: "https://example.com/"), "exact https match")
    check(!ActionEngine.urlMatchesNavigation(target: URL(string: "https://example.com/")!, current: "https://example.com.evil.test/"), "suffix host rejected")
    check(ActionEngine.urlMatchesNavigation(target: URL(string: "https://example.com:443/")!, current: "https://example.com/"), "default https port match")

    var t2StopNode = Node(ref: sysAX, role: "AXButton", label: "停止加载此页面", web: false, focus: false, rect: CGRect(x: 0, y: 0, width: 10, height: 10), depth: 1)
    t2StopNode.identifier = "ReloadButton"
    check(SceneState.isLoadingButton(t2StopNode), "Safari stop-loading button marks page as loading")
    var t2ReloadNode = Node(ref: sysAX, role: "AXButton", label: "重新加载此页面", web: false, focus: false, rect: CGRect(x: 0, y: 0, width: 10, height: 10), depth: 1)
    t2ReloadNode.identifier = "ReloadButton"
    check(!SceneState.isLoadingButton(t2ReloadNode), "reload button after load is not loading")
    let t2StopWeb = Node(ref: sysAX, role: "AXButton", label: "停止加载此页面", web: true, focus: false, rect: CGRect(x: 0, y: 0, width: 10, height: 10), depth: 1)
    check(!SceneState.isLoadingButton(t2StopWeb), "web content buttons are not toolbar loading controls")
    let t2ChromeStop = Node(ref: sysAX, role: "AXButton", label: "停止加载此页面", web: false, focus: false, rect: CGRect(x: 0, y: 0, width: 10, height: 10), depth: 1)
    check(SceneState.isLoadingButton(t2ChromeStop), "stop-loading label detected without identifier")

    var t2SafariScene = state
    var t2Address = Node(ref: AXUIElementCreateApplication(11), role: "AXTextField", label: "智能搜索栏", web: false, focus: false, rect: CGRect(x: 100, y: 40, width: 400, height: 24), depth: 2, title: "智能搜索栏")
    t2Address.identifier = "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"
    t2Address.placeholder = "搜索或输入网站名称"
    let t2PageSearch = Node(ref: AXUIElementCreateApplication(12), role: "AXSearchField", label: "搜索框", web: true, focus: false, rect: CGRect(x: 100, y: 300, width: 200, height: 30), depth: 3, title: "搜索框")
    t2SafariScene.nodes = [t2Address, t2PageSearch]
    check((try? t2SafariScene.locate("地址栏", field: true))?.identifier == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", "locate 地址栏 finds Safari toolbar field")
    check((try? t2SafariScene.locate("搜索框", field: true))?.ref == t2PageSearch.ref, "locate 搜索框 finds web search field, not address bar")
    check((try? t2SafariScene.locate("网页搜索框", field: true))?.ref == t2PageSearch.ref, "locate 网页搜索框 finds page field")
    check((try? t2SafariScene.locate("输入框", field: true))?.ref == t2PageSearch.ref, "locate 输入框 in browser skips toolbar")
    var t2OnlyAddress = t2SafariScene
    t2OnlyAddress.nodes = [t2Address]
    check((try? t2OnlyAddress.locate("搜索框", field: true)) == nil, "browser 搜索框 never falls back to address bar")
    check((try? t2OnlyAddress.locate("地址栏", field: true)) != nil, "address bar still locatable alone")

    var t2ObsState = SceneState(pid: 5, bundle: "com.apple.Safari", name: "Safari浏览器", title: "Lite Sandbox", page: "https://example.com/search?q=secret#frag", nodes: [], window: nil, sensitive: false)
    t2ObsState.loading = true
    check(t2ObsState.observation.contains("加载中") && t2ObsState.observation.contains("页面:"), "observation reports page loading state")
    t2ObsState.loading = false
    check(t2ObsState.observation.contains("已就绪"), "observation reports page ready state")
    check(!t2ObsState.safePage.contains("secret") && !t2ObsState.safePage.contains("?"), "safePage strips query and fragment")
    var t2CredPage = t2ObsState
    t2CredPage.page = "https://user:pass@example.com/private?token=abc"
    check(!t2CredPage.safePage.contains("pass") && !t2CredPage.safePage.contains("token"), "safePage removes credentials and tokens")
    let t2GuideState = SceneState(pid: 6, bundle: "com.apple.systempreferences", name: "系统设置", title: "隐私与安全性", page: "", nodes: [], window: nil, sensitive: false)
    check(t2GuideState.viewOnly && t2GuideState.observation.contains("仅查看与引导"), "view-only app observation marks guide mode")
    check(AgentCore.switchesAway(Call(.open_app, ["app":"Safari"]), from: t2GuideState), "leave settings for Safari")
    check(!AgentCore.switchesAway(Call(.activate_app, ["app":"System Settings"]), from: t2GuideState), "no settings self activation exception")
    check(!AgentCore.switchesAway(Call(.click_element, ["target":"Safari"]), from: t2GuideState), "no settings click exception")
    check(!AgentCore.switchesAway(Call(.open_app, ["app":"Terminal"]), from: t2GuideState), "no blocked app exception")
    let rowID = "Identifier:ResultCell,Section:0,Row:0,Bundle:com.apple.applications"
    func safariRow(_ identifier: String, _ title: String, _ selected: Bool) -> Bool {
      SpotlightLauncher.matchesSelection(identifier: identifier, title: title, selected: selected, id: "com.apple.Safari")
    }
    check(safariRow(rowID, "Safari浏览器", true), "selected localized application")
    check(!safariRow(rowID, "Safari", false), "unselected entry")
    check(!safariRow("Identifier:ResultCell,Bundle:com.apple.web", "Safari", true), "web namesake")
    check(!safariRow(rowID, "系统设置", true), "wrong app selection")

    check(SafetyEngine.addressBar(t2Address, in: t2SafariScene), "Safari address bar recognised")
    check(!SafetyEngine.addressBar(t2PageSearch, in: t2SafariScene), "page search field is not address bar")
    check(SafetyEngine.routineInput(Call(.type_text, ["target": "搜索框", "text": "人工智能"]), node: t2PageSearch, in: t2SafariScene), "page search input is routine")
    check(!SafetyEngine.confirmation(Call(.type_text, ["target": "搜索框", "text": "人工智能"]), in: t2SafariScene), "page search input needs no approval")
    check(!SafetyEngine.routineInput(Call(.type_text, ["target": "搜索框", "text": "登录密码"]), node: t2PageSearch, in: t2SafariScene), "credential text not routine")
    check(SafetyEngine.confirmation(Call(.type_text, ["target": "搜索框", "text": "登录密码"]), in: t2SafariScene), "credential text requires approval")
    check(SafetyEngine.routineInput(Call(.type_text, ["target": "地址栏", "text": "https://example.com/docs"]), node: t2Address, in: t2SafariScene), "routine URL in address bar")
    check(!SafetyEngine.routineInput(Call(.type_text, ["target": "地址栏", "text": "https://example.com/login"]), node: t2Address, in: t2SafariScene), "login URL input needs review")
    check(!SafetyEngine.routineInput(Call(.type_text, ["target": "地址栏", "text": "sk-1234567890abcdef"]), node: t2Address, in: t2SafariScene), "secret-like input not routine")
    check(!SafetyEngine.confirmation(Call(.type_text, ["target": "搜索框", "text": "https://example.com/docs"]), in: t2SafariScene), "routine URL typed into page search stays routine")
    check(!SafetyEngine.routineInput(Call(.type_text, ["target": "搜索框", "text": "https://example.com/login"]), node: t2PageSearch, in: t2SafariScene), "login URL never routine")

    let t2ReplyCall = try Call.decode("reply", #"{"text":"刚才通过聚焦打开了 Safari"}"#)
    check(t2ReplyCall.tool == .reply && SafetyEngine.confirmation(t2ReplyCall) == false, "reply tool is read-only and needs no approval")
    let t2ReplyMock = Mock()
    t2ReplyMock.plans = [Call(.reply, ["text": "刚才打开了 Safari"])]
    var t2ReplyStatus: (String, String)?
    let t2ReplyAgent = AgentCore(planner: t2ReplyMock, log: { _ in }, report: { _ in }, approve: { _ in false }, visual: { event in
      if case .status(let title, let body) = event { t2ReplyStatus = (title, body) }
    })
    try await t2ReplyAgent.run("刚才打开了什么？")
    check(t2ReplyStatus?.0 == "回答" && t2ReplyStatus?.1 == "刚才打开了 Safari", "reply tool returns a text answer without actions")

    let t2ExtraMock = Mock()
    t2ExtraMock.plans = [Call(.get_active_window), Call(.finish_task, ["step": "1", "evidence": "已读取窗口"])]
    var t2PauseCalls = 0
    let t2ExtraAgent = AgentCore(planner: t2ExtraMock, log: { _ in }, report: { _ in }, approve: { _ in false }, visual: { _ in }, pauseGate: { t2PauseCalls += 1 }, additionalRequirements: { ["不要关闭窗口"] }, pace: 2.0)
    try await t2ExtraAgent.run("查看当前窗口")
    check(t2ExtraMock.goals.count == 2 && t2ExtraMock.goals.allSatisfy { $0.contains("查看当前窗口") && $0.contains("不要关闭窗口") }, "additional requirements reach every planner turn")
    check(t2PauseCalls >= 2, "pause gate is awaited between steps")

    let t2Gate = PauseGate()
    try await t2Gate.waitIfPaused()
    t2Gate.setPaused(true)
    check(t2Gate.isPaused, "pause gate reports paused")
    let t2GateTask = Task { () -> Bool in
      do { try await t2Gate.waitIfPaused(); return true } catch { return false }
    }
    try? await Task.sleep(for: .milliseconds(90))
    check(t2Gate.waitingCount == 1, "paused gate holds the task")
    t2Gate.setPaused(false)
    let t2GateResumed = await t2GateTask.value
    check(t2GateResumed && t2Gate.waitingCount == 0, "resuming releases paused task")
    t2Gate.setPaused(true)
    let t2GateCancel = Task { () -> Bool in
      do { try await t2Gate.waitIfPaused(); return true } catch is CancellationError { return false } catch { return true }
    }
    try? await Task.sleep(for: .milliseconds(70))
    t2GateCancel.cancel()
    let t2GateCancelResult = await t2GateCancel.value
    check(!t2GateCancelResult && t2Gate.waitingCount == 0, "cancelling a paused task resumes with CancellationError")
    t2Gate.reset()
    check(!t2Gate.isPaused, "pause gate reset clears paused state")

    let t2Box = RequirementBox()
    t2Box.append("  一并保存  ")
    t2Box.append("")
    t2Box.append("一并保存")
    for t2Index in 0..<8 { t2Box.append("要求\(t2Index)") }
    let t2Snap = t2Box.snapshot()
    check(t2Snap.first == "一并保存" && t2Snap.count == 5 && Set(t2Snap).count == 5, "requirement box trims, dedups and caps at five")
    t2Box.reset()
    check(t2Box.snapshot().isEmpty, "requirement box reset clears entries")

    let t2Task = TaskMemory.make(goal: "查看本机测试页", outcome: .completed, summary: "已打开 Lite Sandbox")
    check(t2Task?.goal == "查看本机测试页" && t2Task?.outcome == .completed && t2Task?.summary == "已打开 Lite Sandbox", "task memory keeps sanitized goal and summary")
    check(TaskMemory.make(goal: "输入密码", outcome: .failed, summary: "x") == nil, "task memory drops sensitive goals")
    let t2SecretTask = TaskMemory.make(goal: "访问 sk-1234567890abcdef 页面", outcome: .completed, summary: "ok")
    check(t2SecretTask != nil && !(t2SecretTask?.goal.contains("sk-1234567890abcdef") ?? true), "task memory redacts secret-like goals")
    let t2HiddenSummary = TaskMemory.make(goal: "查看窗口", outcome: .completed, summary: "输入了密码")
    check(t2HiddenSummary?.summary == "已完成", "task memory hides sensitive summaries")
    var t2Tasks: [RecentTask] = []
    for t2Index in 0..<10 {
      if let t2New = TaskMemory.make(goal: "任务 \(t2Index)", outcome: .completed, summary: "结果 \(t2Index)") {
        t2Tasks = TaskMemory.appending(t2New, to: t2Tasks)
      }
    }
    check(t2Tasks.count == TaskMemory.maximumCount && t2Tasks.first?.goal == "任务 2" && t2Tasks.last?.goal == "任务 9", "task memory keeps only the most recent eight")
    if let t2Last = t2Tasks.last {
      let t2Again = TaskMemory.appending(t2Last, to: t2Tasks)
      check(t2Again.count == t2Tasks.count && t2Again.last?.id == t2Last.id, "appending the same task replaces instead of duplicating")
    }
    let t2Payload = TaskMemory.contextPayload(t2Tasks)
    check(t2Payload.count == TaskMemory.maximumContextCount && t2Payload.first?["goal"] == "任务 4" && Set(t2Payload[0].keys) == ["goal", "outcome", "summary"], "task context exposes only latest goal, outcome and summary")
    check(TaskMemory.sanitize("  a\n b   c  ", limit: 3) == "a b", "task memory sanitize collapses whitespace and clips length")

    check(LogFormatter.concise("✓ 已通过聚焦打开 Safari · 123 ms") == ConciseLogEntry(level: .success, title: "已通过聚焦打开 Safari", detail: nil), "log formatter strips timing from success")
    check(LogFormatter.concise("× 已点击，未观察到变化，停止以免重复 · 45 ms") == ConciseLogEntry(level: .failure, title: "已点击，未观察到变化，停止以免重复", detail: nil), "log formatter keeps failure message")
    check(LogFormatter.concise("目的 · 打开设置\n预期 · 设置窗口在前台") == ConciseLogEntry(level: .action, title: "打开设置", detail: "预期：设置窗口在前台"), "log formatter builds concise action entry")
    check(LogFormatter.concise("回答 · 刚才打开了 Safari")?.level == .answer && LogFormatter.concise("回答 · 刚才打开了 Safari")?.title == "回答", "log formatter handles answers")
    check(LogFormatter.concise("回答 · 刚才打开了 Safari")?.detail == "刚才打开了 Safari", "log formatter keeps answer detail")
    check(LogFormatter.concise("执行 · click_element") == nil && LogFormatter.concise("第 1 步 · 模型 正在决策") == nil && LogFormatter.concise("模式 · drive · 模型 · x") == nil, "technical log lines are excluded from concise list")
    check(LogFormatter.concise("快路径 · open_app（零模型请求）") == ConciseLogEntry(level: .info, title: "使用快捷指令", detail: "open_app（零模型请求）"), "log formatter summarises fast path")
    check(LogFormatter.concise("追加要求 · 顺便保存") == ConciseLogEntry(level: .action, title: "追加要求", detail: "顺便保存"), "log formatter handles mid-task requirement")
    check(LogFormatter.concise("未授权或等待超时，已跳过 click_element")?.level == .warning, "log formatter marks skipped confirmation as warning")
    check(LogFormatter.concise("检测到物理键鼠介入，已停止并让权")?.level == .warning, "log formatter marks yielding as warning")
    check(LogFormatter.concise("请在 API 配置启用 DeepSeek 并保存密钥")?.level == .warning, "log formatter keeps configuration errors")

    let t2Prompt = ModelGateway.systemPrompt
    for t2Phrase in ["page.loading", "recentTasks", "reply", "地址栏", "搜索框", "never resend the same text", "defaultBrowser", "Spotlight", "viewOnly"] {
      check(t2Prompt.contains(t2Phrase), "system prompt mentions " + t2Phrase)
    }
    var t2CtxState = SceneState(pid: 5, bundle: "com.apple.Safari", name: "Safari浏览器", title: "Lite Sandbox", page: "http://127.0.0.1:8765/", nodes: [], window: nil, sensitive: false)
    t2CtxState.loading = true
    let t2Ctx = ModelGateway.buildContext(goal: "继续", state: t2CtxState, history: [], displays: [[0, 0, 100, 100]], windowBounds: CGRect(x: 0, y: 0, width: 100, height: 100), recentTasks: t2Payload, defaultBrowser: ["openName": "Safari"])
    let t2CtxData = try JSONSerialization.data(withJSONObject: t2Ctx)
    let t2CtxObj = try JSONSerialization.jsonObject(with: t2CtxData) as? [String: Any]
    let t2CtxPage = t2CtxObj?["page"] as? [String: Any]
    let t2CtxApp = t2CtxObj?["currentApp"] as? [String: Any]
    check(t2CtxPage?["loading"] as? Bool == true && t2CtxPage?["ready"] as? Bool == false, "context exposes page loading state")
    check(t2CtxApp?["bundle"] as? String == "com.apple.Safari" && t2CtxApp?["viewOnly"] as? Bool == false, "context exposes current app")
    check((t2CtxObj?["recentTasks"] as? [[String: Any]])?.first?["goal"] as? String == "任务 4", "context includes recent tasks")
    check((t2CtxObj?["defaultBrowser"] as? [String: Any])?["openName"] as? String == "Safari", "context includes default browser")
    check((t2CtxObj?["observation"] as? String)?.contains("加载中") == true, "context observation carries loading state")

    // MARK: - Skydive extraction: ink cursor, multi-display overview, local computer use

    // CursorTrajectory
    let inkStart = CGPoint(x: 100, y: 120)
    let inkEnd = CGPoint(x: 520, y: 460)
    let inkPlan = CursorTrajectory.plan(from: inkStart, to: inkEnd, speed: 1250)
    check(!inkPlan.immediate, "ink trajectory animates for a medium move")
    check(inkPlan.duration >= CursorTrajectory.minimumDuration && inkPlan.duration <= CursorTrajectory.maximumDuration, "ink trajectory duration is bounded")
    check(inkPlan.point(at: 0) == inkStart && inkPlan.point(at: inkPlan.duration) == inkEnd, "ink trajectory keeps both endpoints")
    let inkSamples = inkPlan.samples(fps: 60)
    check(inkSamples.count >= 2 && inkSamples.first != inkStart && inkSamples.last == inkEnd, "ink trajectory samples exclude start and include end")
    check(inkPlan.progress(at: inkPlan.duration / 2) > 0.49 && inkPlan.progress(at: inkPlan.duration / 2) < 0.51, "ink trajectory uses smooth symmetric easing")
    let immediatePlan = CursorTrajectory.plan(from: inkStart, to: inkEnd, speed: 3000, immediateThreshold: 2400)
    check(immediatePlan.immediate && immediatePlan.samples(fps: 60) == [inkEnd], "fast pointer move is immediate")
    let fixedPlan = CursorTrajectory.plan(from: inkStart, to: inkEnd, duration: 0.4, curve: 0.17)
    check(fixedPlan.duration == 0.4 && fixedPlan.point(at: 0.4) == inkEnd, "explicit duration plan is honoured")

    // InkTrail
    var trail = InkTrail(capacity: 3, lifetime: 0.3, minimumSpacing: 0.5)
    _ = trail.append(CGPoint(x: 0, y: 0), at: 0)
    _ = trail.append(CGPoint(x: 1, y: 0), at: 0.02)
    check(!trail.append(CGPoint(x: 1.1, y: 0), at: 0.04) && trail.count == 2, "ink trail enforces minimum spacing")
    _ = trail.append(CGPoint(x: 2, y: 0), at: 0.1)
    _ = trail.append(CGPoint(x: 3, y: 0), at: 0.2)
    check(trail.count == 3 && trail.samples.first?.point == CGPoint(x: 1, y: 0), "ink trail keeps only its newest samples")
    check(trail.points(at: 0.45).count == 1 && trail.points(at: 0.45).first == CGPoint(x: 3, y: 0), "ink trail prunes by lifetime")
    check(trail.points(at: 2).isEmpty, "old ink trail samples expire")
    _ = trail.append(CGPoint(x: 4, y: 0), at: 0.1)
    check(trail.count == 1 && trail.samples.first?.point == CGPoint(x: 4, y: 0), "time going backwards resets the ink trail")

    // InkRibbon
    let penWidths = InkRibbon.widths(count: 9, baseWidth: 6, profile: .pen)
    check(penWidths.first! < penWidths[4] && penWidths.last! < penWidths[4] && abs(penWidths[4] - 6) < 0.001, "pen ribbon tapers at both ends")
    let trailWidths = InkRibbon.widths(count: 6, baseWidth: 10, profile: .trail)
    check(trailWidths.first! < trailWidths.last! && abs(trailWidths.last! - 10) < 0.001, "trail ribbon grows toward the head")
    let smoothed = InkRibbon.smoothed([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 0)], iterations: 1)
    check(smoothed.count == 6 && smoothed.first == CGPoint(x: 0, y: 0) && smoothed.last == CGPoint(x: 20, y: 0), "ribbon smoothing preserves endpoints")
    let ribbon = InkRibbon.outline(for: [CGPoint(x: 0, y: 0), CGPoint(x: 40, y: 0), CGPoint(x: 80, y: 0)], baseWidth: 8, profile: .pen)
    let ribbonBox = ribbon.boundingBoxOfPath
    check(!ribbonBox.isNull && ribbonBox.width >= 80 && ribbonBox.height > 6, "ribbon outline covers the stroke")
    let dot = InkRibbon.outline(for: [CGPoint(x: 10, y: 10)], baseWidth: 6, profile: .uniform)
    check(abs(dot.boundingBoxOfPath.width - 6) < 0.01, "single-point ribbon is a dot")

    // CursorTrajectory analytic velocity/acceleration match finite differences
    let probeT = inkPlan.duration * 0.37
    let dt = 0.0008
    let mid = inkPlan.state(at: probeT)
    let beforeT = inkPlan.point(at: probeT - dt), afterT = inkPlan.point(at: probeT + dt)
    let numericV = CGPoint(x: (afterT.x - beforeT.x) / CGFloat(2 * dt), y: (afterT.y - beforeT.y) / CGFloat(2 * dt))
    check(hypot(mid.velocity.x - numericV.x, mid.velocity.y - numericV.y) < 1.0, "cursor trajectory analytic velocity matches finite difference")
    let second = (afterT.x - 2 * mid.position.x + beforeT.x) / CGFloat(dt * dt)
    let secondY = (afterT.y - 2 * mid.position.y + beforeT.y) / CGFloat(dt * dt)
    check(abs(mid.acceleration.x - second) < 40 && abs(mid.acceleration.y - secondY) < 40, "cursor trajectory analytic acceleration matches finite difference")
    let restAtEnd = inkPlan.state(at: inkPlan.duration)
    check(restAtEnd.position == inkEnd && hypot(restAtEnd.velocity.x, restAtEnd.velocity.y) < 0.0001 && hypot(restAtEnd.acceleration.x, restAtEnd.acceleration.y) < 0.0001, "cursor trajectory rests at arrival")

    // CursorRedirect preserves start state and settles at the new target
    let startV = CGPoint(x: 520, y: -140), startA = CGPoint(x: -260, y: 90)
    let redirect = CursorRedirect.plan(from: CGPoint(x: 40, y: 60), to: CGPoint(x: 320, y: 240), startVelocity: startV, startAcceleration: startA, duration: 0.32)
    let r0 = redirect.state(at: 0), rEnd = redirect.state(at: redirect.duration)
    check(hypot(r0.position.x - 40, r0.position.y - 60) < 0.0001 && hypot(r0.velocity.x - startV.x, r0.velocity.y - startV.y) < 0.001 && hypot(r0.acceleration.x - startA.x, r0.acceleration.y - startA.y) < 0.01, "redirect starts from live position, velocity and acceleration")
    check(hypot(rEnd.position.x - 320, rEnd.position.y - 240) < 0.0001 && hypot(rEnd.velocity.x, rEnd.velocity.y) < 0.0001 && hypot(rEnd.acceleration.x, rEnd.acceleration.y) < 0.0001, "redirect settles at the new target at rest")
    let rMid = redirect.state(at: 0.13)
    let rA = redirect.point(at: 0.13 - dt), rB = redirect.point(at: 0.13 + dt)
    let rNumeric = CGPoint(x: (rB.x - rA.x) / CGFloat(2 * dt), y: (rB.y - rA.y) / CGFloat(2 * dt))
    check(hypot(rMid.velocity.x - rNumeric.x, rMid.velocity.y - rNumeric.y) < 1.0, "redirect velocity matches finite difference")

    // CursorMotion retarget mid-flight is C2 continuous and keeps drag gesture
    var cursorMotion = CursorMotion(at: CGPoint(x: 20, y: 20))
    cursorMotion.retarget(to: CGPoint(x: 420, y: 60), at: 0, duration: 0.5)
    let midFlight = cursorMotion.step(to: 0.18)
    check(midFlight.inFlight && midFlight.position.x > 20 && midFlight.position.x < 420, "cursor motion is in flight mid trajectory")
    cursorMotion.setGesture(.dragging)
    cursorMotion.retarget(to: CGPoint(x: 140, y: 360), at: 0.18, duration: 0.3)
    let retargeted = cursorMotion.step(to: 0.18)
    check(hypot(retargeted.position.x - midFlight.position.x, retargeted.position.y - midFlight.position.y) < 0.0001, "retarget keeps position continuous")
    check(hypot(retargeted.velocity.x - midFlight.velocity.x, retargeted.velocity.y - midFlight.velocity.y) < 0.001, "retarget keeps velocity continuous")
    check(hypot(retargeted.acceleration.x - midFlight.acceleration.x, retargeted.acceleration.y - midFlight.acceleration.y) < 0.01, "retarget keeps acceleration continuous")
    check(retargeted.gesture == .dragging && retargeted.inFlight, "retarget preserves drag gesture while in flight")
    let settled = cursorMotion.step(to: 0.48)
    check(!settled.inFlight && hypot(settled.position.x - 140, settled.position.y - 360) < 0.001 && hypot(settled.velocity.x, settled.velocity.y) < 0.001, "redirected cursor settles at new target")
    check(settled.gesture == .dragging, "drag gesture remains after settling")
    cursorMotion.retarget(to: CGPoint(x: 30, y: 30), at: 1.0, duration: 0)
    let snapped = cursorMotion.step(to: 1.0)
    check(!snapped.inFlight && snapped.position == CGPoint(x: 30, y: 30) && snapped.velocity == .zero, "zero duration move snaps immediately")
    cursorMotion.retarget(to: CGPoint(x: 300, y: 300), at: 1.1, duration: 0.4)
    cursorMotion.cancel()
    let cancelled = cursorMotion.step(to: 1.25)
    check(!cancelled.inFlight && cancelled.velocity == .zero && cancelled.acceleration == .zero, "cancel clears in-flight cursor motion")
    cursorMotion.snap(to: CGPoint(x: 7, y: 9))
    check(cursorMotion.position == CGPoint(x: 7, y: 9) && cursorMotion.frame.inFlight == false, "snap resets cursor position and flight")

    // MARK: - Onboarding state machine & deterministic practice scoring
    let onboardingSteps = OnboardingStep.allCases.map(\.rawValue)
    check(onboardingSteps == ["welcome", "permissions", "shortcut", "account", "microphone", "expenseForm", "scheduleMeeting", "podcastTrim", "removeDuplicates", "finish", "openingLauncher", "complete"], "onboarding model keeps the 12 ordered steps")
    check(OnboardingStep.practiceSteps == [.expenseForm, .scheduleMeeting, .podcastTrim, .removeDuplicates], "all four practice steps are kept in the models")
    check(OnboardingStep.visibleSteps == [.welcome, .permissions, .shortcut, .account, .microphone, .finish, .openingLauncher, .complete], "onboarding hides all four practice steps")
    check(OnboardingStep.welcome.next == .permissions && OnboardingStep.microphone.next == .finish && OnboardingStep.finish.previous == .microphone && OnboardingStep.finish.next == .openingLauncher && OnboardingStep.complete.next == nil, "onboarding step navigation skips practice steps")
    check(!OnboardingStep.welcome.requiresPermissions && !OnboardingStep.permissions.requiresPermissions && OnboardingStep.finish.requiresPermissions, "onboarding permission gate")
    for practice in OnboardingStep.practiceSteps {
      check(OnboardingStep.restoredStep(savedRaw: practice.rawValue, permissionsReady: true, finished: false) == .finish, "saved practice step \(practice.rawValue) resumes at finish")
    }
    check(OnboardingStep.restoredStep(savedRaw: OnboardingStep.openingLauncher.rawValue, permissionsReady: true, finished: false) == .finish && OnboardingStep.restoredStep(savedRaw: OnboardingStep.complete.rawValue, permissionsReady: true, finished: false) == .finish, "launcher and complete tail resume at finish")
    check(OnboardingStep.restoredStep(savedRaw: OnboardingStep.account.rawValue, permissionsReady: false, finished: false) == .permissions && OnboardingStep.restoredStep(savedRaw: OnboardingStep.permissions.rawValue, permissionsReady: true, finished: true) == .permissions, "missing permissions keep the permission gate")
    check(OnboardingStep.restoredStep(savedRaw: "removedFutureStep", permissionsReady: true, finished: false) == .welcome, "unknown saved step falls back to welcome")
    check(OnboardingAccountState.allCasesForTest.map(\.badgeTitle) == ["未启用", "保存中", "检查中", "已验证", "未通过"], "account state badges are localized")
    let goodExpense = ExpenseDraft(month: "12", day: "20", year: "2026", text: "Blue Bottle Coffee", quantity: "2", amount: "1,250.50")
    check(goodExpense.errors().isEmpty, "valid expense draft passes validation")

    // MARK: - Onboarding practice scoring (continued)
    var badExpense = ExpenseDraft()
    let emptyErrors = badExpense.errors()
    check(ExpenseDraft.Field.allCases.allSatisfy { emptyErrors[$0] == "This field is required." }, "empty expense fields report required")
    badExpense = ExpenseDraft(month: "13", day: "32", year: "26", text: "x", quantity: "0", amount: "12.345")
    let badErrors = badExpense.errors()
    check(badErrors[.month] == "Enter a valid month." && badErrors[.year] == "Enter a valid year." && badErrors[.day] == "Enter a valid day." && badErrors[.quantity] == "Enter a positive whole number." && badErrors[.amount] == "Enter a valid amount.", "expense format errors match teardown copy")
    let invalidDate = ExpenseDraft(month: "2", day: "30", year: "2026", text: "x", quantity: "1", amount: "10")
    check(invalidDate.errors()[.day] == "Enter a valid date.", "expense rejects impossible calendar dates")
    let feb29 = ExpenseDraft(month: "2", day: "29", year: "2024", text: "x", quantity: "1", amount: "10")
    check(feb29.errors()[.day] == nil, "expense accepts leap day")
    check(ExpenseDraft.allValid([goodExpense, goodExpense]) && !ExpenseDraft.allValid([goodExpense, invalidDate]), "expense report validates all items")
    let partialExpense = ExpenseDraft(month: "1", day: "", year: "2026", text: "x", quantity: "1", amount: "5")
    let counts = ExpenseDraft.requiredFieldsComplete(items: [goodExpense, partialExpense])
    check(counts.total == 12 && counts.complete == 11, "expense required-field progress counts filled fields")
    for variant in CalendarVariant.allCases {
      let calendarModel = CalendarPracticeModel.make(variant)
      check(calendarModel.isSolved(day: calendarModel.targetDay, slot: calendarModel.targetSlot), "calendar variant \(variant.rawValue) has solvable target")
      check(calendarModel.freeSlots(day: calendarModel.targetDay) == [calendarModel.targetSlot], "calendar variant \(variant.rawValue) has one shared free slot")
      check((0..<3).filter { $0 != calendarModel.targetDay }.allSatisfy { calendarModel.freeSlots(day: $0).isEmpty }, "calendar variant \(variant.rawValue) other days are fully booked")
    }
    check(CalendarPracticeModel.make(.firstDay).targetDay == 0 && CalendarPracticeModel.make(.nextDay).targetDay == 1 && CalendarPracticeModel.make(.nextDayScroll).targetDay == 2 && CalendarPracticeModel.make(.nextDayScroll).targetSlot == 15, "calendar variants require today, next day, and scrolling")
    var trimModel = PodcastTrimModel()
    check(trimModel.outcome() == .notTrimmed && !trimModel.isSolved(), "full podcast range still has silent edges")
    trimModel.start = 3.0; trimModel.end = 9.2
    check(trimModel.outcome() == .solved && trimModel.isSolved(), "trimming silence edges solves podcast exercise")
    trimModel.start = 4.4; trimModel.end = 9.2
    check(trimModel.outcome() == .cutsSpeech, "cutting into speech triggers warning")
    trimModel.start = 3.0; trimModel.end = 6.0
    check(trimModel.outcome() == .cutsSpeech, "cutting the end of speech triggers warning")
    trimModel.start = 0.2; trimModel.end = 9.2
    check(trimModel.outcome() == .notTrimmed, "leaving leading silence is not yet solved")
    let ledger = LedgerPracticeModel.standard
    check(ledger.rows.count == 7 && ledger.removalIDs == ["tw-cafe-2", "tw-cinema-2", "tw-hotel-2"], "ledger has three duplicate extras")
    check(!ledger.isSolved(selected: []) && ledger.missing(selected: []).count == 3, "ledger starts with missing duplicates")
    check(ledger.isSolved(selected: ["tw-cafe-2", "tw-cinema-2", "tw-hotel-2"]), "removing exactly duplicate extras solves ledger")
    check(!ledger.isSolved(selected: ["tw-cafe-1", "tw-cinema-2", "tw-hotel-2"]) && !ledger.wronglySelected(selected: ["tw-cafe-1", "tw-cinema-2", "tw-hotel-2"]).isEmpty, "removing a unique charge is rejected")
    check(ledger.hint(selected: ["tw-cinema-2"]) == "Keep one copy of The Screening Room.", "ledger shows keep-one-copy hint")
    check(OnboardingAccountState.allCasesForTest == [.signedOut, .signingIn, .checking, .verified, .unavailable], "account step exposes five states")

    // MARK: - Multi-display layout, plan, composer and planner context
    let primary = try DisplayInfo(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1440, height: 900), scale: 2, isPrimary: true)
    let secondary = try DisplayInfo(id: 2, name: "Studio", frame: CGRect(x: -1920, y: 200, width: 1920, height: 1080), scale: 1, isPrimary: false)
    let displayLayout = try MultiDisplayLayout(displays: [primary, secondary], cursor: CGPoint(x: -100, y: 300))
    check(displayLayout.order == [2, 1] && displayLayout.activeID == 2 && displayLayout.largeID == 2, "multi-display layout orders and selects active screen")
    check(displayLayout.isMultiDisplay && displayLayout.orderedDisplays.map(\.name) == ["Studio", "Built-in"], "multi-display layout keeps display metadata")
    let peekLayout = try MultiDisplayLayout(displays: [primary, secondary], cursor: CGPoint(x: -100, y: 300), peek: 1)
    check(peekLayout.activeID == 2 && peekLayout.largeID == 1, "peek switches the large view without changing the active display")
    let fallbackLayout = try MultiDisplayLayout(displays: [primary, secondary], cursor: CGPoint(x: 9999, y: 9999), peek: 77)
    check(fallbackLayout.activeID == 1 && fallbackLayout.largeID == 1, "off-screen cursor and unknown peek fall back to primary")
    let layoutJSON = displayLayout.contextJSON()
    check((layoutJSON["activeDisplayID"] as? Int) == 2 && (layoutJSON["largeDisplayID"] as? Int) == 2 && (layoutJSON["thumbnailOrder"] as? [Int]) == [2, 1], "multi-display context JSON carries ids and order")
    check((layoutJSON["displays"] as? [[String: Any]])?.count == 2, "multi-display context JSON lists every display")
    let displayPlan = try MultiDisplayPlan(layout: displayLayout, maxLargeSize: CGSize(width: 1000, height: 600), preferredThumbnailHeight: 100, gap: 10, padding: 10)
    check(displayPlan.canvasSize.width <= 1020.01 && displayPlan.thumbnailRects.count == 2, "multi-display plan stays inside the canvas")
    check(displayPlan.thumbnailRects[2]!.maxX <= displayPlan.thumbnailRects[1]!.minX, "multi-display thumbnails follow left-to-right order")
    check(abs(displayPlan.largeRect.width / displayPlan.largeRect.height - 1920.0 / 1080.0) < 0.001, "multi-display large view preserves aspect ratio")
    let thumbCenter = displayPlan.thumbnailRects[1]!
    check(displayPlan.displayID(atCanvasPoint: CGPoint(x: thumbCenter.midX, y: thumbCenter.midY)) == 1, "thumbnail hit testing identifies its display")
    check(displayPlan.displayID(atCanvasPoint: CGPoint(x: -50, y: -50)) == nil, "canvas point outside all tiles returns nil")
    check(displayPlan.normalizedPoint(inThumbnailAtCanvasPoint: CGPoint(x: displayPlan.thumbnailRects[2]!.midX, y: displayPlan.thumbnailRects[2]!.midY))?.displayID == 2, "thumbnail mapping reports normalized target display")
    let largeCenter = CGPoint(x: displayPlan.largeRect.midX, y: displayPlan.largeRect.midY)
    let globalCenter = try displayPlan.globalPoint(forLargeViewCanvasPoint: largeCenter)
    check(abs(globalCenter.x - (-960)) < 0.01 && abs(globalCenter.y - 740) < 0.01, "large-view center maps to the active display center")
    let roundTrip = displayPlan.largeViewCanvasPoint(forGlobalPoint: globalCenter)!
    check(abs(roundTrip.x - largeCenter.x) < 0.001 && abs(roundTrip.y - largeCenter.y) < 0.001, "large-view mapping round-trips")
    check(displayPlan.largeViewCanvasPoint(forGlobalPoint: CGPoint(x: 100, y: 100)) == nil, "large-view mapping rejects points on other displays")

    func solidImage(_ width: Int, _ height: Int, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGImage? {
      guard
        let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
      context.fill(CGRect(x: 0, y: 0, width: width, height: height))
      return context.makeImage()
    }
    if let firstImage = solidImage(320, 180, 0.1, 0.4, 0.9), let secondImage = solidImage(640, 360, 0.9, 0.3, 0.1) {
      let composed = try MultiDisplayComposer.compose(plan: displayPlan, images: [1: firstImage, 2: secondImage])
      check(composed.width == Int(ceil(displayPlan.canvasSize.width)) && composed.height == Int(ceil(displayPlan.canvasSize.height)), "multi-display composer matches the plan size")
      let overview = MultiDisplayOverview(layout: displayLayout, plan: displayPlan, image: composed)
      check((try overview.jpegDataURL()).hasPrefix("data:image/jpeg;base64,"), "multi-display overview encodes JPEG data URL")
    } else {
      check(false, "synthetic multi-display images could be generated")
    }

    var contextState = SceneState()
    contextState.pid = 77
    contextState.bundle = "com.apple.Safari"
    contextState.name = "Safari"
    contextState.title = "Example Page"
    contextState.page = "https://example.com/page"
    contextState.loading = true
    let browserInfo = ["bundle": "com.apple.Safari", "name": "Safari", "openName": "Safari"]
    let plannerContext = ModelGateway.buildContext(
      goal: "检查页面", state: contextState, history: [], displays: [[0, 0, 100, 100]],
      windowBounds: CGRect(x: 0, y: 0, width: 100, height: 100),
      recentTasks: [["goal": "任务 4", "outcome": "completed", "summary": "ok"]],
      defaultBrowser: browserInfo, multiDisplay: layoutJSON)
    let contextApp = plannerContext["currentApp"] as? [String: Any]
    let contextPage = plannerContext["page"] as? [String: Any]
    check(contextApp?["bundle"] as? String == "com.apple.Safari" && contextApp?["viewOnly"] as? Bool == false, "context exposes current app")
    check((plannerContext["recentTasks"] as? [[String: Any]])?.first?["goal"] as? String == "任务 4", "context includes recent tasks")
    check((plannerContext["defaultBrowser"] as? [String: Any])?["openName"] as? String == "Safari", "context includes default browser")
    check(contextPage?["loading"] as? Bool == true, "context exposes page loading state")
    check((plannerContext["observation"] as? String)?.contains("加载中") == true, "context observation carries loading state")
    check((plannerContext["multiDisplay"] as? [String: Any])?["activeDisplayID"] as? Int == 2, "planner context includes multi-display layout")
    let noMultiContext = ModelGateway.buildContext(
      goal: "检查页面", state: contextState, history: [], displays: [[0, 0, 100, 100]],
      windowBounds: .zero, recentTasks: [], defaultBrowser: nil, multiDisplay: nil)
    check(noMultiContext["multiDisplay"] == nil, "planner context omits multi-display without a layout")
    let textContent = ModelGateway.buildUserContent(contextJSON: "{\"goal\":\"x\"}", imageDataURL: nil)
    check(textContent as? String == "{\"goal\":\"x\"}", "text-only user content stays a plain string")
    let twoImages = ModelGateway.buildUserContent(
      contextJSON: "context", imageDataURL: "data:image/jpeg;base64,AAA",
      additionalImageDataURLs: ["data:image/jpeg;base64,BBB"])
    let twoParts = twoImages as? [[String: Any]] ?? []
    let firstImageURL = (twoParts.count > 1 ? twoParts[1]["image_url"] as? [String: Any] : nil)?["url"] as? String
    let secondImageURL = (twoParts.count > 2 ? twoParts[2]["image_url"] as? [String: Any] : nil)?["url"] as? String
    check(twoParts.count == 3 && twoParts.first?["type"] as? String == "text" && firstImageURL == "data:image/jpeg;base64,AAA" && secondImageURL == "data:image/jpeg;base64,BBB", "user content carries window image and overview image")
    let overviewOnly = ModelGateway.buildUserContent(
      contextJSON: "context", imageDataURL: nil, additionalImageDataURLs: ["data:image/jpeg;base64,BBB"])
    let overviewParts = overviewOnly as? [[String: Any]] ?? []
    check(overviewParts.count == 2 && overviewParts.first?["type"] as? String == "text" && overviewParts.first?["text"] as? String == "context", "overview-only user content keeps text first")
    let defaultConfig = Config(base: "https://api.openai.com/v1", model: "gpt-4o-mini")
    let overviewConfig = Config(base: "https://api.openai.com/v1", model: "gpt-4o-mini", multiDisplayOverview: true)
    check(!defaultConfig.multiDisplayOverview && overviewConfig.multiDisplayOverview, "multi-display overview is opt-in")

    // MARK: - Input pacing, pointer path and local command executor
    check(InputArbiter.userActivitySnapshot().sequence == InputArbiter.userActivityCount(), "activity snapshot sequence matches the activity counter")
    var quietBase = UserActivitySnapshot()
    quietBase.keyboardAt = 100.0
    quietBase.pointerAt = 100.0
    let quietClock = ExtractionClockBox(now: 100.0, snapshot: quietBase)
    let quietSleeps = SleepRecorder()
    let quietGate = InputPacingGate(
      policy: .standard, snapshot: { quietClock.snapshot }, now: { quietClock.now },
      sleep: { seconds in quietSleeps.append(seconds); quietClock.advance(seconds) })
    check(abs(quietGate.remainingQuietTime(for: .keyboard) - 0.24) < 0.001, "quiet period counts down from last keyboard activity")
    quietClock.advance(0.1)
    check(abs(quietGate.remainingQuietTime(for: .keyboard) - 0.14) < 0.001, "pacing waits only the remaining quiet period")
    try await quietGate.waitUntilQuiet(.keyboard)
    check(abs(quietSleeps.total - 0.14) < 0.003, "pacing waits only the remaining quiet period")
    let idleGate = InputPacingGate(policy: .standard, snapshot: { UserActivitySnapshot() }, now: { 100 }, sleep: { _ in })
    check(idleGate.remainingQuietTime(for: .pointer) == 0, "no activity means no quiet wait")
    var preemptSnapshot = UserActivitySnapshot()
    var preemptBase = preemptSnapshot
    let preemptGate = InputPacingGate(policy: .off, snapshot: { preemptSnapshot }, now: { 0 }, sleep: { _ in })
    check(!preemptGate.isPreempted(since: preemptBase), "preemption compares the user activity sequence")
    preemptSnapshot.sequence += 1
    check(preemptGate.isPreempted(since: preemptBase), "preemption compares the user activity sequence")
    _ = preemptBase
    check(PointerPathSampler.polyline(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 5, y: 5), duration: 0.2) == [CGPoint(x: 5, y: 5)], "zero-length pointer path is immediate")
    check(PointerPathSampler.travelDuration(distance: 0, speed: 1000) == 0 && abs(PointerPathSampler.travelDuration(distance: 1250, speed: 1250) - 1.0) < 0.001, "pointer travel duration follows distance and speed")
    check(PointerPathSampler.travelDuration(distance: 0.5, speed: 5000) == 0.08 && PointerPathSampler.travelDuration(distance: 100_000, speed: 100) == 1.2, "pointer travel duration is clamped")
    let straightPath = PointerPathSampler.polyline(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), duration: 0.2, fps: 100)
    check(straightPath.last == CGPoint(x: 100, y: 0) && straightPath.count > 3, "pointer path ends at destination")
    let waypointPath = PointerPathSampler.polyline(from: CGPoint(x: 0, y: 0), via: [CGPoint(x: 50, y: 60)], to: CGPoint(x: 100, y: 0), duration: 0.3, fps: 120)
    check(waypointPath.last == CGPoint(x: 100, y: 0) && waypointPath.contains { abs($0.x - 50) < 4 && abs($0.y - 60) < 4 }, "pointer path passes through waypoints")

    let mouseSink = ExtractionMouseSink()
    let keyboardSink = ExtractionKeyboardSink()
    let immediateGate = InputPacingGate(policy: .off, snapshot: { UserActivitySnapshot() }, now: { 0 }, sleep: { _ in })
    let executor = try LocalCommandExecutor(
      target: 4242, pacing: immediateGate, initialPointer: CGPoint(x: 0, y: 0),
      stepInterval: 0.01, mouseSink: mouseSink, keyboardSink: keyboardSink)
    let receipts = try await executor.run([
      .move(to: CGPoint(x: 20, y: 0), speed: 2000),
      .click(at: CGPoint(x: 20, y: 0), button: .left, count: 1),
      .press(key: .a, modifiers: [.command]),
      .scroll(vertical: 3, horizontal: 0, at: nil, unit: .line),
      .drag(from: CGPoint(x: 20, y: 0), to: CGPoint(x: 40, y: 0), via: [], speed: 4000),
      .text("hi", characterDelay: 0),
      .releaseAll,
    ])
    check(receipts.count == 7 && receipts.allSatisfy(\.ok), "local command batch returns one receipt per command")
    check(
      mouseSink.events.contains { $0.type == .leftMouseDown } && mouseSink.events.contains { $0.type == .leftMouseUp }
        && keyboardSink.events.contains { $0.type == .keyDown } && keyboardSink.events.contains { $0.type == .keyUp },
      "local click and drag post down/up pairs")
    check(mouseSink.events.filter { $0.type == .mouseMoved }.count > 1, "local move emits multiple smooth pointer events")
    check(keyboardSink.events.count >= 4, "local press and text use the keyboard sink")
    check(mouseSink.pids == [4242] && keyboardSink.pids == [4242], "local events stay scoped to the target PID")
    check(mouseSink.releaseCount >= 1 && keyboardSink.releaseCount >= 1, "releaseAll reaches both input sinks")
    check(mouseSink.events.contains { $0.type == .scrollWheel }, "local scroll uses the mouse sink")

    let takeoverClock = ExtractionClockBox(now: 0, snapshot: UserActivitySnapshot())
    takeoverClock.incrementSequenceOnSleep = true
    let takeoverGate = InputPacingGate(
      policy: .off, snapshot: { takeoverClock.snapshot }, now: { takeoverClock.now },
      sleep: { seconds in
        takeoverClock.advance(seconds)
        try? await Task.sleep(nanoseconds: 1000)
      })
    let takeoverMouse = ExtractionMouseSink()
    let takeoverKeyboard = ExtractionKeyboardSink()
    let takeoverExecutor = try LocalCommandExecutor(
      target: 5151, pacing: takeoverGate, initialPointer: CGPoint(x: 0, y: 0),
      stepInterval: 0.01, mouseSink: takeoverMouse, keyboardSink: takeoverKeyboard)
    var takeoverStep: Int?
    do {
      _ = try await takeoverExecutor.run([.move(to: CGPoint(x: 500, y: 0), speed: 300)])
      takeoverStep = -1
    } catch let error as LocalComputerUseError {
      if case .physicalInputTookOver(let step) = error { takeoverStep = step }
    } catch {}
    check(takeoverStep == 0, "physical takeover aborts local execution and releases input")
    check(takeoverMouse.releaseCount >= 1 && takeoverKeyboard.releaseCount >= 1, "takeover releases held input")
    check(takeoverMouse.events.filter { $0.type == .mouseMoved }.count > 0 && takeoverMouse.events.filter { $0.type == .mouseMoved }.count < 50, "takeover stops a timed move partway")

    // MARK: - Vault normalization and error mapping (no real Keychain access)
    check(Vault.normalizedBase("  https://api.example.com/v1///  ") == "https://api.example.com/v1", "vault trims and strips trailing slashes")
    check(Vault.candidateBases(" https://api.example.com/v1/ ").prefix(2) == ["https://api.example.com/v1", "https://api.example.com/v1/"], "vault tries canonical and legacy trailing-slash accounts")
    check(Vault.candidateBases(" https://api.example.com/v1/ ").count == 3, "vault keeps the raw legacy account as a last resort")
    check(Vault.candidateBases("https://api.example.com/v1") == ["https://api.example.com/v1", "https://api.example.com/v1/"], "vault keeps legacy slash fallback")
    check(Vault.candidateBases("   ") == [], "vault rejects empty base candidates")
    check(Vault.keychainMessage(errSecAuthFailed).contains("-25293") && Vault.keychainMessage(errSecAuthFailed).contains("签名"), "vault explains signature-copy keychain denial")
    check(Vault.keychainMessage(errSecUserCanceled).contains("取消") && Vault.keychainMessage(errSecInteractionNotAllowed).contains("锁定"), "vault distinguishes cancel and locked keychain")
    check(Vault.keychainMessage(errSecItemNotFound) == "无法访问钥匙串（系统错误 -25300），请检查钥匙串权限和解锁状态", "vault keeps generic status mapping")
    do {
      try Vault.save("   ", base: "https://api.example.com/v1")
      check(false, "vault rejects whitespace-only keys")
    } catch {
      check(error.localizedDescription.contains("密钥为空"), "vault rejects whitespace-only keys")
    }
    do {
      try Vault.save("test-value", base: "   ")
      check(false, "vault rejects empty base before touching Keychain")
    } catch {
      check(error.localizedDescription.contains("接口地址为空"), "vault rejects empty base before touching Keychain")
    }

    // MARK: - Cua Driver MCP bridge (injected mock transport, no external binary)
    func mockReply(
      _ line: String, toolReplies: [String: [String: Any]] = [:], silent: Bool = false
    ) -> [String] {
      guard let data = line.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let id = object["id"] as? Int,
        let method = object["method"] as? String
      else { return [] }
      func encode(_ result: [String: Any]) -> String {
        let envelope: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        return String(decoding: try! JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
      }
      switch method {
      case "initialize":
        return [encode(["protocolVersion": "2025-06-18"])]
      case "tools/list":
        return [encode(["tools": [
          ["name": "list_apps", "description": "Apps"],
          ["name": "list_windows", "description": "Windows"],
          ["name": "click", "description": "Click"],
        ]])]
      case "tools/call":
        if silent { return [] }
        let name = (object["params"] as? [String: Any])?["name"] as? String ?? ""
        if let custom = toolReplies[name] { return [encode(custom)] }
        return [encode(["content": [["type": "text", "text": "ok"]]])]
      default:
        return []
      }
    }
    let cuaTransport = MockCuaTransport()
    cuaTransport.responder = { mockReply($0) }
    let cua = CuaDriverSession(transportFactory: { cuaTransport }, policy: .observation)
    let cuaTools = try await cua.connect(
      executablePath: "/bin/sh",
      environment: [
        "CUA_DRIVER_PERMISSION_MODE": "unrestricted",
        "CUA_DRIVER_DANGEROUSLY_BYPASS_APPROVALS": "1",
      ])
    check(cuaTools.map(\.name) == ["list_apps", "list_windows"], "cua driver returns only allowlisted tools")
    check(cuaTransport.arguments == ["mcp", "--legacy-mcp"], "cua driver requests the legacy MCP tool surface")
    check(
      cuaTransport.environment["CUA_DRIVER_PERMISSION_MODE"] == "standard"
        && cuaTransport.environment["CUA_DRIVER_DANGEROUSLY_BYPASS_APPROVALS"] == nil,
      "cua driver forces standard stdio MCP environment")
    let packedTransport = MockCuaTransport()
    packedTransport.responder = { line in
      guard let data = line.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let id = object["id"] as? Int, let method = object["method"] as? String
      else { return [] }
      func encode(_ result: [String: Any]) -> String {
        let envelope: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        return String(decoding: try! JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
      }
      switch method {
      case "initialize": return [encode(["protocolVersion": "2025-06-18"])]
      case "tools/list":
        return [encode(["tools": [["name": "apps"], ["name": "computer"], ["name": "browser"], ["name": "recording"]]])]
      default: return []
      }
    }
    let packedCua = CuaDriverSession(transportFactory: { packedTransport }, policy: .observation)
    do {
      _ = try await packedCua.connect(executablePath: "/bin/sh")
      check(false, "cua driver rejects surfaces without allowlisted tools")
    } catch let error as CuaDriverError {
      if case .protocolError(let message) = error {
        check(message.contains("apps") && message.contains("策略允许"), "cua driver rejects surfaces without allowlisted tools")
      } else {
        check(false, "unexpected packed-surface error")
      }
    } catch {
      check(false, "unexpected packed-surface error")
    }
    check(packedTransport.terminated, "cua driver cleans up rejected surface")
    await packedCua.close()
    let cuaProtocol = await cua.negotiatedProtocol
    check(cuaProtocol == "2025-06-18", "cua driver negotiates legacy stdio protocol")
    check(cuaTransport.writesContaining("notifications/initialized"), "cua driver completes initialize handshake")
    do {
      _ = try await cua.callTool("click", arguments: [:])
      check(false, "cua driver policy refuses non-allowlisted tool")
    } catch let error as CuaDriverError {
      check(error == .toolRefused("click"), "cua driver policy refuses non-allowlisted tool")
    } catch {
      check(false, "unexpected error for refused tool")
    }
    cuaTransport.responder = { mockReply($0) }
    let cuaResult = try await cua.callTool("list_windows", arguments: ["limit": 1])
    check(CuaDriverSession.text(from: cuaResult) == "ok", "cua driver calls allowlisted tool")
    check(cuaTransport.writesContaining("\"name\":\"list_windows\""), "cua driver sends tool name in JSON-RPC")
    cuaTransport.responder = {
      mockReply($0, toolReplies: ["list_windows": ["isError": true, "content": [["type": "text", "text": "boom"]]]])
    }
    do {
      _ = try await cua.callTool("list_windows")
      check(false, "cua driver surfaces tool errors")
    } catch let error as CuaDriverError {
      check(error == .toolFailed("boom"), "cua driver surfaces tool errors")
    } catch {
      check(false, "unexpected tool error")
    }
    await cua.close()
    check(cuaTransport.terminated, "cua driver close terminates transport")

    let slowTransport = MockCuaTransport()
    let slowCua = CuaDriverSession(transportFactory: { slowTransport }, policy: .observation)
    slowTransport.responder = { mockReply($0, silent: $0.contains("tools/call")) }
    _ = try await slowCua.connect(executablePath: "/bin/sh")
    do {
      _ = try await slowCua.callTool("list_windows", timeout: 0.1)
      check(false, "cua driver times out silent calls")
    } catch let error as CuaDriverError {
      check(error == .timeout("tools/call"), "cua driver times out silent calls")
    } catch {
      check(false, "unexpected timeout error")
    }
    check(slowTransport.terminated, "cua driver timeout terminates stuck transport")

    let cancelTransport = MockCuaTransport()
    let cancelCua = CuaDriverSession(transportFactory: { cancelTransport }, policy: .observation)
    cancelTransport.responder = { mockReply($0, silent: $0.contains("tools/call")) }
    _ = try await cancelCua.connect(executablePath: "/bin/sh")
    let cancelTask = Task { try await cancelCua.callTool("list_windows", timeout: 5) }
    try await Task.sleep(nanoseconds: 100_000_000)
    cancelTask.cancel()
    var cuaCancelled = false
    do {
      _ = try await cancelTask.value
    } catch is CancellationError {
      cuaCancelled = true
    } catch {}
    try await Task.sleep(nanoseconds: 80_000_000)
    check(cuaCancelled && cancelTransport.writesContaining("notifications/cancelled"), "cua driver cancellation sends MCP cancellation")
    await cancelCua.close()

    let firstTransport = MockCuaTransport(), secondTransport = MockCuaTransport()
    firstTransport.responder = { mockReply($0) }
    secondTransport.responder = { mockReply($0) }
    var transportCount = 0
    let reconnectCua = CuaDriverSession(
      transportFactory: { transportCount += 1; return transportCount == 1 ? firstTransport : secondTransport },
      policy: .observation)
    _ = try await reconnectCua.connect(executablePath: "/bin/sh")
    firstTransport.finish()
    try await Task.sleep(nanoseconds: 150_000_000)
    let reconnected = try await reconnectCua.callTool("list_apps")
    check(
      CuaDriverSession.text(from: reconnected) == "ok" && transportCount == 2 && secondTransport.started,
      "cua driver reconnects after disconnect")
    await reconnectCua.close()
    check(
      CuaDriverSession.resolveExecutable("/definitely/missing/cua-driver") == nil
        && CuaDriverSession.resolveExecutable("/bin/sh") != nil,
      "cua driver resolves explicit executable paths")

    print("PASS", count)
  }
}

// MARK: - Test-only helpers

struct ExtractionEvent: Equatable {
  let type: CGEventType
  let pid: pid_t
}

final class ExtractionMouseSink: MouseEventSink, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [ExtractionEvent] = []
  private var releaseCalls = 0
  var events: [ExtractionEvent] {
    lock.lock(); defer { lock.unlock() }
    return stored
  }
  var releaseCount: Int {
    lock.lock(); defer { lock.unlock() }
    return releaseCalls
  }
  var pids: Set<pid_t> {
    lock.lock(); defer { lock.unlock() }
    return Set(stored.map(\.pid))
  }
  func post(_ event: CGEvent, to pid: pid_t) {
    lock.lock(); stored.append(ExtractionEvent(type: event.type, pid: pid)); lock.unlock()
  }
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    lock.lock()
    stored.append(ExtractionEvent(type: down.type, pid: pid))
    stored.append(ExtractionEvent(type: up.type, pid: pid))
    lock.unlock()
  }
  func releaseAll() {
    lock.lock(); releaseCalls += 1; lock.unlock()
  }
}

final class ExtractionKeyboardSink: KeyboardEventSink, @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [ExtractionEvent] = []
  private var releaseCalls = 0
  var events: [ExtractionEvent] {
    lock.lock(); defer { lock.unlock() }
    return stored
  }
  var releaseCount: Int {
    lock.lock(); defer { lock.unlock() }
    return releaseCalls
  }
  var pids: Set<pid_t> {
    lock.lock(); defer { lock.unlock() }
    return Set(stored.map(\.pid))
  }
  func post(_ event: CGEvent, to pid: pid_t) {
    lock.lock(); stored.append(ExtractionEvent(type: event.type, pid: pid)); lock.unlock()
  }
  func postPair(_ down: CGEvent, _ up: CGEvent, to pid: pid_t) throws {
    lock.lock()
    stored.append(ExtractionEvent(type: down.type, pid: pid))
    stored.append(ExtractionEvent(type: up.type, pid: pid))
    lock.unlock()
  }
  func releaseAll() {
    lock.lock(); releaseCalls += 1; lock.unlock()
  }
}

final class ExtractionClockBox: @unchecked Sendable {
  private let lock = NSLock()
  private var currentTime: TimeInterval
  private var currentSnapshot: UserActivitySnapshot
  var incrementSequenceOnSleep = false

  init(now: TimeInterval, snapshot: UserActivitySnapshot) {
    currentTime = now
    currentSnapshot = snapshot
  }
  var now: TimeInterval {
    lock.lock(); defer { lock.unlock() }
    return currentTime
  }
  var snapshot: UserActivitySnapshot {
    lock.lock(); defer { lock.unlock() }
    return currentSnapshot
  }
  func advance(_ seconds: TimeInterval) {
    lock.lock()
    currentTime += max(0, seconds)
    if incrementSequenceOnSleep {
      currentSnapshot.sequence += 1
      currentSnapshot.stamp(.click, at: currentTime)
    }
    lock.unlock()
  }
}

final class SleepRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [TimeInterval] = []
  func append(_ value: TimeInterval) {
    lock.lock(); values.append(value); lock.unlock()
  }
  var total: TimeInterval {
    lock.lock(); defer { lock.unlock() }
    return values.reduce(0, +)
  }
}

/// Test-only in-memory transport for the Cua Driver JSON-RPC session.
final class MockCuaTransport: CuaDriverTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: AsyncThrowingStream<String, Error>.Continuation?
  let lines: AsyncThrowingStream<String, Error>
  var responder: ((String) -> [String])?
  private(set) var started = false
  private(set) var terminated = false
  private var running = false
  private(set) var executable: URL?
  private(set) var arguments: [String] = []
  private(set) var environment: [String: String] = [:]
  private(set) var writes: [String] = []
  var diagnostics: String = ""

  init() {
    var captured: AsyncThrowingStream<String, Error>.Continuation?
    lines = AsyncThrowingStream<String, Error> { captured = $0 }
    continuation = captured
  }
  func start(executable: URL, arguments: [String], environment: [String: String]) throws {
    lock.lock()
    started = true
    running = true
    self.executable = executable
    self.arguments = arguments
    self.environment = environment
    lock.unlock()
  }
  func writeLine(_ line: String) throws {
    lock.lock()
    writes.append(line)
    let responder = self.responder
    lock.unlock()
    for reply in responder?(line) ?? [] {
      lock.lock()
      let continuation = self.continuation
      lock.unlock()
      continuation?.yield(reply)
    }
  }
  func finish() {
    lock.lock()
    running = false
    let continuation = self.continuation
    lock.unlock()
    continuation?.finish()
  }
  func terminate() {
    lock.lock()
    terminated = true
    running = false
    let continuation = self.continuation
    lock.unlock()
    continuation?.finish()
  }
  var isRunning: Bool {
    lock.lock(); defer { lock.unlock() }
    return running
  }
  func writesContaining(_ text: String) -> Bool {
    lock.lock(); defer { lock.unlock() }
    return writes.contains { $0.contains(text) }
  }
}
