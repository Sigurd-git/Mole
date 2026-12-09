import Darwin
import Foundation

struct CommandResult {
    let status: Int32
    let stdout: String
    let stderr: String
    let failure: String?
}

// Keep both pipes draining even if the command fills one of them before it exits.
// Each reader owns its buffer on the I/O queue and closes only its own descriptor.
private final class CommandOutput {
    private static let queue = DispatchQueue(label: "com.sigurd.burrow.cli-output")
    private let source: DispatchSourceRead
    private let descriptor: Int32
    private let limit: Int
    private let line: (@MainActor (String) -> Void)?
    private let overflow: (@MainActor () -> Void)?
    private let finished: @MainActor (Data) -> Void
    private var buffer = Data()

    init(
        reading handle: FileHandle,
        limit: Int,
        line: (@MainActor (String) -> Void)? = nil,
        overflow: (@MainActor () -> Void)? = nil,
        finished: @escaping @MainActor (Data) -> Void
    ) {
        descriptor = handle.fileDescriptor
        self.limit = limit
        self.line = line
        self.overflow = overflow
        self.finished = finished
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { try? handle.close() }
        source.resume()
    }

    func close() {
        source.cancel()
    }

    private func drain() {
        var chunk = [UInt8](repeating: 0, count: 16 * 1024)
        let length = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        if length == 0 {
            finish()
        } else if length < 0 {
            if errno != EINTR && errno != EAGAIN { finish() }
        } else {
            let capacity = limit - buffer.count
            if length > capacity, let overflow {
                DispatchQueue.main.async { overflow() }
                finish()
                return
            }
            buffer.append(contentsOf: chunk.prefix(min(length, capacity)))
            if let line {
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let text = String(decoding: buffer[..<newline], as: UTF8.self)
                    buffer.removeSubrange(...newline)
                    DispatchQueue.main.async { line(text) }
                }
            }
        }
    }

    private func finish() {
        source.cancel()
        let data = buffer
        let callback = finished
        DispatchQueue.main.async { callback(data) }
    }
}

@MainActor
final class CLICommand {
    private let process = Process()
    private let deadline: TimeInterval
    private var completion: ((CommandResult) -> Void)?
    private var timer: DispatchWorkItem?
    private var stdoutReader: CommandOutput?
    private var stderrReader: CommandOutput?
    private var stdout: Data?
    private var stderr: Data?
    private var status: Int32?
    private var failure: String?
    private(set) var cancelled = false

    init(deadline: TimeInterval, completion: @escaping (CommandResult) -> Void) {
        self.deadline = deadline
        self.completion = completion
    }

    func start(executable: URL, arguments: [String], input: Pipe? = nil, authorize: Bool = false, onLine: ((String) -> Void)? = nil) throws {
        let out = Pipe()
        let err = Pipe()
        let helpers = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        process.executableURL = authorize ? helpers.appendingPathComponent("session") : executable
        #if BURROW_SMOKE_TEST
        let testEnvironment = ProcessInfo.processInfo.environment
        if authorize, arguments.first == "uninstall", testEnvironment["MOLE_TEST_NO_AUTH"] == "1",
           let launcher = testEnvironment["BURROW_TEST_ACCOUNT_LAUNCHER"] {
            process.executableURL = URL(fileURLWithPath: launcher)
        }
        #endif
        process.arguments = authorize ? [executable.path] + arguments : arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = (input as Any?) ?? FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        environment["TERM"] = "dumb"
        environment["NO_COLOR"] = "1"
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["MOLE_DESKTOP_USER_SCOPE"] = "1"
        environment.removeValue(forKey: "BURROW_AUTH_SESSION")
        environment.removeValue(forKey: "SUDO_ASKPASS")
        if authorize {
            let reason: String
            if arguments.first == "uninstall" {
                reason = localized("Uninstall ", "卸载 ") + (arguments.dropLast().last ?? "")
            } else if arguments.first == "optimize" {
                reason = localized("Apply the reviewed system maintenance tasks.", "执行已预览的系统维护任务。")
            } else {
                reason = arguments.first == "scan" ? localized("Inspect system cleanup candidates.", "扫描系统清理项目。")
                    : localized("Clean the selected system items.", "清理选中的系统项目。")
            }
            environment["BURROW_AUTH_REASON"] = reason
            environment["BURROW_AUTH_SESSION"] = "1"
            if arguments.first == "optimize" { environment["MOLE_DESKTOP_USER_SCOPE"] = "0" }
            environment["SUDO_ASKPASS"] = helpers.appendingPathComponent("askpass").path
        }
        environment.removeValue(forKey: "MOLE_DRY_RUN")
        environment.removeValue(forKey: "MOLE_DELETE_MODE")
        environment.removeValue(forKey: "BASH_ENV")
        environment.removeValue(forKey: "ENV")
        process.environment = environment

        process.terminationHandler = { [weak self] child in
            let code = child.terminationStatus
            DispatchQueue.main.async {
                self?.status = code
                self?.finishIfReady()
            }
        }
        try process.run()

        let stream: (@MainActor (String) -> Void)?
        if let onLine {
            stream = { [weak self] text in
                guard let self, self.failure == nil, self.completion != nil else { return }
                self.armTimer()
                onLine(text)
            }
        } else {
            stream = nil
        }
        stdoutReader = CommandOutput(
            reading: out.fileHandleForReading, limit: onLine == nil ? 24 * 1024 * 1024 : 2 * 1024 * 1024,
            line: stream,
            overflow: { [weak self] in self?.stop(localized("Mole returned too much data.", "Mole 返回的数据量过大。")) },
            finished: { [weak self] data in
                self?.stdout = data
                self?.finishIfReady()
            }
        )
        stderrReader = CommandOutput(reading: err.fileHandleForReading, limit: 32 * 1024) { [weak self] data in
            self?.stderr = data
            self?.finishIfReady()
        }
        armTimer()
    }

    func cancel() {
        cancelled = true
        stop(localized("Cancelled.", "已取消。"))
    }

    private func armTimer() {
        timer?.cancel()
        let timer = DispatchWorkItem { [weak self] in
            self?.stop(localized("Mole did not finish in time.", "Mole 未在限定时间内完成。"))
        }
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline, execute: timer)
    }

    private func stop(_ reason: String) {
        guard failure == nil, completion != nil else { return }
        failure = reason
        timer?.cancel()
        if process.isRunning {
            signal(SIGTERM)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.process.isRunning else { return }
                self.signal(SIGKILL)
            }
        }
        // A terminated shell may leave a descendant holding an output pipe.
        // Bound that wait as well so a cancelled scan can always be retried.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.completion != nil else { return }
            self.finish()
        }
    }

    private func signal(_ signal: Int32) {
        let pid = process.processIdentifier
        guard pid > 1 else { return }
        if getpgid(pid) == pid {
            _ = kill(-pid, signal)
        } else if process.isRunning {
            _ = kill(pid, signal)
        }
    }

    private func finishIfReady() {
        if status != nil, stdout != nil, stderr != nil { finish() }
    }

    private func finish() {
        guard let completion else { return }
        self.completion = nil
        timer?.cancel()
        stdoutReader?.close()
        stderrReader?.close()
        completion(CommandResult(
            status: status ?? -1,
            stdout: String(decoding: stdout ?? Data(), as: UTF8.self),
            stderr: String(decoding: stderr ?? Data(), as: UTF8.self),
            failure: failure
        ))
    }
}
