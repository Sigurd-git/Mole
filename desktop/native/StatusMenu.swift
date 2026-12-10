import AppKit
import SwiftUI

private struct MenuSnapshot: Decodable {
    struct CPU: Decodable { let usage: Double; let logical_cpu: Int }
    struct Memory: Decodable { let used: UInt64; let total: UInt64; let used_percent: Double; let pressure: String }
    struct Disk: Decodable { let mount: String; let used: UInt64; let total: UInt64; let used_percent: Double }
    struct Network: Decodable { let rx_history: [Double]?; let tx_history: [Double]? }
    struct Process: Decodable {
        let pid: Int
        let name: String
        let cpu: Double
        let memory_bytes: UInt64?
    }
    let cpu: CPU
    let memory: Memory
    let disks: [Disk]?
    let network_history: Network
    let top_processes: [Process]?
}

@MainActor
final class StatusMenu: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let model = StatusMenuModel()
    private let showWindow: () -> Void

    init(showWindow: @escaping () -> Void) {
        self.showWindow = showWindow
        super.init()
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "gauge", accessibilityDescription: "Burrow")
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(toggle)
        }
        popover.behavior = .transient
        popover.contentSize = NSSize(width: StatusMenuView.width, height: StatusMenuView.height)
        popover.contentViewController = NSHostingController(rootView: StatusMenuView(model: model) { [weak self] in
            self?.popover.performClose(nil)
            self?.showWindow()
        })
        update(nil)
    }

    func update(_ line: String?) {
        model.snapshot = line.flatMap { try? JSONDecoder().decode(MenuSnapshot.self, from: Data($0.utf8)) }
        let title = "CPU " + model.cpu + "  " + localized("MEM", "内存") + " " + model.memoryPercent + " · " + model.pressure
        item.button?.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .medium)
        ])
        item.button?.setAccessibilityLabel("Burrow · " + title)
    }

    #if BURROW_SMOKE_TEST
    var hasSample: Bool { (model.snapshot?.cpu.logical_cpu ?? 0) > 0 }

    func testPopover() -> Bool {
        guard let button = item.button, button.window != nil, hasSample, model.memoryPercent.hasSuffix("%"),
              button.attributedTitle.string.contains(model.memoryPercent) else { return false }
        button.performClick(nil)
        let shown = popover.isShown
        popover.performClose(nil)
        return shown
    }
    #endif

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) }
        else if let button = item.button { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY) }
    }
}

private final class StatusMenuModel: ObservableObject {
    @Published var snapshot: MenuSnapshot?
    var cpu: String {
        guard let cpu = snapshot?.cpu, cpu.logical_cpu > 0 else { return "—" }
        return pct(cpu.usage)
    }
    var memoryPercent: String {
        guard let memory = snapshot?.memory, memory.total > 0 else { return "—" }
        return pct(memory.used_percent)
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

private func pct(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0))) + "%" }

private func size(_ value: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .binary)
}

private func rate(_ value: Double?) -> String {
    guard let value, value.isFinite, value >= 0, value < Double(UInt64.max) / 1_048_576 else { return "—" }
    return size(UInt64(value * 1_048_576)) + "/s"
}

private struct StatusMenuView: View {
    @ObservedObject var model: StatusMenuModel
    let open: () -> Void
    @Environment(\.colorScheme) private var scheme
    static let width: CGFloat = 420
    static let height: CGFloat = 425

    private var card: Color { scheme == .dark ? Color(white: 0.15) : .white }
    private var rule: Color { scheme == .dark ? Color(white: 0.24) : Color(white: 0.93) }
    private var ink: Color { scheme == .dark ? Color(white: 0.96) : Color(white: 0.09) }

    var body: some View {
        let data = model.snapshot
        let disk = data?.disks?.first { $0.mount == "/" && $0.total > 0 }
        let processes = data?.top_processes?.prefix(4) ?? []
        let processLines = processes.map { $0.name + " · CPU " + pct($0.cpu) }
        let memoryDetail = data.flatMap { $0.memory.total > 0 ? size($0.memory.used) + " / " + size($0.memory.total) : nil }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(localized("Burrow menu", "Burrow 菜单栏")).fontWeight(.semibold)
                Spacer()
                Text(data == nil ? localized("Waiting for data", "等待采样") : localized("Live", "实时"))
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2)

            VStack(spacing: 0) {
                metric("CPU", localized("Current usage", "当前使用率"), model.cpu)
                separator
                metric(localized("Memory", "内存"), localized("Pressure: ", "压力：") + model.pressure
                       + (memoryDetail.map { " · " + $0 } ?? ""), model.memoryPercent)
                separator
                metric(localized("Available storage", "可用存储"),
                       disk.map { localized("Capacity: ", "总容量：") + size($0.total) } ?? "—",
                       disk.map { size($0.total - min($0.total, $0.used)) } ?? "—")
                separator
                metric(localized("Network", "网络"),
                       localized("Upload: ", "上传：") + rate(data?.network_history.tx_history?.last),
                       "↓ " + rate(data?.network_history.rx_history?.last))
                separator
                metric(localized("Top CPU process", "最高占用"),
                       processLines.first ?? localized("No process sample yet", "暂无进程采样"), nil)
                    .help(processLines.joined(separator: "\n"))
                    .accessibilityHint(Text(processLines.dropFirst().joined(separator: ", ")))
                separator
                HStack {
                    Button(action: open) {
                        Text(localized("Open main window", "打开主窗口"))
                            .padding(.horizontal, 14).frame(height: 35)
                            .foregroundColor(card)
                            .background(ink, in: RoundedRectangle(cornerRadius: 8))
                    }.buttonStyle(.plain)
                    Spacer()
                    Button(localized("Quit", "退出")) { NSApp.terminate(nil) }
                        .buttonStyle(.borderless).foregroundColor(.secondary)
                }
                .font(.system(size: 12))
                .padding(16)
            }
            .background(card)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(rule))
        }
        .padding(16)
        .frame(width: Self.width, height: Self.height)
        .foregroundColor(ink)
    }

    private var separator: some View { Rectangle().fill(rule).frame(height: 1).accessibilityHidden(true) }

    private func metric(_ title: String, _ detail: String, _ value: String?) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let value { Text(value).font(.system(size: 13)).monospacedDigit().lineLimit(1) }
        }
        .padding(.horizontal, 16)
        .frame(height: 56)
        .accessibilityElement(children: .combine)
    }
}
