import Foundation

/// Splits streamed bytes into lines. Handles \n, \r\n and the \r-only progress
/// updates that ffmpeg and whisper-cli print.
final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let emit: @Sendable (String) -> Void

    init(emit: @escaping @Sendable (String) -> Void) {
        self.emit = emit
    }

    func feed(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = Data(buffer[buffer.startIndex..<index])
            buffer.removeSubrange(buffer.startIndex...index)
            if let line = String(data: lineData, encoding: .utf8)?.trimmingCharacters(in: .whitespaces),
               !line.isEmpty {
                lines.append(line)
            }
        }
        lock.unlock()
        lines.forEach(emit)
    }

    func flush() {
        lock.lock()
        let rest = buffer
        buffer = Data()
        lock.unlock()
        if let line = String(data: rest, encoding: .utf8)?.trimmingCharacters(in: .whitespaces), !line.isEmpty {
            emit(line)
        }
    }
}

/// Runs an external command with Process, streams its output line by line,
/// and supports cancellation. Async, so the UI never blocks.
final class ProcessRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelRequested = false

    func terminate() {
        lock.lock()
        cancelRequested = true
        let running = process
        lock.unlock()
        if let running, running.isRunning {
            running.terminate()
        }
    }

    /// Returns the process exit status. Throws only if the process cannot be launched.
    func run(_ executable: String,
             _ arguments: [String],
             onLine: @escaping @Sendable (String) -> Void) async throws -> Int32 {
        try await withTaskCancellationHandler {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice

                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr

                let outSplitter = LineSplitter(emit: onLine)
                let errSplitter = LineSplitter(emit: onLine)

                stdout.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        outSplitter.feed(data)
                    }
                }
                stderr.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    if data.isEmpty {
                        handle.readabilityHandler = nil
                    } else {
                        errSplitter.feed(data)
                    }
                }

                process.terminationHandler = { finished in
                    stdout.fileHandleForReading.readabilityHandler = nil
                    stderr.fileHandleForReading.readabilityHandler = nil
                    if let rest = try? stdout.fileHandleForReading.readToEnd() { outSplitter.feed(rest) }
                    if let rest = try? stderr.fileHandleForReading.readToEnd() { errSplitter.feed(rest) }
                    outSplitter.flush()
                    errSplitter.flush()
                    continuation.resume(returning: finished.terminationStatus)
                }

                self.lock.lock()
                self.process = process
                let alreadyCancelled = self.cancelRequested
                self.lock.unlock()

                do {
                    try process.run()
                } catch {
                    stdout.fileHandleForReading.readabilityHandler = nil
                    stderr.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                    return
                }

                if alreadyCancelled {
                    process.terminate()
                }
            }
        } onCancel: {
            self.terminate()
        }
    }
}
