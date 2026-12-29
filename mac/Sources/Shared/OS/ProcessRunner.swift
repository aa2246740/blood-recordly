import Foundation

/// 异步子进程：收集 stdout/stderr，支持取消，逐行回调 stderr 便于显示进度。
final class ProcessRunner: @unchecked Sendable {
    struct Result {
        var status: Int32
        var stdout: String
        var stderr: String
        var cancelled: Bool
        var duration: TimeInterval
    }

    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.lock(); cancelled = true; let p = process; lock.unlock()
        guard let p, p.isRunning else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
    }

    func run(_ executable: URL, arguments: [String], cwd: URL?, environment: [String: String] = Toolchain.environment,
             onLine: (@Sendable (String) -> Void)? = nil) async throws -> Result {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.environment = environment
        if let cwd { p.currentDirectoryURL = cwd }
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        p.standardInput = FileHandle.nullDevice

        let collector = OutputCollector(onLine: onLine)
        outPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { collector.appendOut(d) }
        }
        errPipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if !d.isEmpty { collector.appendErr(d) }
        }

        let alreadyCancelled: Bool = lock.withLock {
            if cancelled { return true }
            process = p
            return false
        }
        if alreadyCancelled { throw CancellationError() }

        let started = Date()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Result, Error>) in
                p.terminationHandler = { proc in
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    collector.appendOut(outPipe.fileHandleForReading.readDataToEndOfFile())
                    collector.appendErr(errPipe.fileHandleForReading.readDataToEndOfFile())
                    collector.flush()
                    let c = self.lock.withLock { () -> Bool in
                        let cancelled = self.cancelled
                        self.process = nil
                        return cancelled
                    }
                    cont.resume(returning: Result(
                        status: proc.terminationStatus, stdout: collector.outString, stderr: collector.errString,
                        cancelled: c, duration: Date().timeIntervalSince(started)))
                }
                do { try p.run() } catch {
                    p.terminationHandler = nil
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    self.lock.lock(); self.process = nil; self.lock.unlock()
                    cont.resume(throwing: error)
                }
            }
        } onCancel: {
            self.cancel()
        }
    }
}

private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()
    private var pending = Data()
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    func appendOut(_ d: Data) { lock.lock(); out.append(d); lock.unlock() }

    func appendErr(_ d: Data) {
        guard !d.isEmpty else { return }
        lock.lock()
        err.append(d)
        pending.append(d)
        var lines: [String] = []
        // \n 与 \r 都视为换行（ffmpeg 风格进度使用 \r）
        while let i = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = pending[pending.startIndex..<i]
            pending.removeSubrange(pending.startIndex...i)
            if let s = String(data: line, encoding: .utf8), !s.trimmingCharacters(in: .whitespaces).isEmpty { lines.append(s) }
        }
        lock.unlock()
        if let onLine { lines.forEach(onLine) }
    }

    func flush() {
        lock.lock()
        let rest = pending; pending = Data()
        lock.unlock()
        if let onLine, let s = String(data: rest, encoding: .utf8), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { onLine(s) }
    }

    var outString: String { lock.lock(); defer { lock.unlock() }; return String(decoding: out, as: UTF8.self) }
    var errString: String { lock.lock(); defer { lock.unlock() }; return String(decoding: err, as: UTF8.self) }
}
