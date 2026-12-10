import AppKit
import WebKit

func localized(_ english: String, _ chinese: String) -> String {
    Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") == true ? chinese : english
}

@MainActor
private final class DesktopBridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private enum Maintenance: String {
        case clean, optimize

        var title: String {
            switch self {
            case .clean: return localized("Run cleanup?", "开始清理？")
            case .optimize: return localized("Run optimization?", "开始优化？")
            }
        }

        var explanation: String {
            switch self {
            case .clean:
                return localized(
                    "Burrow will scan again and clean supported user files. Administrator-only tasks are skipped. Removing caches cannot be undone.",
                    "Burrow 会重新扫描并清理支持的用户文件，跳过仅管理员可执行的项目。清除缓存无法撤销。"
                )
            case .optimize:
                return localized(
                    "Burrow will check available maintenance tasks and ask for administrator authorization when needed.",
                    "Burrow 会重新检查维护项目，需要管理员权限时将请求授权。"
                )
            }
        }
    }

    private typealias Reply = (Any?, String?) -> Void
    private let entry: URL
    private let cli: URL
    private var jobs: [String: CLICommand] = [:]
    private var watchWanted = false
    private var webWatching = false
    private var latestStatus: String?
    private var retry: DispatchWorkItem?
    var statusChanged: ((String?) -> Void)?
    private var uninstall: DesktopUninstall?
    private var lastPreview: (kind: Maintenance, output: String)?
    private var cleanup: CleanupReview?
    private var scanRoot: URL?
    private var diskItems: [String: FileIdentity] = [:]
    private var panelPending = false
    weak var webView: WKWebView?
    weak var window: NSWindow?
    #if BURROW_SMOKE_TEST
    var chosenFixture: URL?
    var smoke: DesktopSmokeTest?
    #endif

    var isRunning: Bool { !jobs.isEmpty || uninstall != nil }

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

        #if BURROW_SMOKE_TEST
        if ["captureCleanup", "captureUninstall"].contains(operation), let smoke, let webView {
            smoke.captureReview(in: webView, name: operation == "captureCleanup" ? "cleanup" : "uninstall", reply: reply)
            return
        }
        #endif
        switch operation {
        case "watchStart":
            webWatching = true
            reply(true, nil)
            if let latestStatus { emit("burrow:status", text: latestStatus) }
        case "watchStop":
            webWatching = false
            reply(true, nil)
        case "watchRefresh":
            webWatching = true
            if let command = jobs["watch"] { command.cancel() }
            else { startMonitoring() }
            reply(true, nil)
        case "chooseFolder":
            chooseFolder(reply)
        case "scan":
            guard jobs["trash"] == nil, jobs["scan"] == nil,
                  let folder = fileURL(body["path"], requireDirectory: true),
                  let root = folder.path == "/" ? "/" : scanRoot?.resolvingSymlinksInPath().path else {
                reply(nil, localized("This folder is no longer available.", "此文件夹已无法访问。"))
                return
            }
            let resolved = folder.resolvingSymlinksInPath().path
            guard root == "/" || resolved == root || resolved.hasPrefix(root + "/") else {
                reply(nil, localized("This folder is no longer available.", "此文件夹已无法访问。"))
                return
            }
            if folder.path == "/" { scanRoot = folder }
            diskItems.removeAll()
            #if BURROW_SMOKE_TEST
            if folder.path == "/", chosenFixture != nil {
                // Check the default route without walking the runner's host volume on every smoke run.
                reply(#"{"path":"/","entries":[],"total_size":0,"total_files":0}"#, nil)
                return
            }
            #endif
            run("scan", ["analyze", "--json", "--", folder.path], deadline: 180) { output, error in
                if let text = output as? String, let data = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                    for key in ["entries", "large_files"] {
                        for item in data[key] as? [[String: Any]] ?? [] {
                            guard let path = item["path"] as? String, path != folder.path,
                                  path.hasPrefix(folder.path == "/" ? "/" : folder.path + "/"),
                                  item["scan_status"] as? String != "unavailable" else { continue }
                            self.diskItems[path] = FileIdentity(path)
                        }
                    }
                }
                reply(output, error)
            }
        case "trash":
            guard let path = body["path"] as? String, let id = diskItems[path],
                  jobs["scan"] == nil, jobs["trash"] == nil, FileIdentity(path)?.token == id.token else {
                reply(nil, localized("This item changed. Refresh the folder and try again.", "项目已变动，请刷新目录后重试。"))
                return
            }
            confirm(title: localized("Move to the Trash?", "移到废纸篓？"), explanation: path + "\n\n" +
                        localized("You can put it back from the Trash.", "移入后可以在废纸篓中选择「放回原处」。"),
                    action: localized("Move to Trash", "移到废纸篓"), fixturePaths: [path], reply: reply) {
                guard self.diskItems[path]?.token == id.token else { reply(false, nil); return }
                let analyzer = self.cli.deletingLastPathComponent().appendingPathComponent("bin/analyze-go")
                self.run("trash", ["--burrow-trash", path, id.token], deadline: 120, executable: analyzer, reply: reply)
            }
        case "apps":
            run("apps", ["uninstall", "--list"], deadline: 90, reply: reply)
        case "history":
            run("history", ["history", "--json", "--limit", "40"], deadline: 20, reply: reply)
        case "preview":
            guard let kind = maintenance(body["kind"]) else {
                reply(nil, localized("Invalid preview.", "预览请求无效。"))
                return
            }
            guard jobs["maintenance"] == nil, jobs["preview"] == nil else { reply(nil, localized("Busy", "操作进行中")); return }
            lastPreview = nil
            cleanup = nil
            if kind == .clean {
                do {
                    let plan = try CleanupReview(system: body["system"] as? Bool == true)
                    let worker = cli.deletingLastPathComponent().appendingPathComponent("bin/burrow-clean.sh")
                    run("preview", ["scan", plan.directory.path, plan.system ? "system" : "user"], deadline: 300, executable: worker, authorize: plan.system) { _, error in
                        guard error == nil else { reply(nil, error); return }
                        do {
                            try plan.load()
                            self.cleanup = plan
                            reply(["token": plan.token, "items": plan.items.map(\.payload)], nil)
                        } catch { reply(nil, error.localizedDescription) }
                    }
                } catch { reply(nil, error.localizedDescription) }
                return
            }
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
        case "runMaintenance":
            if maintenance(body["kind"]) == .clean {
                runCleanup(body, reply: reply)
                return
            }
            guard let kind = maintenance(body["kind"]), kind == .optimize, lastPreview?.kind == kind,
                  uninstall == nil, jobs["maintenance"] == nil else {
                reply(nil, localized("Complete a preview before continuing.", "请先完成预览。"))
                return
            }
            confirm(title: kind.title, explanation: kind.explanation, action: localized("Run", "执行"), reply: reply) {
                self.lastPreview = nil
                self.run("maintenance", [kind.rawValue], deadline: 300, reportResult: true, authorize: true, reply: reply)
            }
        case "uninstallPreview":
            beginUninstall(body, reply: reply)
        case "uninstallCancel":
            if let uninstall { uninstall.cancel(reply) }
            else { reply(true, nil) }
        case "uninstallConfirm":
            guard let uninstall, !uninstall.confirmed else {
                reply(nil, localized("This review is no longer available.", "此卸载预览已失效。"))
                return
            }
            confirm(title: localized("Move this application to the Trash?", "将此应用移到废纸篓？"),
                    explanation: uninstall.path + "\n\n" + localized(
                        "The app and the files listed for removal will be processed by Mole.",
                        "Mole 将处理此应用及预览中列出的待移除文件。"
                    ), action: localized("Move to Trash", "移到废纸篓"), fixturePaths: [uninstall.path], reply: reply) {
                uninstall.confirm(reply)
            }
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
        webWatching = false
        uninstall?.cancel()
        cleanup = nil
        diskItems.removeAll()
        lastPreview = nil
        webView.reload()
    }

    func stopJobs() {
        watchWanted = false
        retry?.cancel()
        uninstall?.stop()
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
            scanRoot = chosenFixture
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
            if response == .OK { self.scanRoot = panel.url }
            reply(response == .OK ? panel.url?.path : nil, nil)
        }
    }

    private func run(_ name: String, _ arguments: [String], deadline: TimeInterval, reportResult: Bool = false, executable: URL? = nil, authorize: Bool = false, reply: @escaping Reply) {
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
            if reportResult && result.stderr.contains("BURROW_AUTH_DENIED") {
                reply(["ok": false, "output": "", "message": localized("Authorization was declined. You can try again.", "授权未通过，可以重新授权。")], nil)
            } else if reportResult {
                let ok = result.status == 0 && result.failure == nil
                reply(["ok": ok, "output": result.stdout + "\n" + result.stderr, "message": result.failure ?? ""], nil)
            } else if let failure = result.failure {
                reply(nil, failure)
            } else if result.status != 0 {
                reply(nil, Self.diagnostic(result))
            } else {
                reply(result.stdout, nil)
            }
        }
        do {
            var progress: ((String) -> Void)?
            if executable?.lastPathComponent == "burrow-clean.sh" {
                progress = { [weak self] line in
                    guard line.hasPrefix("BURROW_STAGE ") else { return }
                    self?.emit("burrow:cleanup-stage", text: String(line.dropFirst("BURROW_STAGE ".count)))
                }
            }
            try command.start(executable: executable ?? cli, arguments: arguments, authorize: authorize, onLine: progress)
            jobs[name] = command
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    private func runCleanup(_ body: [String: Any], reply: @escaping Reply) {
        guard let plan = cleanup, body["token"] as? String == plan.token, let ids = body["selected"] as? [Int], jobs["maintenance"] == nil,
              uninstall == nil, let items = try? plan.selection(ids) else {
            reply(nil, localized("Scan and select items first.", "请先扫描并勾选项目。"))
            return
        }
        let leftovers = items.filter(\.leftover).count
        let permanent = items.count - leftovers
        let summary = leftovers == 0 ? localized("Permanently clean the selected items?", "永久清理选中的项目？")
            : permanent == 0 ? localized("Move the selected leftovers to Trash?", "将选中的卸载残留移到废纸篓？")
            : localized("Clean the selected items?", "处理选中的清理项目？")
        var details: [String] = []
        if permanent > 0 {
            details.append(localized("Permanently clean \(permanent) items.", "永久清理 \(permanent) 项。"))
        }
        if leftovers > 0 {
            details.append(localized("Move \(leftovers) leftovers to Trash, where you can recover them.", "将 \(leftovers) 项卸载残留移到废纸篓，可以恢复。"))
        }
        details.append(localized("Changed or busy items will be kept.", "已变动或正在使用的项目会保留。"))
        let action = permanent == 0 ? localized("Move to Trash", "移到废纸篓") : localized("Clean", "清理")
        confirm(title: summary, explanation: details.joined(separator: "\n"), action: action, fixturePaths: items.map(\.path), reply: reply) {
            guard self.cleanup === plan else { reply(false, nil); return }
            do { try plan.writeSelection(items) } catch { reply(nil, error.localizedDescription); return }
            self.cleanup = nil
            let worker = self.cli.deletingLastPathComponent().appendingPathComponent("bin/burrow-clean.sh")
            let system = items.contains { $0.system }
            self.run("maintenance", ["apply", plan.directory.path, system ? "system" : "user"], deadline: 300, executable: worker, authorize: system) { _, error in
                if FileManager.default.fileExists(atPath: plan.directory.appendingPathComponent("denied").path) {
                    self.cleanup = plan
                    reply(["denied": true], nil)
                    return
                }
                do { reply(["outcomes": try plan.outcomes(items), "message": error ?? ""], nil) }
                catch { reply(nil, error.localizedDescription) }
            }
        }
    }

    func startMonitoring() {
        watchWanted = true
        retry?.cancel()
        startWatch()
    }

    private func startWatch() {
        guard watchWanted, jobs["watch"] == nil else { return }
        let command = CLICommand(deadline: 35) { [weak self] result in
            guard let self else { return }
            let cancelled = self.jobs["watch"]?.cancelled == true
            self.jobs["watch"] = nil
            guard self.watchWanted else { return }
            if cancelled {
                self.startWatch()
            } else {
                self.watchFailed(result.failure ?? Self.diagnostic(result))
            }
        }
        do {
            try command.start(executable: cli, arguments: ["status", "--watch", "--interval", "4s"]) { [weak self] line in
                guard let self, self.watchWanted else { return }
                self.latestStatus = line
                self.statusChanged?(line)
                if self.webWatching { self.emit("burrow:status", text: line) }
            }
            jobs["watch"] = command
        } catch {
            watchFailed(error.localizedDescription)
        }
    }

    private func watchFailed(_ message: String) {
        latestStatus = nil
        statusChanged?(nil)
        if webWatching { emit("burrow:status-error", text: message) }
        let retry = DispatchWorkItem { [weak self] in self?.startWatch() }
        self.retry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: retry)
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
        if detail.contains("protected path cannot be deleted") {
            return localized("This location is protected. Open it and review its contents individually.", "此目录受保护。可以打开目录，单独检查其中的项目。")
        }
        if detail.contains("item changed since scan") {
            return localized("The item changed. Refresh and review it again.", "项目已变动，请刷新目录后再试。")
        }
        if detail.contains("BURROW_AUTH_DENIED") {
            return localized("Authorization was declined. Retry or scan user files only.", "授权未通过。可以重试，或只扫描用户文件。")
        }
        let suffix = detail.isEmpty ? "" : "\n" + String(detail.suffix(800))
        return localized("Mole exited with status ", "Mole 的退出状态为 ") + String(result.status) + "." + suffix
    }

    private func beginUninstall(_ body: [String: Any], reply: @escaping Reply) {
        guard uninstall == nil, jobs["maintenance"] == nil,
              let path = fileURL(body["path"])?.path, path.lowercased().hasSuffix(".app"),
              let bundleID = body["bundleID"] as? String, !bundleID.isEmpty,
              bundleID != Bundle.main.bundleIdentifier, path != Bundle.main.bundlePath else {
            reply(nil, localized("This application cannot be uninstalled here.", "此应用无法在这里卸载。"))
            return
        }
        let session = DesktopUninstall(path: path)
        do {
            try session.start(cli: cli, bundleID: bundleID, keepData: body["keepData"] as? Bool == true, reply: reply) {
                [weak self] in self?.uninstall = nil
            }
            uninstall = session
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    private func confirm(title: String, explanation: String, action: String, fixturePaths: [String] = [],
                         reply: @escaping Reply, run: @escaping () -> Void) {
        guard let window, !panelPending else {
            reply(nil, localized("Another dialog is already open.", "已有对话框打开。"))
            return
        }
        panelPending = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = explanation
        alert.addButton(withTitle: action).keyEquivalent = ""
        let cancel = alert.addButton(withTitle: localized("Cancel", "取消"))
        cancel.keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { response in
            self.panelPending = false
            if response == .alertFirstButtonReturn { run() }
            else { reply(false, nil) }
        }
        #if BURROW_SMOKE_TEST
        if let smoke {
            let environment = ProcessInfo.processInfo.environment
            let allowed = [smoke.uninstallFixture.path, smoke.fixture.appendingPathComponent("Project α").path,
                           environment["BURROW_SMOKE_CLEAN"], environment["BURROW_SMOKE_LEFTOVER"]].compactMap { $0 }
            let confirmFixture = !fixturePaths.isEmpty && fixturePaths.allSatisfy(allowed.contains) && environment["MOLE_TEST_NO_AUTH"] == "1"
            DispatchQueue.main.async { alert.buttons[confirmFixture ? 0 : 1].performClick(nil) }
        }
        #endif
    }
}

@MainActor
private final class DesktopDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var bridge: DesktopBridge?
    private var statusMenu: StatusMenu?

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
        let statusMenu = StatusMenu(cli: cli) { [weak self] in self?.showWindow() }
        self.statusMenu = statusMenu
        bridge.statusChanged = { [weak statusMenu] in statusMenu?.update($0) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let language = localized("en", "zh-CN")
        config.userContentController.addUserScript(WKUserScript(
            source: "window.burrowLanguage = '\(language)'", injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "burrow")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = bridge
        webView.allowsBackForwardNavigationGestures = false
        webView.underPageBackgroundColor = NSColor.windowBackgroundColor

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 690),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Burrow"
        window.minSize = NSSize(width: 810, height: 580)
        window.isReleasedWhenClosed = false
        window.contentView = webView
        window.center()

        #if BURROW_SMOKE_TEST
        if let smoke = DesktopSmokeTest(arguments: CommandLine.arguments) {
            bridge.chosenFixture = smoke.fixture
            bridge.smoke = smoke
            smoke.checkStatusMenu = { [weak statusMenu] in statusMenu?.testPopover(screenshot: $0) == true }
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
        bridge.startMonitoring()
    }

    private func showWindow() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) { statusMenu?.stop() }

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
