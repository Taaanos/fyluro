import Foundation

final class ThreadSafeErrorBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedError: Error?

    func recordIfNeeded(_ error: Error) {
        lock.lock()
        defer { lock.unlock() }
        if storedError == nil {
            storedError = error
        }
    }

    var value: Error? {
        lock.lock()
        defer { lock.unlock() }
        return storedError
    }
}

struct TestFaultInjectionError: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

struct FailureContext {
    let phase: IngestPhase
    let message: String
}

struct IngestRuntimeError: Error {
    let phase: IngestPhase
    let message: String
    let receiptErrorRecorded: Bool

    init(phase: IngestPhase, message: String, receiptErrorRecorded: Bool = false) {
        self.phase = phase
        self.message = message
        self.receiptErrorRecorded = receiptErrorRecorded
    }
}

struct ReceiptOutcomeTotals {
    var copied = 0
    var verified = 0
    var committed = 0
    var duplicateNotCopied = 0
    var conflictsRenamed = 0
    var errors = 0
    var plannedStageAndCommit = 0
}

struct ReceiptTouchedPaths {
    private var createdDirectories: Set<String> = []
    private var deletedPaths: Set<String> = []
    private var writtenReceiptFiles: Set<String> = []

    mutating func addCreatedDirectory(_ path: String) {
        createdDirectories.insert(path)
    }

    mutating func addDeletedPath(_ path: String) {
        deletedPaths.insert(path)
    }

    mutating func addWrittenReceiptFile(_ path: String) {
        writtenReceiptFiles.insert(path)
    }

    func payload(with receiptWriter: ReceiptWriter) -> [String: Any] {
        let receiptPaths = Set(receiptWriter.receiptPaths.map(\.path))
        return [
            "created_directories": createdDirectories.sorted(),
            "deleted_paths": deletedPaths.sorted(),
            "written_receipt_files": writtenReceiptFiles.union(receiptPaths).sorted(),
        ]
    }
}
