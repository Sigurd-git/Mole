import AppKit
import Network
import SwiftUI

@MainActor
final class StatusMenu: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model = StatusMenuModel()
    private let awake = MenuKeepAwake()
    private let cleaning = MenuScreenCleaning()
    private let network = NWPathMonitor()
    private let cli: URL
    private let showWindow: () -> Void
    private var historyJob: CLICommand?
    private var historySampledAt: Date?
    private var privacySampling = false
    private var networkStarted = false

    init(cli: URL, showWindow: @escaping () -> Void) {
        self.cli = cli
        self.showWindow = showWindow
        super.init()
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "gauge", accessibilityDescription: "Burrow")
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(toggle)
        }
        popover.delegate = self
        popover.behavior = .transient
        popover.contentSize = NSSize(width: StatusMenuView.width, height: 690)
        popover.contentViewController = NSHostingController(rootView: StatusMenuView(
            model: model,
            open: { [weak self] in
                self?.popover.performClose(nil)
                self?.showWindow()
            },
            setAwake: { [weak self] in self?.setAwake($0) },
            cleanScreen: { [weak self] in self?.cleanScreen() },
            processDetails: { [weak self] in self?.processDetails($0) },
            canQuitProcess: { [weak self] in self?.quittableApp($0) != nil },
            quitProcess: { [weak self] in self?.quitProcess($0) }
        ))
        update(nil)
    }

    func update(_ line: String?) {
        model.update(line)
        let title = "CPU " + model.cpu + "  " + localized("MEM", "内存") + " " + model.memoryPercent + " · " + model.pressure
        item.button?.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        ])
        item.button?.setAccessibilityLabel("Burrow · " + title)
        if popover.isShown { samplePrivacy() }
    }

    func stop() {
        cleaning.stop()
        awake.stop()
        if networkStarted { network.cancel() }
        historyJob?.cancel()
    }

    func popoverWillShow(_ notification: Notification) {
        if !networkStarted {
            networkStarted = true
            network.pathUpdateHandler = { [weak self] path in
                DispatchQueue.main.async { self?.model.connection = menuConnectionType(path) }
            }
            network.start(queue: DispatchQueue(label: "com.sigurd.burrow.menu-network"))
        }
        samplePrivacy()
        sampleHistory()
    }

    private func samplePrivacy() {
        guard !privacySampling else { return }
        privacySampling = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let privacy = MenuPrivacy.sample()
            DispatchQueue.main.async {
                self?.model.privacy = privacy
                self?.privacySampling = false
            }
        }
    }

    private func sampleHistory() {
        guard historyJob == nil, historySampledAt.map({ Date().timeIntervalSince($0) > 15 }) ?? true else { return }
        let job = CLICommand(deadline: 12) { [weak self] result in
            guard let self else { return }
            self.historyJob = nil
            self.model.activity = result.status == 0 && result.failure == nil ? MenuActivity.read(result.stdout) : nil
            self.historySampledAt = Date()
        }
        do {
            try job.start(executable: cli, arguments: ["history", "--json", "--limit", "40"])
            historyJob = job
        } catch {
            model.activity = nil
        }
    }

    @objc private func toggle() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = item.button {
            let space = (button.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 690
            popover.contentSize = NSSize(width: StatusMenuView.width, height: min(690, max(260, space - 28)))
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    private func setAwake(_ minutes: Int) {
        guard minutes != 0 else {
            awake.stop()
            model.awakeMinutes = 0
            return
        }
        if awake.start(minutes: minutes, expired: { [weak self] in self?.model.awakeMinutes = 0 }) {
            model.awakeMinutes = minutes
        } else {
            notice(localized("Could not keep the display awake", "无法保持屏幕常亮"),
                   localized("macOS did not accept the request. Try again from the menu.", "macOS 未接受请求，请从菜单栏重试。"))
        }
    }

    private func cleanScreen() {
        guard confirm(localized("Start screen cleaning?", "开始清洁屏幕？"), localized(
            "The keyboard and pointer will be paused. Press Esc to end immediately. The screen unlocks automatically after two minutes.",
            "键盘和指针会暂停响应。按 Esc 可立即退出，2 分钟后也会自动结束。"
        ), action: localized("Start cleaning", "开始清洁")) else { return }
        switch cleaning.start() {
        case .started: break
        case .needsAccessibility:
            notice(localized("Screen cleaning was not started", "未开始清洁屏幕"), localized(
                "Allow Burrow in System Settings → Privacy & Security → Accessibility, then try again.",
                "请在「系统设置 → 隐私与安全性 → 辅助功能」允许 Burrow，然后重试。"
            ))
        case .unavailable:
            notice(localized("Screen cleaning was not started", "未开始清洁屏幕"), localized(
                "macOS did not allow Burrow to pause input. Your keyboard and pointer are still active.",
                "macOS 未允许 Burrow 暂停输入。键盘和指针仍可正常使用。"
            ))
        }
    }

    private func quittableApp(_ process: MenuSnapshot.Process) -> NSRunningApplication? {
        guard let snapshot = model.snapshot, snapshot.process_stale == false, let sampled = snapshot.processDate,
              abs(sampled.timeIntervalSinceNow) < 16,
              snapshot.top_processes?.contains(where: { $0.pid == process.pid && $0.name == process.name }) == true,
              process.pid != ProcessInfo.processInfo.processIdentifier,
              let app = NSRunningApplication(processIdentifier: process.pid), !app.isTerminated,
              app.activationPolicy == .regular, let launch = app.launchDate, launch <= sampled,
              let identifier = app.bundleIdentifier, identifier != Bundle.main.bundleIdentifier,
              !identifier.lowercased().hasPrefix("com.apple."),
              let bundle = app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL, bundle.pathExtension == "app",
              bundle.path.hasPrefix("/Applications/") ||
                bundle.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path + "/")
        else { return nil }
        return app
    }

    private func quitProcess(_ process: MenuSnapshot.Process) {
        guard let target = quittableApp(process), let launch = target.launchDate else { return }
        let name = target.localizedName ?? process.name
        guard confirm(localized("Quit \(name)?", "退出 \(name)？"), localized(
            "Burrow will request a normal quit. The app may ask you to save your work.",
            "Burrow 会请求正常退出。该应用可能会提示你保存工作。"
        ), action: localized("Quit app", "退出应用")) else { return }
        guard let current = quittableApp(process), current.launchDate == launch, current.bundleURL == target.bundleURL,
              current.terminate() else {
            notice(localized("Could not request quit", "未能请求退出"),
                   localized("The process changed or the app refused to quit. Check the latest sample or quit it directly.",
                             "进程已变化，或应用拒绝退出。请查看最新采样，或从应用自身退出。"))
            return
        }
    }

    private func processDetails(_ process: MenuSnapshot.Process) {
        let memory = process.memory_bytes.map(menuSize) ?? "—"
        let detail = "PID \(process.pid) · CPU \(menuPercent(process.cpu)) · \(localized("Memory", "内存")) \(memory)"
        if confirm(process.name, detail, action: localized("Open Activity Monitor", "打开活动监视器")) {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }
    }

    private func confirm(_ title: String, _ detail: String, action: String) -> Bool {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let primary = alert.addButton(withTitle: action)
        primary.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: localized("Cancel", "取消"))
        cancel.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func notice(_ title: String, _ detail: String) {
        popover.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: localized("OK", "好"))
        alert.runModal()
    }

    #if BURROW_SMOKE_TEST
    var hasSample: Bool { (model.snapshot?.cpu.logical_cpu ?? 0) > 0 }

    func testPopover(screenshot: URL) -> Bool {
        guard let button = item.button, button.window != nil, hasSample, model.memoryPercent.hasSuffix("%"),
              button.attributedTitle.string.contains(model.memoryPercent),
              menuRate(-1) == "—", let snapshot = model.snapshot, snapshot.health_score != nil,
              !model.memoryTrend.isEmpty else { return false }
        let byCPU = snapshot.processes(by: .cpu)
        guard !byCPU.isEmpty, byCPU.count <= 5,
              zip(byCPU, byCPU.dropFirst()).allSatisfy({ $0.cpu >= $1.cpu }) else { return false }
        let history = """
            {"sessions":[
                {"command":"clean","ended_at":"now","attribution":"run","items":0,"actions":{"removed":2,"trashed":3,"rebuilt":0}},
                {"command":"clean-dry-run","ended_at":"now","attribution":"run","items":20,"actions":{"removed":20,"trashed":0,"rebuilt":0}},
                {"command":"uninstall","ended_at":"now","attribution":"run","items":1,"actions":{"removed":5,"trashed":2,"rebuilt":0}},
                {"command":"optimize","ended_at":"now","attribution":"run","items":0,"actions":{"removed":0,"trashed":0,"rebuilt":4}},
                {"command":"uninstall","ended_at":"","attribution":"run","items":9,"actions":{"removed":0,"trashed":0,"rebuilt":0}}
            ]}
            """
        guard MenuActivity.read(history) == MenuActivity(cleaned: 5, uninstalled: 1, optimized: 4) else { return false }
        button.performClick(nil)
        let shown = popover.isShown
        if shown, let view = popover.contentViewController?.view {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: screenshot)
            }
        }
        popover.performClose(nil)
        return shown
    }
    #endif
}

@MainActor
private final class StatusMenuModel: ObservableObject {
    @Published private(set) var snapshot: MenuSnapshot?
    @Published var privacy = MenuPrivacy()
    @Published var activity: MenuActivity?
    @Published var awakeMinutes = 0
    @Published var connection: String?
    private(set) var memoryTrend: [Double] = []
    private(set) var readings = 0

    func update(_ line: String?) {
        let decoded = line.flatMap { try? JSONDecoder().decode(MenuSnapshot.self, from: Data($0.utf8)) }
        if let decoded {
            readings = min(2, readings + 1)
            if decoded.memory.total > 0, decoded.memory.used_percent.isFinite {
                memoryTrend = Array((memoryTrend + [decoded.memory.used_percent]).suffix(24))
            }
        } else {
            memoryTrend.removeAll()
            readings = 0
        }
        snapshot = decoded
    }

    var cpu: String {
        guard let cpu = snapshot?.cpu, cpu.logical_cpu > 0 else { return "—" }
        return menuPercent(cpu.usage)
    }

    var memoryPercent: String {
        guard let memory = snapshot?.memory, memory.total > 0 else { return "—" }
        return menuPercent(memory.used_percent)
    }

    var pressure: String {
        switch snapshot?.memory.pressure {
        case "normal": localized("Normal", "正常")
        case "warn": localized("Elevated", "偏高")
        case "critical": localized("Critical", "过高")
        default: "—"
        }
    }
}

private struct StatusMenuView: View {
    @ObservedObject var model: StatusMenuModel
    let open: () -> Void
    let setAwake: (Int) -> Void
    let cleanScreen: () -> Void
    let processDetails: (MenuSnapshot.Process) -> Void
    let canQuitProcess: (MenuSnapshot.Process) -> Bool
    let quitProcess: (MenuSnapshot.Process) -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var sort: MenuProcessSort = .memory

    static let width: CGFloat = 410
    private var dark: Bool { scheme == .dark }
    private var canvas: Color { Color(white: dark ? 0.10 : 0.97) }
    private var card: Color { Color(white: dark ? 0.15 : 1) }
    private var rule: Color { Color(white: dark ? 0.26 : 0.91) }
    private var chip: Color { Color(white: dark ? 0.22 : 0.95) }
    private var ink: Color { Color(white: dark ? 0.96 : 0.09) }
    private var green: Color { dark ? Color(red: 0.49, green: 0.77, blue: 0.68) : Color(red: 0.28, green: 0.48, blue: 0.41) }
    private var blue: Color { dark ? Color(red: 0.46, green: 0.66, blue: 0.82) : Color(red: 0.33, green: 0.47, blue: 0.61) }
    private var amber: Color { dark ? Color(red: 0.86, green: 0.65, blue: 0.40) : Color(red: 0.61, green: 0.40, blue: 0.19) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(spacing: 9) {
                    overview
                    metrics
                    processes
                    controls
                    activity
                }
                .padding(12)
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(canvas)
        .foregroundStyle(ink)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "hare.fill")
                .font(.system(size: 10, weight: .semibold)).foregroundColor(canvas)
                .frame(width: 23, height: 23).background(ink, in: Circle()).accessibilityHidden(true)
            Text(localized("Burrow menu", "Burrow 菜单栏")).font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            badge(model.snapshot == nil ? localized("Waiting for sample", "等待采样") : localized("Live", "实时"))
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(card)
    }

    private var overview: some View {
        let data = model.snapshot
        let score = data?.health_score.flatMap { (0...100).contains($0) ? $0 : nil }
        let category = data?.health_score_msg?.split(separator: ":", maxSplits: 1).first
        let health: (label: String, tone: Color)? = switch category {
        case "Excellent": (localized("Excellent", "状态良好"), green)
        case "Good": (localized("Good", "状态正常"), green)
        case "Fair": (localized("Fair", "状态一般"), amber)
        case "Needs Attention": (localized("Needs attention", "建议关注"), amber)
        default: nil
        }
        let tone = score == nil ? Color.secondary : health?.tone ?? Color.secondary
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(tone).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(score.map(String.init) ?? "—")
                    .font(.system(size: 30, weight: .medium)).monospacedDigit()
                    .accessibilityLabel(localized("Health score", "健康评分"))
                    .accessibilityValue(score.map(String.init) ?? "—")
                Text(health?.label ?? (score == nil ? localized("No sample", "未采集") : localized("Health score", "健康评分")))
                    .foregroundStyle(tone)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                badge(localized("Updates not configured", "更新：未配置"))
            }
            HStack(spacing: 4) {
                if let chip = data?.hardware?.cpu_model, !chip.isEmpty { badge(chip) }
                if let ram = data?.hardware?.total_ram, !ram.isEmpty { badge(ram) }
                if let os = data?.hardware?.os_version, !os.isEmpty { badge(os) }
                if let uptime = data?.uptime_seconds { badge(uptimeText(uptime)) }
            }
            .lineLimit(1)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
    }

    private var metrics: some View {
        let data = model.snapshot
        let core = data?.cpu.per_core ?? []
        let ram = data?.memory
        let disk = data?.disks?.first { $0.mount == "/" && $0.total > 0 }
        let rx = Array((data?.network_history.rx_history ?? []).suffix(24))
        let tx = Array((data?.network_history.tx_history ?? []).suffix(24))
        let networkScale = max(0.01, (rx + tx).filter { $0.isFinite && $0 >= 0 }.max() ?? 0)
        let diskIO = model.readings > 1 ? data?.disk_io : nil
        let watts = data?.thermal?.system_power
        return LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            metric("CPU", icon: "cpu", badge: temperature(data?.thermal?.cpu_temp), value: model.cpu) {
                coreBars(core).accessibilityLabel(localized("Per-core CPU use", "各核心使用率"))
            } detail: {
                Text(data?.cpu.per_core_estimated == true ? localized("Estimated cores", "核心负载为估算")
                     : localized("Per core", "按核心"))
                Spacer(minLength: 3)
                if let watts, watts.isFinite, watts > 0 {
                    Text(localized("System ", "整机 ") + watts.formatted(.number.precision(.fractionLength(1))) + " W")
                }
            }
            metric(localized("Memory", "内存"), icon: "memorychip", badge: model.pressure, value: model.memoryPercent) {
                spark([model.memoryTrend], colors: [green], maxValue: 100)
            } detail: {
                Text(ram.flatMap { $0.total > 0 ? menuSize($0.used) + " / " + menuSize($0.total) : nil } ?? "—")
            }
            metric(localized("Free storage", "可用空间"), icon: "internaldrive",
                   badge: disk.map { menuSize($0.total) } ?? "—",
                   value: disk.map { menuSize($0.total - min($0.total, $0.used)) } ?? "—") {
                GeometryReader { geo in
                    if let disk {
                        Capsule().fill(chip).overlay(alignment: .leading) {
                            Capsule().fill(blue)
                                .frame(width: geo.size.width * Double(min(disk.used, disk.total)) / Double(disk.total))
                        }.frame(height: 6).padding(.vertical, 5)
                    }
                }.accessibilityHidden(true)
            } detail: {
                Text(localized("Read ", "读 ") + menuRate(diskIO?.read_rate) + " · " + localized("Write ", "写 ") + menuRate(diskIO?.write_rate))
            }
            metric(localized("Network", "网络"), icon: "globe", badge: model.connection ?? "—", value: "↓ " + menuRate(rx.last)) {
                spark([rx, tx], colors: [blue, green], maxValue: networkScale)
            } detail: {
                Text("↑ " + menuRate(tx.last))
                Spacer(minLength: 3)
                Text(localized("Low latency: unavailable", "低延迟：未支持"))
            }
        }
    }

    private var processes: some View {
        let data = model.snapshot
        let rows = data?.processes(by: sort) ?? []
        return VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text(localized("Top processes", "高占用进程")).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if data?.process_stale == true {
                    Text(localized("Last sample", "上次采样")).font(.system(size: 9))
                }
                sortButton(localized("Memory", "内存"), .memory, width: 66)
                sortButton("% CPU", .cpu, width: 51)
                Color.clear.frame(width: 25, height: 1)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 7)
            if rows.isEmpty {
                Divider()
                Text(localized("No process samples yet", "暂无进程采样"))
                    .font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(8)
            }
            ForEach(rows) { process in
                Divider()
                HStack(spacing: 5) {
                    Text(process.name).font(.system(size: 12)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .help(process.name)
                    Text(process.memory_bytes.map(menuSize) ?? "—")
                        .frame(width: 66, alignment: .trailing)
                    Text(menuPercent(process.cpu))
                        .foregroundStyle(process.cpu >= 50 ? amber : ink)
                        .frame(width: 51, alignment: .trailing)
                    Menu {
                        Button(localized("Details", "详情")) { processDetails(process) }
                        if canQuitProcess(process) {
                            Button(localized("Quit app…", "退出应用…")) { quitProcess(process) }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 18)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .frame(width: 25)
                    .accessibilityLabel(process.name + localized(" actions", "的操作"))
                }
                .font(.system(size: 11)).monospacedDigit()
                .padding(.horizontal, 10).padding(.vertical, 4)
            }
        }.background(panel)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Label(localized("Camera", "摄像头"), systemImage: "video").accessibilityAddTraits(.isHeader)
                badge(model.privacy.camera.text)
                Spacer(minLength: 6)
                Label(localized("Audio input", "麦克风"), systemImage: "mic")
                    .help(localized("Reports active audio input streams, including virtual inputs.", "显示正在运行的音频输入流，可能包括虚拟设备。"))
                badge(model.privacy.microphone.text)
            }
            .padding(.vertical, 7)
            Divider()
            HStack(spacing: 5) {
                Label(localized("Keep awake", "常亮（限时）"), systemImage: "cup.and.saucer")
                Spacer(minLength: 2)
                HStack(spacing: 1) {
                    awakeButton(localized("Off", "关"), minutes: 0)
                    awakeButton("30m", minutes: 30)
                    awakeButton("1h", minutes: 60)
                    awakeButton("2h", minutes: 120)
                }.padding(2).background(chip, in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(.vertical, 7)
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .background(panel)
    }

    private var activity: some View {
        HStack(spacing: 0) {
            activityCell(model.activity?.cleaned, localized("Items cleaned", "清理项目"))
            activityCell(model.activity?.uninstalled, localized("Apps uninstalled", "卸载应用"))
            activityCell(model.activity?.optimized, localized("Tasks optimized", "优化任务"))
        }
        .padding(.vertical, 8)
        .background(panel)
        .help(localized("Completed actions from the latest 40 local sessions", "统计最近 40 条本机操作会话里的已完成项目"))
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Button(action: open) {
                Text(localized("Open main window", "打开主窗口"))
                    .foregroundColor(canvas).padding(.horizontal, 11).padding(.vertical, 7)
                    .background(ink, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain)
            Button(action: cleanScreen) {
                Text(localized("Clean screen", "清洁屏幕"))
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(panel)
            }.buttonStyle(.plain)
            Spacer()
            Button(localized("Quit", "退出")) { NSApp.terminate(nil) }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background(card)
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 10).fill(card)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(rule))
    }

    private func badge(_ title: String) -> some View {
        Text(title).font(.system(size: 10)).lineLimit(1).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(chip, in: RoundedRectangle(cornerRadius: 4))
            .help(title)
    }

    private func metric<Chart: View, Details: View>(
        _ title: String, icon: String, badge status: String, value: String,
        @ViewBuilder chart: () -> Chart, @ViewBuilder detail: () -> Details
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Label(title, systemImage: icon).font(.system(size: 11)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 2)
                Text(status).font(.system(size: 10)).lineLimit(1)
            }.foregroundStyle(.secondary)
            Text(value).font(.system(size: 20, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            chart().frame(height: 17)
            HStack(spacing: 3, content: detail)
                .font(.system(size: 9)).lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.secondary)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel)
        .accessibilityElement(children: .combine)
    }

    private func coreBars(_ cores: [Double]) -> some View {
        GeometryReader { geo in
            HStack(spacing: 3) {
                ForEach(Array(cores.prefix(24).enumerated()), id: \.offset) { _, value in
                    RoundedRectangle(cornerRadius: 2).fill(chip).overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(value >= 50 ? blue : green)
                            .frame(height: max(0, min(100, value)) / 100 * geo.size.height)
                    }
                }
            }
        }
    }

    private func spark(_ series: [[Double]], colors: [Color], maxValue: Double) -> some View {
        Canvas { context, area in
            for (index, values) in series.enumerated() where values.count > 1 {
                var path = Path()
                var penDown = false
                for (position, value) in values.enumerated() {
                    guard value.isFinite, value >= 0 else { penDown = false; continue }
                    let point = CGPoint(x: area.width * Double(position) / Double(values.count - 1),
                                        y: (area.height - 2) * (1 - min(1, value / maxValue)) + 1)
                    if penDown { path.addLine(to: point) } else { path.move(to: point); penDown = true }
                }
                context.stroke(path, with: .color(colors[index]), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            }
        }.accessibilityHidden(true)
    }

    private func sortButton(_ title: String, _ option: MenuProcessSort, width: CGFloat) -> some View {
        Button { sort = option } label: {
            Text(title).fontWeight(sort == option ? .semibold : .regular).foregroundStyle(sort == option ? ink : Color.secondary)
                .frame(width: width, alignment: .trailing)
        }.buttonStyle(.plain).accessibilityAddTraits(sort == option ? .isSelected : [])
    }

    private func awakeButton(_ title: String, minutes: Int) -> some View {
        let selected = model.awakeMinutes == minutes
        return Button { setAwake(minutes) } label: {
            Text(title).font(.system(size: 10)).foregroundColor(selected ? canvas : ink)
                .frame(minWidth: 25).padding(.horizontal, 3).padding(.vertical, 4)
                .background(selected ? ink : .clear, in: RoundedRectangle(cornerRadius: 4))
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func activityCell(_ count: Int?, _ caption: String) -> some View {
        VStack(spacing: 2) {
            Text(count?.formatted() ?? "—").font(.system(size: 16, weight: .medium)).monospacedDigit()
            Text(caption).font(.system(size: 10)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    private func temperature(_ value: Double?) -> String {
        guard let value, value.isFinite, value > 0 else { return "—" }
        return value.formatted(.number.precision(.fractionLength(0))) + "°C"
    }

    private func uptimeText(_ seconds: UInt64) -> String {
        let days = seconds / 86_400
        let hours = seconds / 3_600 % 24
        if days > 0 { return localized("Up \(days)d \(hours)h", "已运行 \(days) 天 \(hours) 小时") }
        if hours > 0 { return localized("Up \(hours)h", "已运行 \(hours) 小时") }
        return localized("Up \(seconds / 60)m", "已运行 \(seconds / 60) 分钟")
    }
}
