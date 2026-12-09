import Darwin
import Foundation

@MainActor
final class DesktopUninstall {
    typealias Reply = (Any?, String?) -> Void
    let path: String
    private let nonce = UUID().uuidString
    private let input = Pipe()
    private var command: CLICommand?
    private var previewReply: Reply?
    private var resultReply: Reply?
    private var cancellationReply: Reply?
    private var transcript = ""
    private var groups: [String: [String]] = [:]
    private var requiresAdmin = false
    private var brewManaged = false
    private var ready = false
    private(set) var confirmed = false

    init(path: String) {
        self.path = path
    }

    func start(cli: URL, bundleID: String, keepData: Bool, reply: @escaping Reply,
               finished: @escaping () -> Void) throws {
        if fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == -1 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        previewReply = reply
        let command = CLICommand(deadline: 180) { [weak self] result in
            guard let self else { return }
            finished()
            self.finish(result)
        }
        var args = ["uninstall", "--desktop-review=" + nonce]
        args.append(keepData ? "--keep-data" : "--with-data")
        args += [path, bundleID]
        try command.start(executable: cli, arguments: args, input: input, authorize: true) { [weak self] line in
            self?.receive(line)
        }
        self.command = command
    }

    private func receive(_ line: String) {
        if line == "BURROW_UNINSTALL_READY " + nonce, let reply = previewReply {
            ready = true
            previewReply = nil
            reply(["groups": groups, "requiresAdmin": requiresAdmin, "brewManaged": brewManaged], nil)
        } else if line.hasPrefix("BURROW_REVIEW_OPTIONS " + nonce + " ") {
            let parts = line.split(separator: " ")
            if parts.count == 4 {
                requiresAdmin = parts[2] == "1"
                brewManaged = parts[3] == "1"
            }
        } else if line.hasPrefix("BURROW_REVIEW " + nonce + " ") {
            let fields = line.split(separator: " ", maxSplits: 3)
            if fields.count == 4, let data = Data(base64Encoded: String(fields[3])),
               let paths = String(data: data, encoding: .utf8) {
                groups[String(fields[2])] = paths.components(separatedBy: "\n").filter { !$0.isEmpty }
            }
        } else if transcript.utf8.count + line.utf8.count < 1024 * 1024 {
            transcript += line + "\n"
        } else if !confirmed {
            cancel()
        }
    }

    func confirm(_ reply: @escaping Reply) {
        guard ready, !confirmed else {
            reply(nil, localized("This review is no longer available.", "此卸载预览已失效。"))
            return
        }
        do {
            try input.fileHandleForWriting.write(contentsOf: Data(("confirm " + nonce + "\n").utf8))
            confirmed = true
            resultReply = reply
            try? input.fileHandleForWriting.close()
        } catch {
            reply(nil, error.localizedDescription)
            cancel()
        }
    }

    func cancel(_ reply: Reply? = nil) {
        guard !confirmed else {
            reply?(nil, localized("Uninstall is already running.", "卸载正在进行。"))
            return
        }
        cancellationReply = reply
        stop()
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        command?.cancel()
    }

    private func finish(_ result: CommandResult) {
        try? input.fileHandleForWriting.close()
        let detail = (transcript + result.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
        if let previewReply {
            previewReply(nil, result.failure ?? localized(
                "The app could not be reviewed. Refresh the application list and try again.",
                "无法完成卸载预览，请刷新应用列表后重试。"))
        }
        if let resultReply {
            let removed = !FileManager.default.fileExists(atPath: path)
            if result.status == 0, result.failure == nil, removed {
                let associated = (groups["related"] ?? []) + (groups["personal"] ?? [])
                let remaining = associated.filter { FileManager.default.fileExists(atPath: $0) }
                resultReply(["remaining": remaining], nil)
            } else {
                resultReply(nil, finishMessage(result, detail: detail, removed: removed))
            }
        }
        cancellationReply?(true, nil)
        command = nil
    }
    private func finishMessage(_ result: CommandResult, detail: String, removed: Bool) -> String {
        if let range = detail.range(of: #"preserved for recovery at: (/Library/MoleTrashStaging/item\.[A-Za-z0-9]+/item)"#,
                                    options: .regularExpression),
           let start = detail[range].firstIndex(of: "/") {
            return localized("The move was interrupted. The item was preserved at ", "移动中断，项目已保存在 ") + String(detail[start..<range.upperBound])
        }
        if let failure = result.failure { return failure }
        if detail.contains("BURROW_UNINSTALL_ERROR " + nonce + " ticket") {
            return localized("The administrator grant could not be used for this operation. The app is still installed.",
                             "本次操作未能使用管理员授权，应用仍在原处。")
        }
        if detail.contains("BURROW_AUTH_CANCELLED") {
            return localized("Authorization cancelled. The app and its data were kept.",
                             "已取消授权，应用和数据已保留。")
        }
        if detail.contains("BURROW_UNINSTALL_ERROR " + nonce + " auth") {
            return localized("Authorization was denied. Check your account password and administrator access, then review again.",
                             "授权未通过，应用和数据已保留。请核对账户密码和管理员权限，再重新预览。")
        }
        if detail.contains("BURROW_UNINSTALL_ERROR " + nonce + " stage") {
            return localized("Burrow could not prepare the secure move to the Trash. The app is still installed.",
                             "无法创建移入废纸篓所需的暂存目录，应用仍在原处。")
        }
        if detail.contains("macOS denied Trash access") {
            return localized("macOS denied access to the Trash. Check Burrow’s access under Privacy & Security.",
                             "macOS 拒绝了废纸篓访问请求。请在系统设置的「隐私与安全性」中检查 Burrow 的访问权限。")
        }
        return removed
            ? localized("The app is no longer at its original location. Some associated files may remain.",
                        "应用已移出原位置，部分关联文件可能仍在。")
            : localized("The app is still installed. Close it if it is running, then refresh and review again.",
                        "应用仍在原处。如果应用正在运行，请先退出，再刷新列表并重新预览。")
    }

}
