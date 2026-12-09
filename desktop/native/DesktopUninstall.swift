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
        let failure = result.failure ?? (detail.contains("Admin access denied") ?
            localized("Authorization was cancelled or denied. You can review and try again.", "授权已取消或未通过，可以重新预览后再试。") : String(detail.suffix(1200)))
        if let previewReply {
            previewReply(nil, failure.isEmpty ? localized("The uninstall review did not complete.", "卸载预览未完成。") : failure)
        }
        if let resultReply {
            let removed = !FileManager.default.fileExists(atPath: path)
            if result.status == 0, result.failure == nil, removed {
                resultReply(detail, nil)
            } else {
                resultReply(nil, localized("Uninstall did not complete. ", "卸载未完整完成。") + failure)
            }
        }
        cancellationReply?(true, nil)
        command = nil
    }
}
