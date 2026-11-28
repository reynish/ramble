import Darwin
import Dispatch
import Foundation

nonisolated public struct LocalCLIRefiner: Sendable {
    public init() {}

    public func refine(
        systemPrompt: String,
        userPrompt: String,
        backend: AIBackendConfig
    ) async throws -> String {
        let executableURL = try resolveExecutableURL(for: backend.cliExecutablePath)

        let combinedPrompt = """
        \(systemPrompt)

        \(userPrompt)
        """

        let usesPlaceholder = backend.cliArguments.contains { $0.contains("{{PROMPT}}") }
        let resolvedArguments: [String]
        let stdinPayload: String?

        if usesPlaceholder {
            resolvedArguments = backend.cliArguments.map {
                $0.replacingOccurrences(of: "{{PROMPT}}", with: combinedPrompt)
            }
            stdinPayload = nil
        } else {
            resolvedArguments = backend.cliArguments
            stdinPayload = combinedPrompt
        }

        let timeout = max(1.0, backend.timeoutSeconds)
        let result = try await runProcess(
            executableURL: executableURL,
            arguments: resolvedArguments,
            stdinText: stdinPayload,
            timeoutSeconds: timeout
        )

        let stdoutText = stripANSIEscapes(result.stdout)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stderrText = stripANSIEscapes(result.stderr)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard result.exitCode == 0 else {
            let detail = stderrText.isEmpty ? stdoutText : stderrText
            throw RambleError.cliExecutionFailed(
                exitCode: result.exitCode,
                stderr: detail.isEmpty ? "Process exited with status \(result.exitCode)." : detail
            )
        }

        guard !stdoutText.isEmpty else {
            throw RambleError.cliExecutionFailed(
                exitCode: result.exitCode,
                stderr: stderrText.isEmpty ? "CLI returned empty output." : stderrText
            )
        }

        return stdoutText
    }

    public func testCLI(backend: AIBackendConfig) async -> ConnectionTestResult {
        let startedAt = Date()

        do {
            let executableURL = try resolveExecutableURL(for: backend.cliExecutablePath)
            var probeConfig = backend
            probeConfig.timeoutSeconds = min(max(5.0, backend.timeoutSeconds), 20.0)

            let output = try await refine(
                systemPrompt: "You are a dictation cleaner. Remove filler words and return ONLY the cleaned text with no commentary.",
                userPrompt: "<raw_dictation>\num hello world\n</raw_dictation>",
                backend: probeConfig
            )

            let latencyMs = elapsedMilliseconds(since: startedAt)
            let preview = output.count > 80 ? String(output.prefix(80)) + "…" : output
            return ConnectionTestResult(
                succeeded: true,
                latencyMilliseconds: latencyMs,
                message: "CLI '\(executableURL.lastPathComponent)' ready (output: \"\(preview)\")."
            )
        } catch {
            let latencyMs = elapsedMilliseconds(since: startedAt)
            return ConnectionTestResult(
                succeeded: false,
                latencyMilliseconds: latencyMs,
                message: error.localizedDescription
            )
        }
    }

    // MARK: - Executable Resolution

    public func resolveExecutableURL(for rawCommandOrPath: String) throws -> URL {
        let trimmed = rawCommandOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RambleError.cliExecutableNotFound(path: rawCommandOrPath)
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        let fileManager = FileManager.default

        if expanded.contains("/") {
            if isRunnableFile(atPath: expanded, fileManager: fileManager) {
                return URL(fileURLWithPath: expanded)
            }
            throw RambleError.cliExecutableNotFound(path: rawCommandOrPath)
        }

        for directory in searchDirectories() {
            let candidatePath = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(expanded)
                .path
            if isRunnableFile(atPath: candidatePath, fileManager: fileManager) {
                return URL(fileURLWithPath: candidatePath)
            }
        }

        throw RambleError.cliExecutableNotFound(path: rawCommandOrPath)
    }

    private func isRunnableFile(atPath path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: path)
    }

    private func searchDirectories() -> [String] {
        let home = NSHomeDirectory()
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let pathEntries = envPath
            .split(separator: ":")
            .map { ($0 as NSString).expandingTildeInPath }

        let standardEntries = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.bun/bin",
            "\(home)/.cargo/bin",
            "/usr/bin",
            "/bin"
        ]

        var seen = Set<String>()
        var ordered: [String] = []
        for entry in pathEntries + standardEntries {
            let cleaned = entry.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty, !seen.contains(cleaned) else { continue }
            seen.insert(cleaned)
            ordered.append(cleaned)
        }
        return ordered
    }

    private func augmentedEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        env["PATH"] = searchDirectories().joined(separator: ":")
        return env
    }

    // MARK: - Process Execution

    private func runProcess(
        executableURL: URL,
        arguments: [String],
        stdinText: String?,
        timeoutSeconds: Double
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        try Task.checkCancellation()

        let state = ProcessRunnerState()
        let environment = augmentedEnvironment()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.setContinuation(continuation) else {
                    continuation.resume(throwing: CancellationError())
                    return
                }

                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = executableURL
                    process.arguments = arguments
                    process.environment = environment

                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    let stdinPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe
                    process.standardInput = stdinPipe

                    guard state.attachProcess(process) else {
                        try? stdinPipe.fileHandleForWriting.close()
                        return
                    }

                    let timeoutItem = DispatchWorkItem {
                        state.cancelOrTimeout(with: RambleError.timeout(seconds: timeoutSeconds))
                    }
                    state.setTimeoutWorkItem(timeoutItem)
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(
                        deadline: .now() + timeoutSeconds,
                        execute: timeoutItem
                    )

                    do {
                        try process.run()
                    } catch {
                        state.complete(with: .failure(RambleError.cliExecutionFailed(
                            exitCode: -1,
                            stderr: error.localizedDescription
                        )))
                        return
                    }

                    let ioGroup = DispatchGroup()
                    let outputBox = OutputDataBox()

                    // Write stdin on a dedicated thread so large payloads cannot block stdout/stderr draining.
                    DispatchQueue.global(qos: .userInitiated).async {
                        let writeHandle = stdinPipe.fileHandleForWriting
                        _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
                        if let stdinText, let data = stdinText.data(using: .utf8), !data.isEmpty {
                            try? writeHandle.write(contentsOf: data)
                        }
                        try? writeHandle.close()
                    }

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                        outputBox.setStdout(data)
                        ioGroup.leave()
                    }

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                        outputBox.setStderr(data)
                        ioGroup.leave()
                    }

                    process.waitUntilExit()
                    ioGroup.wait()

                    let (stdoutData, stderrData) = outputBox.snapshot()
                    let stdoutString = String(data: stdoutData, encoding: .utf8) ?? ""
                    let stderrString = String(data: stderrData, encoding: .utf8) ?? ""
                    state.complete(with: .success((process.terminationStatus, stdoutString, stderrString)))
                }
            }
        } onCancel: {
            state.cancelOrTimeout(with: CancellationError())
        }
    }

    // MARK: - Helpers

    private func stripANSIEscapes(_ input: String) -> String {
        let pattern = #"\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: "")
    }

    private func elapsedMilliseconds(since start: Date) -> Int {
        max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
    }
}

// MARK: - Thread-safe Process Coordination

nonisolated private final class OutputDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stdoutData = Data()
    private var stderrData = Data()

    func setStdout(_ data: Data) {
        lock.lock()
        stdoutData = data
        lock.unlock()
    }

    func setStderr(_ data: Data) {
        lock.lock()
        stderrData = data
        lock.unlock()
    }

    func snapshot() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (stdoutData, stderrData)
    }
}

nonisolated private final class ProcessRunnerState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(exitCode: Int32, stdout: String, stderr: String), Error>?
    private var process: Process?
    private var timeoutWorkItem: DispatchWorkItem?
    private var isFinished = false

    func setContinuation(_ continuation: CheckedContinuation<(exitCode: Int32, stdout: String, stderr: String), Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        self.continuation = continuation
        return true
    }

    func setTimeoutWorkItem(_ workItem: DispatchWorkItem) {
        lock.lock()
        defer { lock.unlock() }
        if isFinished {
            workItem.cancel()
        } else {
            self.timeoutWorkItem = workItem
        }
    }

    func attachProcess(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        self.process = process
        return true
    }

    func complete(with result: Result<(exitCode: Int32, stdout: String, stderr: String), Error>) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let cont = continuation
        continuation = nil
        let workItem = timeoutWorkItem
        timeoutWorkItem = nil
        process = nil
        lock.unlock()

        workItem?.cancel()
        cont?.resume(with: result)
    }

    func cancelOrTimeout(with error: Error) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let cont = continuation
        continuation = nil
        let runningProcess = process
        process = nil
        let workItem = timeoutWorkItem
        timeoutWorkItem = nil
        lock.unlock()

        workItem?.cancel()
        if let runningProcess, runningProcess.isRunning {
            let pid = runningProcess.processIdentifier
            runningProcess.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.4) {
                if runningProcess.isRunning, pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
        cont?.resume(throwing: error)
    }
}
