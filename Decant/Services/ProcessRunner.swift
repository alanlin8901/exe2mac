import Darwin
import Foundation

enum ProcessRunner {
    static func run(
        _ executable: String,
        arguments: [String],
        log: @escaping @Sendable (String) -> Void
    ) async throws {
        let command = Command()
        try await withTaskCancellationHandler {
            try await command.execute(URL(fileURLWithPath: executable), arguments: arguments, log: log)
        } onCancel: {
            Task { await command.cancel() }
        }
    }

    // One actor per invocation serializes launch and cancellation, including cancellation during run().
    private actor Command {
        private let process = Process()
        private var processGroup: pid_t?

        func execute(_ url: URL, arguments: [String], log: @escaping @Sendable (String) -> Void) async throws {
            let stdout = Pipe()
            let stderr = Pipe()
            process.executableURL = url
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = stderr

            let name = url.lastPathComponent
            try Task.checkCancellation()
            log("▶ \(name) \(arguments.joined(separator: " "))")
            async let output: Void = Self.drain(stdout.fileHandleForReading, label: name, log: log)
            async let errors: Void = Self.drain(stderr.fileHandleForReading, label: "\(name) stderr", log: log)
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { finished in
                    continuation.resume(returning: finished.terminationStatus)
                }
                do {
                    try process.run()
                    let pid = process.processIdentifier
                    if pid > 1, getpgid(pid) == pid { processGroup = pid }
                } catch {
                    process.terminationHandler = nil
                    // A failed launch leaves the pipes open. Signal EOF to both readers.
                    try? stdout.fileHandleForWriting.close()
                    try? stderr.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                }
            }
            _ = await (output, errors)
            processGroup = nil
            try Task.checkCancellation()
            guard status == 0 else { throw BuildError.commandFailed(name, status) }
        }

        func cancel() async {
            guard process.isRunning || processGroup != nil else { return }
            if process.isRunning { process.terminate() }
            try? await Task.sleep(for: .seconds(1))
            // Helpers may still be holding a pipe after their parent exited.
            if let processGroup {
                killpg(processGroup, SIGKILL)
            } else if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }

        private static func drain(
            _ handle: FileHandle,
            label: String,
            log: @escaping @Sendable (String) -> Void
        ) async {
            // Keep blocking pipe reads off Swift's cooperative executor. Decode only complete lines
            // so a multibyte character split between reads survives intact.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    readLines(handle) { log("[\(label)] \($0)") }
                    continuation.resume()
                }
            }
        }

        private static func readLines(_ handle: FileHandle, emit: (String) -> Void) {
            var pending = [UInt8]()
            func flush() {
                guard !pending.isEmpty else { return }
                emit(String(decoding: pending, as: UTF8.self))
                pending.removeAll(keepingCapacity: true)
            }
            while true {
                let chunk = autoreleasepool { handle.availableData }
                guard !chunk.isEmpty else { break }
                for byte in chunk {
                    if byte == 10 || byte == 13 {
                        flush()
                    } else {
                        pending.append(byte)
                    }
                }
            }
            flush()
        }
    }
}
