import AppKit
import WebKit

func localized(_ english: String, _ chinese: String) -> String {
    Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? chinese : english
}

@MainActor
private final class DesktopBridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private enum Maintenance: String {
        case clean, optimize, uninstall

        var title: String {
            switch self {
            case .clean: return localized("Start cleanup in Terminal?", "在终端开始清理？")
            case .optimize: return localized("Start optimization in Terminal?", "在终端开始优化？")
            case .uninstall: return localized("Open the uninstall selector in Terminal?", "打开终端的卸载选择器？")
            }
        }

        var explanation: String {
            switch self {
            case .clean:
                return localized(
                    "Mole will scan again and clean supported user caches. System-level cleanup may prompt for administrator access in Terminal.",
                    "Mole 会重新扫描并清理支持的用户缓存。系统级清理可能会在终端中请求管理员权限。"
                )
            case .optimize:
                return localized(
                    "Mole will recheck available maintenance tasks and request administrator access in Terminal when needed.",
                    "Mole 会重新检查可执行的维护任务，并在需要时通过终端请求管理员权限。"
                )
            case .uninstall:
                return localized(
                    "Choose the apps and review their data in Terminal. Mole asks for confirmation before removing them.",
                    "在终端中选择应用并查看相关数据。Mole 会在移除之前要求确认。"
                )
            }
        }
    }

    private typealias Reply = (Any?, String?) -> Void
    private let entry: URL
    private let cli: URL
    private var jobs: [String: CLICommand] = [:]
    private var watchWanted = false
    private var lastPreview: (kind: Maintenance, output: String)?
    private var panelPending = false
    weak var webView: WKWebView?
    weak var window: NSWindow?
    #if BURROW_SMOKE_TEST
    var chosenFixture: URL?
    var smoke: DesktopSmokeTest?
    #endif

    var isRunning: Bool { !jobs.isEmpty }

    init(entry: URL, cli: URL) {
        self.entry = entry.standardizedFileURL
        self.cli = cli
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler reply: @escaping (Any?, String?) -> Void
    ) {
        guard message.frameInfo.isMainFrame, webView?.url?.standardizedFileURL == entry,
              let body = message.body as? [String: Any], let operation = body["operation"] as? String
        else {
            reply(nil, localized("Invalid request.", "请求无效。"))
            return
        }

        switch operation {
        case "watchStart":
            watchWanted = true
            startWatch()
            reply(true, nil)
        case "watchStop":
            watchWanted = false
            jobs["watch"]?.cancel()
            reply(true, nil)
        case "chooseFolder":
            chooseFolder(reply)
        case "scan":
            guard let folder = fileURL(body["path"], requireDirectory: true) else {
                reply(nil, localized("This folder is no longer available.", "此文件夹已无法访问。"))
                return
            }
            run("scan", ["analyze", "--json", "--", folder.path], deadline: 180, reply: reply)
        case "apps":
            run("apps", ["uninstall", "--list"], deadline: 90, reply: reply)
        case "history":
            run("history", ["history", "--json", "--limit", "40"], deadline: 20, reply: reply)
        case "preview":
            guard let kind = maintenance(body["kind"]), kind != .uninstall else {
                reply(nil, localized("Invalid preview.", "预览请求无效。"))
                return
            }
            lastPreview = nil
            run("preview", [kind.rawValue, "--dry-run"], deadline: 180) { output, error in
                if let text = output as? String { self.lastPreview = (kind, text) }
                reply(output, error)
            }
        case "copyPreview":
            guard let lastPreview else {
                reply(nil, localized("There is no completed preview.", "暂无已完成的预览。"))
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(lastPreview.output, forType: .string)
            reply(true, nil)
        case "terminal":
            guard let kind = maintenance(body["kind"]),
                  kind == .uninstall || lastPreview?.kind == kind
            else {
                reply(nil, localized("Complete a preview before continuing.", "请先完成预览。"))
                return
            }
            confirmTerminal(kind, reply: reply)
        case "reveal":
            guard let item = fileURL(body["path"]) else {
                reply(nil, localized("This item is no longer available.", "此项目已无法访问。"))
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([item])
            reply(true, nil)
        case "cancel":
            guard let job = body["job"] as? String, job == "scan" || job == "preview" else {
                reply(nil, localized("Invalid cancellation request.", "取消请求无效。"))
                return
            }
            jobs[job]?.cancel()
            reply(true, nil)
        default:
            reply(nil, localized("Unsupported request.", "此请求不受支持。"))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let localDocument = action.targetFrame?.isMainFrame == true && action.request.url?.standardizedFileURL == entry
        decisionHandler(localDocument ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        #if BURROW_SMOKE_TEST
        smoke?.start(in: webView)
        #endif
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        stopJobs()
        lastPreview = nil
        webView.reload()
    }

    func stopJobs() {
        watchWanted = false
        for command in jobs.values { command.cancel() }
    }

    private func maintenance(_ value: Any?) -> Maintenance? {
        (value as? String).flatMap(Maintenance.init(rawValue:))
    }

    private func fileURL(_ value: Any?, requireDirectory: Bool = false) -> URL? {
        guard let path = value as? String, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory),
              !requireDirectory || directory.boolValue else { return nil }
        return url
    }

    private func chooseFolder(_ reply: @escaping Reply) {
        #if BURROW_SMOKE_TEST
        if let chosenFixture {
            reply(chosenFixture.path, nil)
            return
        }
        #endif
        guard let window, !panelPending else {
            reply(nil, localized("Another dialog is already open.", "已有对话框打开。"))
            return
        }
        panelPending = true
        let panel = NSOpenPanel()
        panel.title = localized("Choose a folder to analyze", "选择要分析的文件夹")
        panel.prompt = localized("Analyze", "分析")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.resolvesAliases = true
        panel.beginSheetModal(for: window) { response in
            self.panelPending = false
            reply(response == .OK ? panel.url?.path : nil, nil)
        }
    }

    private func run(_ name: String, _ arguments: [String], deadline: TimeInterval, reply: @escaping Reply) {
        guard jobs[name] == nil else {
            reply(nil, localized("This operation is already running.", "此操作正在运行。"))
            return
        }
        let command = CLICommand(deadline: deadline) { [weak self] result in
            #if BURROW_SMOKE_TEST
            if self?.smoke != nil {
                print("Smoke operation \(name): exit \(result.status), \(result.stdout.utf8.count) output bytes")
            }
            #endif
            self?.jobs[name] = nil
            if let failure = result.failure {
                reply(nil, failure)
            } else if result.status != 0 {
                reply(nil, Self.diagnostic(result))
            } else {
                reply(result.stdout, nil)
            }
        }
        do {
            try command.start(executable: cli, arguments: arguments)
            jobs[name] = command
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    private func startWatch() {
        guard jobs["watch"] == nil else { return }
        let command = CLICommand(deadline: 35) { [weak self] result in
            guard let self else { return }
            let cancelled = self.jobs["watch"]?.cancelled == true
            self.jobs["watch"] = nil
            guard self.watchWanted else { return }
            if cancelled {
                self.startWatch()
            } else {
                self.watchWanted = false
                self.emit("burrow:status-error", text: result.failure ?? Self.diagnostic(result))
            }
        }
        do {
            try command.start(executable: cli, arguments: ["status", "--watch", "--interval", "4s"]) { [weak self] line in
                guard let self, self.watchWanted else { return }
                self.emit("burrow:status", text: line)
            }
            jobs["watch"] = command
        } catch {
            watchWanted = false
            emit("burrow:status-error", text: error.localizedDescription)
        }
    }

    private func emit(_ event: String, text: String) {
        webView?.callAsyncJavaScript(
            "window.dispatchEvent(new CustomEvent(name, { detail: text })); return true;",
            arguments: ["name": event, "text": text], in: nil, in: .page, completionHandler: nil
        )
    }

    private static func diagnostic(_ result: CommandResult) -> String {
        let error = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = error.isEmpty ? output : error
        let suffix = detail.isEmpty ? "" : "\n" + String(detail.suffix(800))
        return localized("Mole exited with status ", "Mole 的退出状态为 ") + String(result.status) + "." + suffix
    }

    private func confirmTerminal(_ kind: Maintenance, reply: @escaping Reply) {
        guard let window, !panelPending else {
            reply(nil, localized("Another dialog is already open.", "已有对话框打开。"))
            return
        }
        panelPending = true
        let alert = NSAlert()
        alert.alertStyle = kind == .uninstall ? .informational : .warning
        alert.messageText = kind.title
        alert.informativeText = kind.explanation
        alert.addButton(withTitle: localized("Open Terminal", "打开终端")).keyEquivalent = ""
        alert.addButton(withTitle: localized("Cancel", "取消")).keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { response in
            self.panelPending = false
            if response == .alertFirstButtonReturn { self.openTerminal(kind, reply: reply) }
            else { reply(false, nil) }
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func openTerminal(_ kind: Maintenance, reply: @escaping Reply) {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent("burrow-terminal-" + UUID().uuidString, isDirectory: true)
        let launcher = directory.appendingPathComponent("Burrow.command")
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            reply(nil, error.localizedDescription)
            return
        }
        do {
            let script = """
            #!/bin/bash
            /bin/rm -f -- "$0"
            /bin/rmdir -- \(shellQuote(directory.path))
            exec \(shellQuote(cli.path)) \(shellQuote(kind.rawValue))

            """
            try script.write(to: launcher, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: launcher.path)
        } catch {
            try? files.removeItem(at: launcher)
            try? files.removeItem(at: directory)
            reply(nil, error.localizedDescription)
            return
        }

        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app", isDirectory: true)
        NSWorkspace.shared.open([launcher], withApplicationAt: terminal, configuration: .init()) { _, error in
            DispatchQueue.main.async {
                if let error {
                    try? files.removeItem(at: launcher)
                    try? files.removeItem(at: directory)
                    reply(nil, error.localizedDescription)
                } else {
                    reply(true, nil)
                }
            }
        }
    }
}

@MainActor
private final class DesktopDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var bridge: DesktopBridge?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let resources = Bundle.main.resourceURL else {
            NSApp.terminate(nil)
            return
        }
        let entry = resources.appendingPathComponent("UI/index.html")
        let cli = resources.appendingPathComponent("CLI/mole")
        guard FileManager.default.isExecutableFile(atPath: cli.path) else {
            let alert = NSAlert()
            alert.messageText = localized("Burrow’s bundled CLI is missing.", "Burrow 缺少随附的 CLI。")
            alert.informativeText = localized("Rebuild or replace the application bundle.", "请重新构建或替换应用包。")
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        let bridge = DesktopBridge(entry: entry, cli: cli)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "burrow")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = bridge
        webView.allowsBackForwardNavigationGestures = false
        webView.underPageBackgroundColor = NSColor.windowBackgroundColor

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1160, height: 790),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Burrow"
        window.minSize = NSSize(width: 850, height: 620)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.center()

        #if BURROW_SMOKE_TEST
        if let smoke = DesktopSmokeTest(arguments: CommandLine.arguments) {
            bridge.chosenFixture = smoke.fixture
            bridge.smoke = smoke
        } else {
            window.setFrameAutosaveName("Burrow Main Window")
        }
        #else
        window.setFrameAutosaveName("Burrow Main Window")
        #endif

        self.window = window
        self.bridge = bridge
        bridge.window = window
        bridge.webView = webView
        installMenus()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        webView.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let bridge, bridge.isRunning else { return .terminateNow }
        bridge.stopJobs()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    private func installMenus() {
        let bar = NSMenu()
        let appItem = NSMenuItem()
        bar.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: localized("About Burrow", "关于 Burrow"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Hide Burrow", "隐藏 Burrow"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Quit Burrow", "退出 Burrow"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        bar.addItem(editItem)
        let edit = NSMenu(title: localized("Edit", "编辑"))
        edit.addItem(withTitle: localized("Cut", "剪切"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: localized("Copy", "复制"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: localized("Paste", "粘贴"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: localized("Select All", "全选"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        NSApp.mainMenu = bar
    }
}

@main
struct BurrowApplication {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = DesktopDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}
