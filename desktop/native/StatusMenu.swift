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
        popover.contentSize = NSSize(width: 352, height: 430)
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
    private let tint = Color(red: 0.27, green: 0.61, blue: 0.47)

    var body: some View {
        let data = model.snapshot
        let disk = data?.disks?.first { $0.mount == "/" && $0.total > 0 }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Burrow", systemImage: "gauge").font(.headline)
                Spacer()
                Text(data == nil ? localized("Waiting for data", "等待采样") : localized("Live", "实时"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                metric("CPU", model.cpu, nil, data?.cpu.usage)
                metric(localized("Memory", "内存") + " · " + model.pressure, model.memoryPercent,
                       data.flatMap { $0.memory.total > 0 ? size($0.memory.used) + " / " + size($0.memory.total) : nil },
                       data?.memory.used_percent)
            }
            HStack(spacing: 10) {
                metric(localized("Available storage", "磁盘可用"),
                       disk.map { size($0.total - min($0.total, $0.used)) } ?? "—", nil, disk?.used_percent)
                metric(localized("Network", "网络"), "↓ " + rate(data?.network_history.rx_history?.last),
                       "↑ " + rate(data?.network_history.tx_history?.last), nil)
            }
            Divider()
            Text(localized("Top CPU processes", "CPU 占用最高的进程")).font(.subheadline.weight(.semibold))
            if let processes = data?.top_processes, !processes.isEmpty {
                ForEach(Array(processes.prefix(4)), id: \.pid) { process in
                    HStack {
                        Text(process.name).lineLimit(1)
                        Spacer()
                        Text(pct(process.cpu)).monospacedDigit().foregroundStyle(.secondary)
                    }.font(.caption)
                }
            } else {
                Text(localized("No process sample yet", "暂无进程采样")).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Button(localized("Open Burrow", "打开 Burrow"), action: open).buttonStyle(.borderedProminent)
                Spacer()
                Button(localized("Quit", "退出")) { NSApp.terminate(nil) }.buttonStyle(.borderless)
            }
        }
        .tint(tint)
        .padding(16)
        .frame(width: 352, height: 430)
    }

    private func metric(_ title: String, _ value: String, _ detail: String?, _ usage: Double?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.headline).monospacedDigit().lineLimit(1)
            if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
            if let usage { ProgressView(value: min(max(usage, 0), 100), total: 100).controlSize(.small) }
        }
        .frame(maxWidth: .infinity, minHeight: 55, alignment: .topLeading)
        .padding(9)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
    }
}
