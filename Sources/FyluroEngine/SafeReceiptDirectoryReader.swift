import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct SafeReceiptDirectoryReader {
    static let receiptsDirectoryName = "_ingest_receipts"

    enum ReceiptEntry: Equatable, Sendable {
        case regular(fileName: String, identity: DestinationFileIdentity)
        case unreadable(fileName: String, error: SafeDestinationFileOpenerError)
    }

    struct OpenedDirectory {
        let directoryFD: Int32
        let directoryModificationTimeInterval: TimeInterval?
        private let fileOpener: SafeDestinationFileOpener

        fileprivate init(
            directoryFD: Int32,
            directoryModificationTimeInterval: TimeInterval?,
            fileOpener: SafeDestinationFileOpener
        ) {
            self.directoryFD = directoryFD
            self.directoryModificationTimeInterval = directoryModificationTimeInterval
            self.fileOpener = fileOpener
        }

        func listReceiptEntries(excludedFileName: String? = nil) throws -> [ReceiptEntry] {
            let names = try fileOpener.listDirectoryEntryNames(in: directoryFD)
            var entries: [ReceiptEntry] = []

            for name in names {
                // Skip hidden files including macOS AppleDouble metadata (._*.ndjson).
                guard !name.hasPrefix("."),
                      (name as NSString).pathExtension.lowercased() == "ndjson" else {
                    continue
                }
                if let excludedFileName, name == excludedFileName {
                    continue
                }

                do {
                    switch try fileOpener.inspectEntry(named: name, in: directoryFD) {
                    case .regularFile(let identity):
                        entries.append(.regular(fileName: name, identity: identity))
                    case .missing, .nonRegular:
                        continue
                    }
                } catch let openerError as SafeDestinationFileOpenerError {
                    entries.append(.unreadable(fileName: name, error: openerError))
                }
            }

            return entries
        }

        func openReceiptForRead(
            named fileName: String,
            disableOSCache: Bool = false
        ) throws -> ExistingFileOpenResult {
            try fileOpener.openFileForRead(
                named: fileName,
                in: directoryFD,
                disableOSCache: disableOSCache
            )
        }
    }

    private let fileOpener: SafeDestinationFileOpener

    init(
        destinationRoot: URL,
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system
    ) {
        self.fileOpener = SafeDestinationFileOpener(
            destinationRoot: destinationRoot,
            fileManager: fileManager,
            hooks: fileOpenerHooks
        )
    }

    func withReceiptsDirectory<T>(_ body: (OpenedDirectory?) throws -> T) throws -> T {
        guard let dirFD = try fileOpener.openExistingDirectory(
            atRelativeComponents: [Self.receiptsDirectoryName]
        ) else {
            return try body(nil)
        }
        defer { close(dirFD) }

        let opened = OpenedDirectory(
            directoryFD: dirFD,
            directoryModificationTimeInterval: fileOpener.descriptorModificationTimeInterval(for: dirFD),
            fileOpener: fileOpener
        )
        return try body(opened)
    }
}
