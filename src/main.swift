import Cocoa
import WebKit

// MARK: - 配置

enum Config {
    static let appSupportDir: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/DSHWorkbench", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static let configFileURL = appSupportDir.appendingPathComponent("config.json")
    static let logFileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DSHWorkbench.log")

    static var loaded = load()

    /// 重新加载配置（保存 extraPath 后调用）
    static func refresh() { loaded = load() }

    private static func load() -> (port: Int, command: [String], urlString: String,
                                   extraPath: String?,
                                   debugHeartbeat: Bool, debugAutoquitSec: Double?, debugForceEnvCheck: Bool,
                                   debugAutoProbePath: String?, debugAutoProbeProceed: Bool) {
        var port = 3080
        // 与用户命令等价，仅加 --yes 避免首次运行时的安装确认提示卡住后台进程
        var command = ["npx", "--yes", "@deepseek-ai/dsh", "web"]
        var extraPath: String? = nil
        var debugHeartbeat = false
        var debugAutoquitSec: Double? = nil
        var debugForceEnvCheck = false
        var debugAutoProbePath: String? = nil
        var debugAutoProbeProceed = false

        if let data = try? Data(contentsOf: configFileURL),
           let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let p = obj["port"] as? Int, p > 0, p < 65536 { port = p }
            if let c = obj["command"] as? [String], !c.isEmpty { command = c }
            if let ep = obj["extraPath"] as? String, !ep.isEmpty { extraPath = ep }
            if let d = obj["debug"] as? [String: Any] {
                debugHeartbeat = (d["heartbeat"] as? Bool) ?? false
                debugAutoquitSec = d["autoquit_sec"] as? Double
                debugForceEnvCheck = (d["force_env_check"] as? Bool) ?? false
                debugAutoProbePath = d["auto_probe_path"] as? String
                debugAutoProbeProceed = (d["auto_probe_proceed"] as? Bool) ?? false
            }
        }

        let env = ProcessInfo.processInfo.environment
        if let s = env["DSH_WORKBENCH_PORT"], let p = Int(s), p > 0, p < 65536 { port = p }
        if let s = env["DSH_WORKBENCH_CMD"], !s.isEmpty {
            command = s.split(separator: " ").map(String.init)
        }

        return (port, command, "http://127.0.0.1:\(port)/", extraPath,
                debugHeartbeat, debugAutoquitSec, debugForceEnvCheck,
                debugAutoProbePath, debugAutoProbeProceed)
    }
}

// MARK: - 日志

func dshLog(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    let url = Config.logFileURL
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8) ?? Data())
        try? h.close()
    } else {
        try? line.data(using: .utf8)?.write(to: url, options: .atomic)
    }
}

// MARK: - 信号处理（系统注销/关机、kill 命令也能走完整的退出清理）

private var signalSources: [DispatchSourceSignal] = []

func watchSignal(_ sig: Int32, onSignal: @escaping () -> Void) {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler(handler: onSignal)
    src.resume()
    signalSources.append(src)
}

// MARK: - 服务管理

final class ServerManager {
    private(set) var process: Process?
    private(set) var adoptedExisting = false

    /// 端口是否已被占用
    static func isPortOpen(_ port: Int) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["bash", "-c", "lsof -ti tcp:\(port) >/dev/null 2>&1"]
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// 启动服务；若端口已被其他进程占用则直接复用（退出时不会停止它）
    func ensureStarted(port: Int, command: [String]) {
        if Self.isPortOpen(port) {
            adoptedExisting = true
            dshLog("端口 \(port) 已有服务在运行，直接复用；退出时不会停止该服务。")
            return
        }
        adoptedExisting = false
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = command
        p.environment = EnvChecker.buildEnvironment(extraPath: Config.loaded.extraPath)
        if let h = try? FileHandle(forWritingTo: Config.logFileURL) {
            h.seekToEndOfFile()
            p.standardOutput = h
            p.standardError = h
        }
        p.terminationHandler = { proc in
            dshLog("服务进程已退出（exit code \(proc.terminationStatus)）。")
        }
        do {
            try p.run()
            process = p
            dshLog("已启动服务：\(command.joined(separator: " "))（PID \(p.processIdentifier)）")
        } catch {
            process = nil
            dshLog("启动服务失败：\(error.localizedDescription)")
        }
    }

    /// SIGINT → SIGTERM 依次尝试停止自己启动的进程
    func stopProcess() {
        guard let p = process, p.isRunning else { process = nil; return }
        dshLog("发送 SIGINT 停止服务…")
        p.interrupt()
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 3, p.isRunning { usleep(200_000) }
        if p.isRunning {
            dshLog("发送 SIGTERM 停止服务…")
            p.terminate()
            let t1 = Date()
            while Date().timeIntervalSince(t1) < 2, p.isRunning { usleep(200_000) }
        }
        dshLog("服务进程已停止。")
        process = nil
    }

    /// 兜底：清理端口上的监听进程（仅当服务由本应用启动时）
    func killPortListeners(port: Int) {
        guard !adoptedExisting else { return }
        let script = """
        pids=$(lsof -ti tcp:\(port) 2>/dev/null)
        if [ -n "$pids" ]; then kill -TERM $pids 2>/dev/null; fi
        sleep 1
        pids=$(lsof -ti tcp:\(port) 2>/dev/null)
        if [ -n "$pids" ]; then kill -KILL $pids 2>/dev/null; fi
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["bash", "-c", script]
        try? p.run()
        p.waitUntilExit()
    }
}

// MARK: - 主控制器

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var statusLabel: NSTextField!
    private let server = ServerManager()
    private var isQuitting = false
    private var pollGeneration = 0
    private var envState = EnvState(node: NodeInfo(found: false, version: nil, major: nil, minor: nil, path: nil, source: "none"),
                                    nodeCandidates: [],
                                    dsh: DshInfo(found: false, location: "none", message: ""),
                                    brewAvailable: false,
                                    minNodeMajor: EnvChecker.minNodeMajor,
                                    minNodeMinor: EnvChecker.minNodeMinor)
    private var isInstallingNode = false

    // MARK: 启动

    func applicationDidFinishLaunching(_ notification: Notification) {
        dshLog("应用启动。端口=\(Config.loaded.port)，命令=\(Config.loaded.command.joined(separator: " "))")
        buildMenu()
        setupWindow()
        bootstrap()
        // 收到 SIGTERM/SIGINT（如系统注销、kill 命令）时走正常退出清理流程
        watchSignal(SIGTERM) { NSApp.terminate(nil) }
        watchSignal(SIGINT) { NSApp.terminate(nil) }
        // [DEBUG] config.json 里 debug.heartbeat / debug.autoquit_sec 用于排查退出问题
        if Config.loaded.debugHeartbeat { startDebugHeartbeat() }
        if let s = Config.loaded.debugAutoquitSec, s > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                dshLog("[DEBUG] 定时自动退出：调用 NSApp.terminate")
                NSApp.terminate(nil)
            }
        }
        // [DEBUG] 自动模拟用户在设置页输入路径并验证（自测设置页消息链路）
        if let probe = Config.loaded.debugAutoProbePath, !probe.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                let escaped = probe.replacingOccurrences(of: "\\", with: "\\\\")
                                     .replacingOccurrences(of: "'", with: "\\'")
                dshLog("[DEBUG] 自动探测：向设置页注入路径 \(probe)")
                self?.webView?.evaluateJavaScript(
                    "setTimeout(function(){ post({type:'validatePath', path:'\(escaped)'}); }, 200);"
                ) { _, err in
                    if let err = err { dshLog("[DEBUG] 自动探测 JS 执行失败：\(err.localizedDescription)") }
                }
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 启动流程：环境检查 → 通过则启动服务，否则显示环境设置页
    private func bootstrap() {
        dshLog("开始环境检查（Node.js ≥ \(EnvChecker.minNodeMajor).\(EnvChecker.minNodeMinor)，@deepseek-ai/dsh）…")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let state = EnvChecker.runChecks()
            DispatchQueue.main.async { [self] in
                self.envState = state
                if state.nodeOK && !Config.loaded.debugForceEnvCheck {
                    self.startServerAndLoad()
                    if !state.dsh.found { self.promptDshMissing() }
                } else {
                    self.showEnvCheckPage()
                }
            }
        }
    }

    /// 重新检查并推送状态（不启动）
    private func runEnvChecksAndPush() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let state = EnvChecker.runChecks()
            DispatchQueue.main.async { [self] in
                self.envState = state
                self.pushState()
            }
        }
    }

    /// 重新检查；通过则启动服务
    private func runEnvChecksAndProceed() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let state = EnvChecker.runChecks()
            DispatchQueue.main.async { [self] in
                self.envState = state
                self.pushState()
                if state.nodeOK {
                    self.startServerAndLoad()
                }
            }
        }
    }

    /// 显示环境设置引导页（Node.js 未安装或版本过低时）
    private func showEnvCheckPage() {
        updateStatus("环境检查未通过，请完成设置")
        if let url = Bundle.main.url(forResource: "env-check", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            showErrorPage(reason: "缺少 env-check.html 资源（请重新构建）", logTail: "")
        }
    }

    /// 提示 @deepseek-ai/dsh 未检测到（非阻塞，服务仍会启动，npx 会自动下载）
    private func promptDshMissing() {
        let alert = NSAlert()
        alert.messageText = "未检测到 @deepseek-ai/dsh"
        alert.informativeText = "首次启动将通过 npx 自动下载安装（需要网络连接）。也可以手动全局安装：npm install -g @deepseek-ai/dsh"
        alert.addButton(withTitle: "知道了，继续")
        alert.beginSheetModal(for: window) { _ in }
    }

    private func startDebugHeartbeat() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            dshLog("[DEBUG] 主队列心跳")
            self?.startDebugHeartbeat()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window?.makeKeyAndOrderFront(nil) }
        return true
    }

    // MARK: 退出

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        isQuitting = true
        dshLog("收到退出请求，停止 DSH 服务…")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.server.stopProcess()
            self.server.killPortListeners(port: Config.loaded.port)
            dshLog("退出清理完成，确认退出…")
            // 注意：经实测，返回 .terminateLater 后主 Dispatch 队列会停止排空，
            // DispatchQueue.main.async 中的 reply 永远不会执行，导致 App 无法退出。
            // 因此用 CFRunLoopPerformBlock 直接注入主 RunLoop（已验证可靠）。
            let confirm: @convention(block) () -> Void = {
                dshLog("已确认退出（reply 已调用）…")
                sender.reply(toApplicationShouldTerminate: true)
                // 兜底：若 AppKit 因故未完成退出，3 秒后强制结束进程
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    dshLog("兜底强制退出。")
                    exit(0)
                }
            }
            CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, confirm)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        dshLog("applicationWillTerminate：应用即将退出。")
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.terminate(nil)
    }

    // MARK: 窗口

    private func setupWindow() {
        let contentRect = NSRect(x: 0, y: 0, width: 1280, height: 820)
        window = NSWindow(contentRect: contentRect,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered,
                          defer: false)
        window.title = "DSH Workbench"
        window.minSize = NSSize(width: 800, height: 560)
        window.delegate = self
        window.center()

        // 状态文案挂到系统标题栏右侧（左侧保留窗口标题 "DSH Workbench"）
        statusLabel = NSTextField(labelWithString: "正在启动…")
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingMiddle
        statusLabel.alignment = .right
        let titlebarContainer = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 28))
        // 右侧留 24pt 边距，避免状态文字贴住窗口右边缘
        statusLabel.frame = NSRect(x: 0, y: 4, width: 456, height: 20)
        statusLabel.autoresizingMask = [.width]
        titlebarContainer.addSubview(statusLabel)
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .right
        accessory.view = titlebarContainer
        window.addTitlebarAccessoryViewController(accessory)

        // WebView 占满整个内容区（顶栏已去掉）
        let content = NSView(frame: contentRect)
        window.contentView = content
        let webConfig = WKWebViewConfiguration()
        let userContentController = WKUserContentController()
        userContentController.add(self, name: "dshEnv")
        webConfig.userContentController = userContentController
        webView = WKWebView(frame: contentRect, configuration: webConfig)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        content.addSubview(webView)

        window.makeKeyAndOrderFront(nil)
    }

    // MARK: 服务与加载

    private func startServerAndLoad() {
        pollGeneration += 1
        let gen = pollGeneration
        showLoadingPage()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.server.ensureStarted(port: Config.loaded.port, command: Config.loaded.command)
            self.pollUntilReady(generation: gen)
        }
    }

    private func pollUntilReady(generation: Int) {
        let urlString = Config.loaded.urlString
        var attempts = 0
        while !isQuitting && generation == pollGeneration {
            if Self.urlResponds(urlString) {
                DispatchQueue.main.async { [self] in
                    self.loadMainURL()
                }
                return
            }
            attempts += 1
            if attempts >= 360 { // 约 3 分钟
                let tail = Self.logTail()
                DispatchQueue.main.async { [self] in
                    self.showErrorPage(reason: "服务启动超时（约 3 分钟未就绪）。请查看日志确认 npx 是否可用、端口是否被占用。", logTail: tail)
                }
                return
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func loadMainURL() {
        guard let url = URL(string: Config.loaded.urlString) else { return }
        webView.load(URLRequest(url: url))
        updateStatus("DSH 服务运行中 · \(url.absoluteString)")
    }

    @objc private func reloadPage() {
        guard !isQuitting else { return }
        if webView.url != nil { webView.reload() } else { loadMainURL() }
    }

    @objc private func restartServer() {
        guard !isQuitting else { return }
        pollGeneration += 1
        let gen = pollGeneration
        webView.stopLoading()
        updateStatus("正在重启 DSH 服务…")
        showLoadingPage()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            self.server.stopProcess()
            self.server.killPortListeners(port: Config.loaded.port)
            Thread.sleep(forTimeInterval: 0.5)
            self.server.ensureStarted(port: Config.loaded.port, command: Config.loaded.command)
            self.pollUntilReady(generation: gen)
        }
    }

    // MARK: 状态

    private func updateStatus(_ text: String) {
        statusLabel.stringValue = text
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView.url?.isFileURL == true {
            dshLog("环境设置页已加载。")
        }
        // 窗口标题固定为应用名（不跟随页面标题）
        window.title = "DSH Workbench"
        if let url = webView.url {
            updateStatus("DSH 服务运行中 · \(url.absoluteString)")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        dshLog("页面加载失败：\(error.localizedDescription)")
    }

    // MARK: 辅助

    static func urlResponds(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        let sem = DispatchSemaphore(value: 0)
        var ok = false
        let task = URLSession.shared.dataTask(with: request) { _, resp, _ in
            if let http = resp as? HTTPURLResponse { ok = http.statusCode >= 100 && http.statusCode < 600 }
            sem.signal()
        }
        task.resume()
        _ = sem.wait(timeout: .now() + 3)
        task.cancel()
        return ok
    }

    static func logTail(maxChars: Int = 4000) -> String {
        guard let data = try? Data(contentsOf: Config.logFileURL),
              let s = String(data: data, encoding: .utf8) else { return "(暂无日志)" }
        return s.count <= maxChars ? s : String(s.suffix(maxChars))
    }

    static func escapedHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func showLoadingPage() {
        webView.loadHTMLString(
            Self.pageHTML(title: "正在启动 DSH 服务…",
                          message: "正在执行 \(Config.loaded.command.joined(separator: " "))<br>首次运行可能需要下载依赖，请稍候。",
                          spinner: true),
            baseURL: nil)
    }

    private func showErrorPage(reason: String, logTail: String) {
        let detail = "<pre>\(Self.escapedHTML(logTail))</pre>"
        webView.loadHTMLString(
            Self.pageHTML(title: "DSH 服务未能就绪",
                          message: reason + "<br>完整日志：~/Library/Logs/DSHWorkbench.log",
                          detail: detail,
                          spinner: false),
            baseURL: nil)
    }

    static func pageHTML(title: String, message: String, detail: String = "", spinner: Bool) -> String {
        let spin = spinner ? "<div class='spinner'></div>" : ""
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          body { margin:0; height:100vh; display:flex; align-items:center; justify-content:center;
                 background:#0d1117; color:#e6edf3;
                 font-family:-apple-system,BlinkMacSystemFont,'PingFang SC','Helvetica Neue',sans-serif; }
          .box { text-align:center; max-width:760px; padding:24px; }
          .spinner { width:44px; height:44px; margin:0 auto 20px; border:4px solid #30363d;
                     border-top-color:#58a6ff; border-radius:50%; animation:spin 1s linear infinite; }
          @keyframes spin { to { transform: rotate(360deg); } }
          h1 { font-size:22px; font-weight:600; margin:0 0 12px; }
          p  { font-size:14px; color:#8b949e; line-height:1.7; margin:6px 0; word-break:break-all; }
          pre { text-align:left; background:#161b22; border:1px solid #30363d; border-radius:8px;
                padding:12px; font-size:12px; color:#9da5b0; max-height:260px; overflow:auto; white-space:pre-wrap; }
        </style>
        </head>
        <body>
        <div class="box">\(spin)<h1>\(title)</h1><p>\(message)</p>\(detail)</div>
        </body>
        </html>
        """
    }

    // MARK: 菜单

    private func buildMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        let about = NSMenuItem(title: "关于 DSH Workbench", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        about.target = NSApp
        appMenu.addItem(about)
        appMenu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 DSH Workbench", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        appMenu.addItem(quit)
        appItem.submenu = appMenu

        // 编辑菜单（剪切/复制/粘贴）：macOS 上 Cmd+C/Cmd+V 等快捷键依赖
        // 菜单栏 Edit 菜单的 keyEquivalent 经 responder chain 路由给 WKWebView，
        // 缺失会导致页面内复制、向输入框粘贴全部失效。
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu

        let viewItem = NSMenuItem()
        mainMenu.addItem(viewItem)
        let viewMenu = NSMenu(title: "操作")
        viewMenu.addItem(menuItem("刷新页面", #selector(reloadPage), "r"))
        let restart = menuItem("重启 DSH 服务", #selector(restartServer), "r")
        restart.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(restart)
        viewItem.submenu = viewMenu

        NSApp.mainMenu = mainMenu
    }

    private func menuItem(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    // MARK: 环境设置页通信

    /// 向设置页推送事件（必须在主线程调用）
    private func pushEnvEvent(_ dict: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let json = String(data: data, encoding: .utf8) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.webView?.evaluateJavaScript("window.envEvent && window.envEvent(\(json));") { _, err in
                if let err = err { dshLog("envEvent 推送失败：\(err.localizedDescription)") }
            }
        }
    }

    private func pushState() {
        let node = envState.node
        dshLog("环境状态推送：node found=\(node.found) version=\(node.version ?? "?") ok=\(envState.nodeOK) dsh=\(envState.dsh.location) brew=\(envState.brewAvailable)")
        let nodeStatus: String
        if !node.found {
            nodeStatus = "未检测到 Node.js"
        } else if envState.nodeOK {
            nodeStatus = "已就绪 v\(node.version ?? "?")"
        } else {
            nodeStatus = "版本过低 v\(node.version ?? "?")（需要 ≥ \(EnvChecker.minNodeMajor).\(EnvChecker.minNodeMinor)）"
        }
        pushEnvEvent([
            "event": "state",
            "node": [
                "found": node.found,
                "version": node.version ?? "",
                "ok": envState.nodeOK,
                "status": nodeStatus,
                "path": node.path ?? "",
                "source": node.source,
            ],
            "nodeCandidates": envState.nodeCandidates.map { c in
                [
                    "version": c.version ?? "",
                    "major": c.major ?? 0,
                    "minor": c.minor ?? 0,
                    "path": c.path ?? "",
                    "source": c.source,
                ]
            },
            "dsh": [
                "found": envState.dsh.found,
                "location": envState.dsh.location,
                "message": envState.dsh.message,
            ],
            "brewAvailable": envState.brewAvailable,
            "minNodeMajor": EnvChecker.minNodeMajor,
            "minNodeMinor": EnvChecker.minNodeMinor,
            "usingCustomPath": !(Config.loaded.extraPath ?? "").isEmpty,
        ])
    }

    private func pushProgress(_ message: String) {
        pushEnvEvent(["event": "installProgress", "phase": "message", "message": message])
    }

    // MARK: 安装 Node.js

    private func startNodeInstall() {
        guard !isInstallingNode else { return }
        isInstallingNode = true
        pushEnvEvent(["event": "installProgress", "phase": "start", "message": "开始安装…"])
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let env = EnvChecker.buildEnvironment(extraPath: Config.loaded.extraPath)
            if EnvChecker.isBrewAvailable() {
                self.pushProgress("检测到 Homebrew，正在安装 node（可能需要几分钟）…")
                EnvChecker.installNodeViaBrew(env: env, progress: { msg in
                    self.pushProgress(msg)
                }, completion: { ok, msg in
                    self.isInstallingNode = false
                    self.pushProgress(msg)
                    self.pushEnvEvent(["event": "installDone", "ok": ok, "message": msg])
                    if ok { self.runEnvChecksAndPush() }
                })
            } else {
                self.installViaPkg()
            }
        }
    }

    private func installViaPkg() {
        pushProgress("未检测到 Homebrew，改用官方安装包方式…")
        pushProgress("正在获取最新 LTS 版本信息…")
        guard let version = EnvChecker.latestLtsVersion() else {
            isInstallingNode = false
            pushEnvEvent(["event": "installDone", "ok": false, "message": "获取 Node.js 版本信息失败，请检查网络后重试"])
            return
        }
        pushProgress("最新 LTS：v\(version)，正在下载官方安装包…")
        EnvChecker.downloadNodePkg(version: version, progress: { pct in
            let p = Int(pct * 100)
            self.pushEnvEvent(["event": "installProgress", "phase": "download", "percent": p, "message": "下载中 \(p)%"])
        }, completion: { ok, msg, loc in
            self.isInstallingNode = false
            if ok, let loc = loc {
                self.installPkgAutomatically(at: loc, version: version)
            } else {
                self.pushEnvEvent(["event": "installDone", "ok": false, "message": "下载失败：\(msg)"])
            }
        })
    }

    /// 自动安装下载好的官方 pkg（通过系统授权弹窗执行 installer，全程无需手动打开安装向导）
    private func installPkgAutomatically(at loc: URL, version: String) {
        pushEnvEvent(["event": "installProgress", "phase": "installing",
                      "message": "正在安装 node v\(version)… 请在系统弹窗中输入管理员密码完成授权。"])
        let script = """
        do shell script "/usr/sbin/installer -pkg '\(loc.path)' -target /" with administrator privileges
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        var out = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { out.append(d) }
        }
        p.terminationHandler = { proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let log = String(data: out, encoding: .utf8) ?? ""
            if proc.terminationStatus == 0 {
                self.pushProgress("node v\(version) 安装完成！")
                self.pushEnvEvent(["event": "installDone", "ok": true, "message": "node v\(version) 安装完成"])
                self.runEnvChecksAndPush()
            } else {
                let errTail = String(log.suffix(300))
                dshLog("pkg 自动安装失败（exit \(proc.terminationStatus)）：\(errTail)")
                self.pushEnvEvent(["event": "installDone", "ok": false,
                                   "message": "自动安装失败（exit \(proc.terminationStatus)）。可手动运行：sudo installer -pkg '\(loc.path)' -target /，或稍后重试。"])
            }
        }
        do {
            try p.run()
        } catch {
            self.pushEnvEvent(["event": "installDone", "ok": false, "message": "启动自动安装失败：\(error.localizedDescription)"])
        }
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "dshEnv",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        dshLog("收到设置页消息：\(type)")
        switch type {
        case "getState":
            pushState()
        case "recheck":
            runEnvChecksAndPush()
        case "selectNode":
            guard let path = body["path"] as? String else { return }
            dshLog("用户选择 node 候选：\(path)")
            let result = EnvChecker.validateNodePath(path)
            if result.ok, let resolved = result.path {
                EnvChecker.saveExtraPath(resolved)
                Config.refresh()
                // 保存后重新检查并直接启动
                runEnvChecksAndProceed()
            } else {
                pushEnvEvent([
                    "event": "validateResult",
                    "ok": false,
                    "version": "",
                    "major": 0,
                    "path": path,
                    "error": result.error ?? "验证失败",
                ])
            }
        case "proceed":
            runEnvChecksAndProceed()
        case "validatePath":
            guard let path = body["path"] as? String else { return }
            let result = EnvChecker.validateNodePath(path)
            if result.ok, let resolved = result.path {
                EnvChecker.saveExtraPath(resolved)
                Config.refresh()
                // [DEBUG] 验证通过后自动点击「继续启动」（自测用）
                if Config.loaded.debugAutoProbeProceed {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                        dshLog("[DEBUG] 自动继续启动…")
                        self?.webView?.evaluateJavaScript("post({type:'proceed'});") { _, _ in }
                    }
                }
            }
            pushEnvEvent([
                "event": "validateResult",
                "ok": result.ok,
                "version": result.version ?? "",
                "major": result.major ?? 0,
                "path": result.path ?? "",
                "error": result.error ?? "",
            ])
        case "installNode":
            startNodeInstall()
        default:
            break
        }
    }
}

// MARK: - 入口

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
