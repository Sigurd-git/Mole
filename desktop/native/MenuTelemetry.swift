import Foundation
import Network

struct MenuSnapshot: Decodable {
    struct CPU: Decodable {
        let usage: Double
        let logical_cpu: Int
        let per_core: [Double]?
        let per_core_estimated: Bool?
    }
    struct Hardware: Decodable {
        let cpu_model: String?
        let total_ram: String?
        let os_version: String?
    }
    struct Memory: Decodable { let used: UInt64; let total: UInt64; let used_percent: Double; let pressure: String }
    struct Disk: Decodable { let mount: String; let used: UInt64; let total: UInt64 }
    struct DiskIO: Decodable { let read_rate: Double; let write_rate: Double }
    struct Network: Decodable { let rx_history: [Double]?; let tx_history: [Double]? }
    struct Thermal: Decodable { let cpu_temp: Double; let system_power: Double }
    struct Process: Decodable, Identifiable {
        let pid: Int32
        let name: String
        let cpu: Double
        let memory_bytes: UInt64?
        var id: Int32 { pid }
    }
    let cpu: CPU
    let hardware: Hardware?
    let memory: Memory
    let disks: [Disk]?
    let disk_io: DiskIO?
    let network_history: Network
    let thermal: Thermal?
    let uptime_seconds: UInt64?
    let health_score: Int?
    let health_score_msg: String?
    let top_processes: [Process]?
    let process_collected_at: String?
    let process_stale: Bool?

    var processDate: Date? {
        guard let value = process_collected_at else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions.insert(.withFractionalSeconds)
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions.remove(.withFractionalSeconds)
        return formatter.date(from: value)
    }

    func processes(by sort: MenuProcessSort) -> [Process] {
        var seen = Set<Int32>()
        return (top_processes ?? []).filter { $0.pid > 0 && seen.insert($0.pid).inserted }
            .sorted {
                switch sort {
                case .memory:
                    let lhs = $0.memory_bytes ?? 0
                    let rhs = $1.memory_bytes ?? 0
                    if lhs != rhs { return lhs > rhs }
                case .cpu:
                    if $0.cpu != $1.cpu { return $0.cpu > $1.cpu }
                }
                return $0.pid < $1.pid
            }.prefix(5).map { $0 }
    }
}

enum MenuProcessSort { case memory, cpu }

struct MenuActivity: Equatable {
    var cleaned = 0
    var uninstalled = 0
    var optimized = 0

    private struct History: Decodable {
        struct Session: Decodable {
            struct Actions: Decodable { let removed: Int; let trashed: Int; let rebuilt: Int }
            let command: String
            let ended_at: String
            let attribution: String
            let items: Int
            let actions: Actions
        }
        let sessions: [Session]
    }

    static func read(_ json: String) -> Self? {
        guard let history = try? JSONDecoder().decode(History.self, from: Data(json.utf8)) else { return nil }
        var totals = Self()
        for session in history.sessions.prefix(40) where !session.ended_at.isEmpty && session.attribution != "ambiguous" {
            switch session.command {
            case "clean": totals.cleaned = add(add(totals.cleaned, session.actions.removed), session.actions.trashed)
            case "uninstall": totals.uninstalled = add(totals.uninstalled, session.items)
            case "optimize": totals.optimized = add(totals.optimized, session.actions.rebuilt)
            default: break
            }
        }
        return totals
    }

    private static func add(_ total: Int, _ count: Int) -> Int {
        total + min(max(count, 0), Int.max - total)
    }
}

func menuPercent(_ value: Double) -> String {
    value.isFinite && value >= 0 ? value.formatted(.number.precision(.fractionLength(0))) + "%" : "—"
}

func menuSize(_ value: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .binary)
}

func menuRate(_ value: Double?) -> String {
    guard let value, value.isFinite, value >= 0, value < Double(UInt64.max) / 1_048_576 else { return "—" }
    return menuSize(UInt64(value * 1_048_576)) + "/s"
}

func menuConnectionType(_ path: NWPath) -> String? {
    guard path.status == .satisfied else { return nil }
    if path.usesInterfaceType(.wiredEthernet) { return localized("Ethernet", "以太网") }
    if path.usesInterfaceType(.wifi) { return "Wi-Fi" }
    return localized("Connected", "已连接")
}
