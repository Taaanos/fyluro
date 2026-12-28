import CoreGraphics
import Foundation
import FyluroCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct PDFReceiptExporter {
    private typealias ReceiptReport = PDFReceiptReport

    private let destinationRoot: URL
    private let fallbackRoot: URL
    private let fileManager: FileManager
    private let fileOpenerHooks: SafeDestinationFileOpener.Hooks
    private let reportBuilder: PDFReceiptReportBuilder

    init(
        destinationRoot: URL,
        fallbackRoot: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
        fileManager: FileManager = .default,
        fileOpenerHooks: SafeDestinationFileOpener.Hooks = .system,
        reportBuilder: PDFReceiptReportBuilder = .init()
    ) {
        self.destinationRoot = destinationRoot
        self.fallbackRoot = fallbackRoot
        self.fileManager = fileManager
        self.fileOpenerHooks = fileOpenerHooks
        self.reportBuilder = reportBuilder
    }

    func write(
        sessionID: String,
        sourcePath: String,
        destinationPath: String,
        dryRun: Bool,
        receiptSink: ReceiptSink,
        generatedAt: Date,
        finalStatus: String,
        failurePhase: IngestPhase?,
        failureReason: String?,
        summary: [String: Any],
        scanSummary: ScanSummary
    ) throws -> URL {
        let receiptURL = URL(fileURLWithPath: receiptSink.path, isDirectory: false)
        let outputURL = receiptURL.deletingPathExtension().appendingPathExtension("summary.pdf")

        let containmentRoot: URL
        switch receiptSink.kind {
        case .destination:
            containmentRoot = destinationRoot
        case .localFallback:
            containmentRoot = fallbackRoot
        }

        let fileOpener = SafeDestinationFileOpener(
            destinationRoot: containmentRoot,
            fileManager: fileManager,
            hooks: fileOpenerHooks
        )

        let report = buildReport(
            sessionID: sessionID,
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            dryRun: dryRun,
            receiptSink: receiptSink,
            generatedAt: generatedAt,
            finalStatus: finalStatus,
            failurePhase: failurePhase,
            failureReason: failureReason,
            summary: summary,
            scanSummary: scanSummary
        )

        let parentDir = try fileOpener.openOrCreateDestinationDirectory(for: outputURL.path)
        defer { close(parentDir.directoryFD) }

        let pdfData = try renderPDFData(report: report)
        let tempName = ".fyluro-\(UUID().uuidString.lowercased()).pdf.tmp"
        var tempFD = try fileOpener.createNewFileExclusive(named: tempName, in: parentDir.directoryFD)
        var tempUnrenamed = true
        defer {
            if tempFD >= 0 {
                close(tempFD)
            }
            if tempUnrenamed {
                try? fileOpener.unlinkFileNoFollow(named: tempName, in: parentDir.directoryFD)
            }
        }

        try writeAllBytes(pdfData, to: tempFD)

        if close(tempFD) != 0 {
            tempFD = -1
            throw SafeDestinationFileOpenerError.ioFailed(
                "Failed to close temporary PDF receipt file: \(String(cString: strerror(errno)))"
            )
        }
        tempFD = -1

        try fileOpener.renameFileExclusive(
            from: tempName,
            in: parentDir.directoryFD,
            to: parentDir.filename,
            in: parentDir.directoryFD
        )
        tempUnrenamed = false
        return outputURL
    }

    private func buildReport(
        sessionID: String,
        sourcePath: String,
        destinationPath: String,
        dryRun: Bool,
        receiptSink: ReceiptSink,
        generatedAt: Date,
        finalStatus: String,
        failurePhase: IngestPhase?,
        failureReason: String?,
        summary: [String: Any],
        scanSummary: ScanSummary
    ) -> ReceiptReport {
        reportBuilder.build(input: PDFReceiptReportInput(
            sessionID: sessionID,
            sourcePath: sourcePath,
            destinationPath: destinationPath,
            dryRun: dryRun,
            receiptPath: receiptSink.path,
            receiptSinkKind: receiptSink.kind.rawValue,
            generatedAt: generatedAt,
            finalStatus: finalStatus,
            failurePhase: failurePhase?.rawValue,
            failureReason: failureReason,
            summary: summary,
            scanSummary: scanSummary
        ))
    }

    private func renderPDFData(report: ReceiptReport) throws -> Data {
        let mutableData = NSMutableData()
        guard let consumer = CGDataConsumer(data: mutableData as CFMutableData) else {
            throw NSError(
                domain: "PDFReceiptExporter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed creating PDF data consumer"]
            )
        }

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw NSError(
                domain: "PDFReceiptExporter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed creating PDF context"]
            )
        }

        var composer = PDFReceiptPageComposer(report: report, context: context, mediaBox: mediaBox)
        composer.render()
        context.closePDF()
        return mutableData as Data
    }

    private func writeAllBytes(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard var pointer = rawBuffer.baseAddress else {
                return
            }

            var remainingBytes = rawBuffer.count
            while remainingBytes > 0 {
                #if canImport(Darwin)
                let bytesWritten = Darwin.write(fd, pointer, remainingBytes)
                #else
                let bytesWritten = Glibc.write(fd, pointer, remainingBytes)
                #endif
                if bytesWritten < 0 {
                    if errno == EINTR {
                        continue
                    }
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to write temporary PDF receipt file: \(String(cString: strerror(errno)))"
                    )
                }
                if bytesWritten == 0 {
                    throw SafeDestinationFileOpenerError.ioFailed(
                        "Failed to write temporary PDF receipt file: zero bytes written"
                    )
                }

                remainingBytes -= bytesWritten
                pointer = pointer.advanced(by: bytesWritten)
            }
        }
    }
}
