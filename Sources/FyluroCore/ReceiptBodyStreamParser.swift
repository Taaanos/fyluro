import Foundation

/// Constant-memory streaming parser for Fyluro NDJSON receipt bodies.
///
/// Validates full RFC 8259 JSON syntax for every line while extracting only the
/// fields needed to decide library evidence (`ROL-6` Sections 10 and 11, `ADR-010`).
public struct ReceiptBodyStreamParser: Sendable {
    private enum LinePhase: Sendable {
        case awaitingHeader
        case readingHeader
        case awaitingBodyLine
        case readingBodyLine
        case pendingTrailingLineError(reason: String)
        case failed(reason: String)
    }

    private enum ParsedStatus: UInt8, Sendable {
        case absent
        case completed
        case other
    }

    private static let headerMaxBytes = 262_144

    private var linePhase: LinePhase = .awaitingHeader
    private var headerBuffer = Data()
    private var header: ReceiptHeaderEvidence?
    private var lineParser = ReceiptBodyJSONLineParser()

    private var sawCommitEvent = false
    private var sawSummary = false
    private var summaryCommitted = 0
    private var summaryDuplicateNotCopied = 0
    private var summaryStatus: ParsedStatus = .absent
    private var sawSessionFinished = false
    private var finishedStatus: ParsedStatus = .absent

    public init() {}

    /// Feeds raw receipt bytes into the parser.
    ///
    /// Returns `false` once a terminal failure state is reached so callers can stop reading early.
    public mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let count = bytes.count
        var index = 0

        while index < count {
            switch linePhase {
            case .failed:
                return false

            case .awaitingHeader:
                let byte = bytes[index]
                if byte == 0x0A || byte == 0x0D {
                    index += 1
                    continue
                }
                headerBuffer.removeAll(keepingCapacity: true)
                linePhase = .readingHeader

            case .readingHeader:
                var newlineIndex: Int?
                var scan = index
                while scan < count {
                    if bytes[scan] == 0x0A {
                        newlineIndex = scan
                        break
                    }
                    scan += 1
                }

                let end = newlineIndex ?? count
                let chunkLength = end - index
                if headerBuffer.count + chunkLength > Self.headerMaxBytes {
                    linePhase = .failed(reason: "receipt header exceeds maximum size")
                    return false
                }
                if chunkLength > 0, let base = bytes.baseAddress {
                    headerBuffer.append(base.advanced(by: index), count: chunkLength)
                }

                if newlineIndex != nil {
                    if !finalizeHeader() {
                        return false
                    }
                    index = end + 1
                } else {
                    index = count
                }

            case .awaitingBodyLine:
                let byte = bytes[index]
                if byte == 0x0A || byte == 0x0D {
                    index += 1
                    continue
                }
                lineParser.reset()
                linePhase = .readingBodyLine

            case .readingBodyLine:
                var newlineIndex: Int?
                var scan = index
                while scan < count {
                    if bytes[scan] == 0x0A {
                        newlineIndex = scan
                        break
                    }
                    scan += 1
                }

                let end = newlineIndex ?? count
                if end > index, let base = bytes.baseAddress {
                    let slice = UnsafeBufferPointer(start: base.advanced(by: index), count: end - index)
                    lineParser.feed(slice)
                    if sawSessionFinished, lineParser.hasMalformedState {
                        linePhase = .failed(reason: "malformed JSON line")
                        return false
                    }
                }

                if newlineIndex != nil {
                    if !finalizeBodyLine() {
                        return false
                    }
                    index = end + 1
                } else {
                    index = count
                }

            case .pendingTrailingLineError(let reason):
                let byte = bytes[index]
                if byte == 0x0A || byte == 0x0D {
                    index += 1
                    continue
                }
                // Another non-empty line follows, so the previous malformed line was not a truncated tail.
                linePhase = .failed(reason: reason)
                return false
            }
        }

        return true
    }

    public mutating func feed(_ data: Data) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return feed(bytes)
        }
    }

    public mutating func finish() -> ReceiptBodyParseResult {
        switch linePhase {
        case .awaitingHeader:
            return .unreadable(reason: "empty receipt")
        case .readingHeader:
            if !finalizeHeader() {
                if case .failed(let reason) = linePhase {
                    return .unreadable(reason: reason)
                }
                return .unreadable(reason: "invalid receipt header")
            }
        case .readingBodyLine:
            _ = finalizeBodyLine()
        case .awaitingBodyLine, .pendingTrailingLineError:
            break
        case .failed(let reason):
            return .unreadable(reason: reason)
        }

        if case .failed(let reason) = linePhase {
            return .unreadable(reason: reason)
        }

        guard let header else {
            return .unreadable(reason: "empty receipt")
        }

        if header.dryRun {
            return .parsed(ReceiptBodyImpact(
                qualifiesAsLibraryEvidence: false,
                crashedWithCommit: false
            ))
        }

        let completed: Bool
        switch finishedStatus {
        case .completed:
            completed = (summaryStatus == .absent || summaryStatus == .completed)
        case .other:
            completed = false
        case .absent:
            completed = (summaryStatus == .completed)
        }

        let summaryImpact = summaryCommitted > 0 || (completed && summaryDuplicateNotCopied > 0)
        let crashedWithCommit = !sawSessionFinished && sawCommitEvent
        let qualifies = sawSummary ? (summaryImpact || crashedWithCommit) : sawCommitEvent

        return .parsed(ReceiptBodyImpact(
            qualifiesAsLibraryEvidence: qualifies,
            crashedWithCommit: crashedWithCommit
        ))
    }

    private mutating func finalizeHeader() -> Bool {
        switch ReceiptPathSchemeParser.parseHeaderLine(headerBuffer) {
        case .parsed(let parsedHeader):
            header = parsedHeader
            headerBuffer.removeAll(keepingCapacity: false)
            linePhase = .awaitingBodyLine
            return true
        case .unreadable(let reason):
            linePhase = .failed(reason: reason)
            return false
        }
    }

    private mutating func finalizeBodyLine() -> Bool {
        switch lineParser.finish() {
        case .valid(let line):
            switch line.eventType {
            case .fileCommitStarted, .fileCommitted:
                if line.phase == .commit, line.dataExecuted == .trueValue {
                    sawCommitEvent = true
                }
            case .summary:
                if line.sawTotalsByOutcomeObject {
                    summaryCommitted = line.totalsCommitted ?? 0
                    summaryDuplicateNotCopied = line.totalsDuplicateNotCopied ?? 0
                    summaryStatus = line.dataStatus
                    sawSummary = true
                }
            case .sessionFinished:
                sawSessionFinished = true
                finishedStatus = line.dataStatus
            case .other, .absent:
                break
            }
            linePhase = .awaitingBodyLine
            return true

        case .malformed:
            let reason = "malformed JSON line"
            if sawSessionFinished {
                linePhase = .failed(reason: reason)
                return false
            }
            // A process crash can truncate the final NDJSON line before SESSION_FINISHED.
            linePhase = .pendingTrailingLineError(reason: reason)
            return true

        case .missingEventType:
            let reason = "missing event_type in receipt line"
            if sawSessionFinished {
                linePhase = .failed(reason: reason)
                return false
            }
            linePhase = .pendingTrailingLineError(reason: reason)
            return true
        }
    }

    // MARK: - Single-line RFC 8259 JSON validator & field extractor

    private enum EventTypeKind: UInt8, Sendable {
        case absent
        case fileCommitStarted
        case fileCommitted
        case summary
        case sessionFinished
        case other
    }

    private enum PhaseKind: UInt8, Sendable {
        case other
        case commit
    }

    private enum BoolFieldValue: UInt8, Sendable {
        case absent
        case trueValue
        case falseValue
    }

    private struct ExtractedLine: Sendable {
        let eventType: EventTypeKind
        let phase: PhaseKind
        let dataExecuted: BoolFieldValue
        let dataStatus: ParsedStatus
        let sawTotalsByOutcomeObject: Bool
        let totalsCommitted: Int?
        let totalsDuplicateNotCopied: Int?
    }

    private enum LineResult: Sendable {
        case valid(ExtractedLine)
        case malformed
        case missingEventType
    }

    private struct ReceiptBodyJSONLineParser: Sendable {
        private enum State: UInt8, Sendable {
            case expectRootObjectStart
            case objectKeyOrEnd
            case objectKeyStart
            case objectColon
            case valueStart
            case arrayValueOrEnd
            case inString
            case inEscape
            case inUnicodeEscape
            case expectLowSurrogateBackslash
            case expectLowSurrogateU
            case inLowSurrogateEscape
            case inNumber
            case inLiteral
            case afterValue
            case afterRootObject
            case malformed
        }

        private enum ContainerKind: UInt8, Sendable {
            case object
            case array
        }

        private enum CaptureScope: UInt8, Sendable {
            case root
            case dataObject
            case totalsByOutcomeObject
        }

        private enum CaptureTarget: UInt8, Sendable {
            case none
            case key
            case eventType
            case phase
            case dataStatus
            case totalsCommitted
            case totalsDuplicateNotCopied
        }

        private enum NumberPhase: UInt8, Sendable {
            case start
            case afterMinus
            case zero
            case integerDigits
            case afterDot
            case fractionDigits
            case afterExponent
            case afterExponentSign
            case exponentDigits
        }

        private enum LiteralKind: UInt8, Sendable {
            case trueLiteral
            case falseLiteral
            case nullLiteral
        }

        private static let maxNestingDepth = 512
        private static let maxCaptureBytes = 32
        private static let maxNumberCaptureBytes = 64

        private static let trueBytes: [UInt8] = [0x74, 0x72, 0x75, 0x65] // "true"
        private static let falseBytes: [UInt8] = [0x66, 0x61, 0x6C, 0x73, 0x65] // "false"
        private static let nullBytes: [UInt8] = [0x6E, 0x75, 0x6C, 0x6C] // "null"

        private static let keyEventType: [UInt8] = Array("event_type".utf8)
        private static let keyPhase: [UInt8] = Array("phase".utf8)
        private static let keyData: [UInt8] = Array("data".utf8)
        private static let keyExecuted: [UInt8] = Array("executed".utf8)
        private static let keyStatus: [UInt8] = Array("status".utf8)
        private static let keyTotalsByOutcome: [UInt8] = Array("totals_by_outcome".utf8)
        private static let keyCommitted: [UInt8] = Array("committed".utf8)
        private static let keyDuplicateNotCopied: [UInt8] = Array("duplicate_not_copied".utf8)

        private static let valueFileCommitStarted: [UInt8] = Array("FILE_COMMIT_STARTED".utf8)
        private static let valueFileCommitted: [UInt8] = Array("FILE_COMMITTED".utf8)
        private static let valueSummary: [UInt8] = Array("SUMMARY".utf8)
        private static let valueSessionFinished: [UInt8] = Array("SESSION_FINISHED".utf8)
        private static let valueCommit: [UInt8] = Array("commit".utf8)
        private static let valueCompleted: [UInt8] = Array("completed".utf8)

        private var state: State = .expectRootObjectStart
        private var stack: [ContainerKind] = []
        private var scope: CaptureScope = .root
        private var captureTarget: CaptureTarget = .none
        private var captureBytes: [UInt8] = []
        private var captureOverflow = false
        private var readingObjectKey = false

        // String UTF-8 and \uXXXX surrogate state.
        private var utf8Remaining: UInt8 = 0
        private var utf8MinFirstContinuation: UInt8 = 0x80
        private var utf8MaxFirstContinuation: UInt8 = 0xBF
        private var unicodeDigitsRead: UInt8 = 0
        private var unicodeValue: UInt16 = 0
        private var pendingHighSurrogate: UInt16?

        // Number and literal state.
        private var numberPhase: NumberPhase = .start
        private var literalKind: LiteralKind = .nullLiteral
        private var literalIndex: UInt8 = 0

        // Current target key awaiting its value.
        private var pendingTarget: PendingFieldTarget = .none

        private enum PendingFieldTarget: UInt8, Sendable {
            case none
            case eventType
            case phase
            case data
            case dataExecuted
            case dataStatus
            case totalsByOutcome
            case totalsCommitted
            case totalsDuplicateNotCopied
        }

        // Extracted fields for the current line.
        private var eventType: EventTypeKind = .absent
        private var phase: PhaseKind = .other
        private var dataExecuted: BoolFieldValue = .absent
        private var dataStatus: ParsedStatus = .absent
        private var sawTotalsByOutcomeObject = false
        private var totalsCommitted: Int?
        private var totalsDuplicateNotCopied: Int?

        var hasMalformedState: Bool {
            state == .malformed
        }

        init() {
            stack.reserveCapacity(16)
            captureBytes.reserveCapacity(Self.maxNumberCaptureBytes)
        }

        mutating func reset() {
            state = .expectRootObjectStart
            stack.removeAll(keepingCapacity: true)
            scope = .root
            captureTarget = .none
            captureBytes.removeAll(keepingCapacity: true)
            captureOverflow = false
            readingObjectKey = false

            utf8Remaining = 0
            utf8MinFirstContinuation = 0x80
            utf8MaxFirstContinuation = 0xBF
            unicodeDigitsRead = 0
            unicodeValue = 0
            pendingHighSurrogate = nil

            numberPhase = .start
            literalKind = .nullLiteral
            literalIndex = 0
            pendingTarget = .none

            eventType = .absent
            phase = .other
            dataExecuted = .absent
            dataStatus = .absent
            sawTotalsByOutcomeObject = false
            totalsCommitted = nil
            totalsDuplicateNotCopied = nil
        }

        mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>) {
            let count = bytes.count
            var index = 0

            while index < count {
                let byte = bytes[index]

                switch state {
                case .malformed:
                    return

                case .expectRootObjectStart:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    guard byte == 0x7B else { // '{'
                        state = .malformed
                        return
                    }
                    stack.append(.object)
                    scope = .root
                    state = .objectKeyOrEnd
                    index += 1

                case .objectKeyOrEnd:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    if byte == 0x7D { // '}'
                        popObject()
                        index += 1
                    } else if byte == 0x22 { // '"'
                        beginString(target: keyCaptureTarget(), isObjectKey: true)
                        index += 1
                    } else {
                        state = .malformed
                        return
                    }

                case .objectKeyStart:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    guard byte == 0x22 else { // '"'
                        state = .malformed
                        return
                    }
                    beginString(target: keyCaptureTarget(), isObjectKey: true)
                    index += 1

                case .objectColon:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    guard byte == 0x3A else { // ':'
                        state = .malformed
                        return
                    }
                    state = .valueStart
                    index += 1

                case .arrayValueOrEnd:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    if byte == 0x5D { // ']'
                        popArray()
                        index += 1
                    } else {
                        state = .valueStart
                        // Re-process byte in valueStart.
                    }

                case .valueStart:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    let target = pendingTarget
                    pendingTarget = .none
                    resetFieldForValueStart(target)
                    beginValue(firstByte: byte, target: target)
                    index += 1

                case .inString:
                    if utf8Remaining == 0, pendingHighSurrogate == nil {
                        if captureTarget == .none {
                            // Fast path: skip plain ASCII runs in ignored multi-MB strings.
                            while index < count {
                                let b = bytes[index]
                                if b >= 0x20 && b < 0x80 && b != 0x22 && b != 0x5C {
                                    index += 1
                                } else {
                                    break
                                }
                            }
                            if index == count {
                                return
                            }
                        } else {
                            while index < count {
                                let b = bytes[index]
                                if b >= 0x20 && b < 0x80 && b != 0x22 && b != 0x5C {
                                    appendCaptureByte(b, limit: Self.maxCaptureBytes)
                                    index += 1
                                } else {
                                    break
                                }
                            }
                            if index == count {
                                return
                            }
                        }
                    }
                    processStringByte(bytes[index])
                    index += 1

                case .inEscape:
                    processEscapeByte(byte)
                    index += 1

                case .inUnicodeEscape:
                    processUnicodeDigit(byte, isLowSurrogate: false)
                    index += 1

                case .expectLowSurrogateBackslash:
                    guard byte == 0x5C else { // '\'
                        state = .malformed
                        return
                    }
                    state = .expectLowSurrogateU
                    index += 1

                case .expectLowSurrogateU:
                    guard byte == 0x75 else { // 'u'
                        state = .malformed
                        return
                    }
                    unicodeDigitsRead = 0
                    unicodeValue = 0
                    state = .inLowSurrogateEscape
                    index += 1

                case .inLowSurrogateEscape:
                    processUnicodeDigit(byte, isLowSurrogate: true)
                    index += 1

                case .inNumber:
                    if processNumberByte(byte) {
                        index += 1
                    } else {
                        // Delimiter byte terminates the number; re-process it in afterValue.
                        finishNumber()
                    }

                case .inLiteral:
                    let expected = literalBytes(for: literalKind)
                    let idx = Int(literalIndex)
                    guard idx < expected.count, byte == expected[idx] else {
                        state = .malformed
                        return
                    }
                    literalIndex += 1
                    index += 1
                    if Int(literalIndex) == expected.count {
                        finishLiteral()
                    }

                case .afterValue:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    guard let top = stack.last else {
                        state = .malformed
                        return
                    }
                    switch top {
                    case .object:
                        if byte == 0x2C { // ','
                            state = .objectKeyStart
                            index += 1
                        } else if byte == 0x7D { // '}'
                            popObject()
                            index += 1
                        } else {
                            state = .malformed
                            return
                        }
                    case .array:
                        if byte == 0x2C { // ','
                            state = .valueStart
                            index += 1
                        } else if byte == 0x5D { // ']'
                            popArray()
                            index += 1
                        } else {
                            state = .malformed
                            return
                        }
                    }

                case .afterRootObject:
                    if Self.isJSONWhitespace(byte) {
                        index += 1
                        continue
                    }
                    state = .malformed
                    return
                }
            }
        }

        mutating func finish() -> LineResult {
            switch state {
            case .afterRootObject:
                if eventType == .absent {
                    return .missingEventType
                }
                return .valid(ExtractedLine(
                    eventType: eventType,
                    phase: phase,
                    dataExecuted: dataExecuted,
                    dataStatus: dataStatus,
                    sawTotalsByOutcomeObject: sawTotalsByOutcomeObject,
                    totalsCommitted: totalsCommitted,
                    totalsDuplicateNotCopied: totalsDuplicateNotCopied
                ))
            case .expectRootObjectStart, .objectKeyOrEnd, .objectKeyStart, .objectColon,
                 .valueStart, .arrayValueOrEnd, .inString, .inEscape, .inUnicodeEscape,
                 .expectLowSurrogateBackslash, .expectLowSurrogateU, .inLowSurrogateEscape,
                 .inNumber, .inLiteral, .afterValue, .malformed:
                return .malformed
            }
        }

        private func keyCaptureTarget() -> CaptureTarget {
            if (stack.count == 1 && scope == .root)
                || (stack.count == 2 && scope == .dataObject)
                || (stack.count == 3 && scope == .totalsByOutcomeObject) {
                return .key
            }
            return .none
        }

        private mutating func beginString(target: CaptureTarget, isObjectKey: Bool) {
            captureTarget = target
            readingObjectKey = isObjectKey
            captureBytes.removeAll(keepingCapacity: true)
            captureOverflow = false
            utf8Remaining = 0
            pendingHighSurrogate = nil
            state = .inString
        }

        private mutating func resetFieldForValueStart(_ target: PendingFieldTarget) {
            switch target {
            case .none:
                break
            case .eventType:
                eventType = .absent
            case .phase:
                phase = .other
            case .data:
                dataExecuted = .absent
                dataStatus = .absent
                sawTotalsByOutcomeObject = false
                totalsCommitted = nil
                totalsDuplicateNotCopied = nil
            case .dataExecuted:
                dataExecuted = .absent
            case .dataStatus:
                dataStatus = .absent
            case .totalsByOutcome:
                sawTotalsByOutcomeObject = false
                totalsCommitted = nil
                totalsDuplicateNotCopied = nil
            case .totalsCommitted:
                totalsCommitted = nil
            case .totalsDuplicateNotCopied:
                totalsDuplicateNotCopied = nil
            }
        }

        private mutating func beginValue(firstByte byte: UInt8, target: PendingFieldTarget) {
            switch byte {
            case 0x7B: // '{'
                guard stack.count < Self.maxNestingDepth else {
                    state = .malformed
                    return
                }
                stack.append(.object)
                if target == .data && stack.count == 2 && scope == .root {
                    scope = .dataObject
                } else if target == .totalsByOutcome && stack.count == 3 && scope == .dataObject {
                    sawTotalsByOutcomeObject = true
                    scope = .totalsByOutcomeObject
                }
                state = .objectKeyOrEnd

            case 0x5B: // '['
                guard stack.count < Self.maxNestingDepth else {
                    state = .malformed
                    return
                }
                stack.append(.array)
                state = .arrayValueOrEnd

            case 0x22: // '"'
                let strTarget: CaptureTarget
                switch target {
                case .eventType: strTarget = .eventType
                case .phase: strTarget = .phase
                case .dataStatus: strTarget = .dataStatus
                case .none, .data, .dataExecuted, .totalsByOutcome, .totalsCommitted, .totalsDuplicateNotCopied:
                    strTarget = .none
                }
                beginString(target: strTarget, isObjectKey: false)

            case 0x74: // 't'
                literalKind = .trueLiteral
                literalIndex = 1
                captureTarget = .none
                if target == .dataExecuted {
                    pendingTarget = .dataExecuted
                }
                state = .inLiteral

            case 0x66: // 'f'
                literalKind = .falseLiteral
                literalIndex = 1
                captureTarget = .none
                if target == .dataExecuted {
                    pendingTarget = .dataExecuted
                }
                state = .inLiteral

            case 0x6E: // 'n'
                literalKind = .nullLiteral
                literalIndex = 1
                captureTarget = .none
                state = .inLiteral

            case 0x2D: // '-'
                beginNumber(firstByte: byte, phase: .afterMinus, target: target)

            case 0x30: // '0'
                beginNumber(firstByte: byte, phase: .zero, target: target)

            case 0x31...0x39: // '1'...'9'
                beginNumber(firstByte: byte, phase: .integerDigits, target: target)

            default:
                state = .malformed
            }
        }

        private mutating func beginNumber(firstByte byte: UInt8, phase: NumberPhase, target: PendingFieldTarget) {
            numberPhase = phase
            captureBytes.removeAll(keepingCapacity: true)
            captureOverflow = false
            switch target {
            case .totalsCommitted:
                captureTarget = .totalsCommitted
                appendCaptureByte(byte, limit: Self.maxNumberCaptureBytes)
            case .totalsDuplicateNotCopied:
                captureTarget = .totalsDuplicateNotCopied
                appendCaptureByte(byte, limit: Self.maxNumberCaptureBytes)
            case .none, .eventType, .phase, .data, .dataExecuted, .dataStatus, .totalsByOutcome:
                captureTarget = .none
            }
            state = .inNumber
        }

        private mutating func popObject() {
            stack.removeLast()
            if stack.isEmpty {
                state = .afterRootObject
                return
            }
            if stack.count == 2 && scope == .totalsByOutcomeObject {
                scope = .dataObject
            } else if stack.count == 1 && scope == .dataObject {
                scope = .root
            }
            state = .afterValue
        }

        private mutating func popArray() {
            stack.removeLast()
            state = stack.isEmpty ? .malformed : .afterValue
        }

        private mutating func processStringByte(_ byte: UInt8) {
            if utf8Remaining > 0 {
                guard byte >= utf8MinFirstContinuation && byte <= utf8MaxFirstContinuation else {
                    state = .malformed
                    return
                }
                utf8MinFirstContinuation = 0x80
                utf8MaxFirstContinuation = 0xBF
                utf8Remaining -= 1
                if captureTarget != .none {
                    appendCaptureByte(byte, limit: Self.maxCaptureBytes)
                }
                return
            }

            if byte < 0x20 {
                state = .malformed
                return
            }

            if byte == 0x22 { // '"'
                finishString()
                return
            }

            if byte == 0x5C { // '\'
                state = .inEscape
                return
            }

            if byte < 0x80 {
                if captureTarget != .none {
                    appendCaptureByte(byte, limit: Self.maxCaptureBytes)
                }
                return
            }

            // RFC 3629 UTF-8 lead byte validation.
            switch byte {
            case 0xC2...0xDF:
                utf8Remaining = 1
                utf8MinFirstContinuation = 0x80
                utf8MaxFirstContinuation = 0xBF
            case 0xE0:
                utf8Remaining = 2
                utf8MinFirstContinuation = 0xA0
                utf8MaxFirstContinuation = 0xBF
            case 0xE1...0xEC, 0xEE...0xEF:
                utf8Remaining = 2
                utf8MinFirstContinuation = 0x80
                utf8MaxFirstContinuation = 0xBF
            case 0xED:
                utf8Remaining = 2
                utf8MinFirstContinuation = 0x80
                utf8MaxFirstContinuation = 0x9F
            case 0xF0:
                utf8Remaining = 3
                utf8MinFirstContinuation = 0x90
                utf8MaxFirstContinuation = 0xBF
            case 0xF1...0xF3:
                utf8Remaining = 3
                utf8MinFirstContinuation = 0x80
                utf8MaxFirstContinuation = 0xBF
            case 0xF4:
                utf8Remaining = 3
                utf8MinFirstContinuation = 0x80
                utf8MaxFirstContinuation = 0x8F
            default:
                state = .malformed
                return
            }

            if captureTarget != .none {
                appendCaptureByte(byte, limit: Self.maxCaptureBytes)
            }
        }

        private mutating func processEscapeByte(_ byte: UInt8) {
            let decoded: UInt8
            switch byte {
            case 0x22: decoded = 0x22 // \"
            case 0x5C: decoded = 0x5C // \\
            case 0x2F: decoded = 0x2F // \/
            case 0x62: decoded = 0x08 // \b
            case 0x66: decoded = 0x0C // \f
            case 0x6E: decoded = 0x0A // \n
            case 0x72: decoded = 0x0D // \r
            case 0x74: decoded = 0x09 // \t
            case 0x75: // \u
                unicodeDigitsRead = 0
                unicodeValue = 0
                state = .inUnicodeEscape
                return
            default:
                state = .malformed
                return
            }
            if captureTarget != .none {
                appendCaptureByte(decoded, limit: Self.maxCaptureBytes)
            }
            state = .inString
        }

        private mutating func processUnicodeDigit(_ byte: UInt8, isLowSurrogate: Bool) {
            guard let nibble = Self.hexValue(byte) else {
                state = .malformed
                return
            }
            unicodeValue = (unicodeValue << 4) | UInt16(nibble)
            unicodeDigitsRead += 1

            guard unicodeDigitsRead == 4 else {
                return
            }

            if isLowSurrogate {
                guard let high = pendingHighSurrogate,
                      unicodeValue >= 0xDC00 && unicodeValue <= 0xDFFF else {
                    state = .malformed
                    return
                }
                pendingHighSurrogate = nil
                let scalarValue = 0x10000 + ((UInt32(high - 0xD800) << 10) | UInt32(unicodeValue - 0xDC00))
                if captureTarget != .none, let scalar = UnicodeScalar(scalarValue) {
                    appendCaptureScalar(scalar)
                }
                state = .inString
                return
            }

            if unicodeValue >= 0xD800 && unicodeValue <= 0xDBFF {
                pendingHighSurrogate = unicodeValue
                state = .expectLowSurrogateBackslash
                return
            }

            if unicodeValue >= 0xDC00 && unicodeValue <= 0xDFFF {
                state = .malformed
                return
            }

            if captureTarget != .none, let scalar = UnicodeScalar(UInt32(unicodeValue)) {
                appendCaptureScalar(scalar)
            }
            state = .inString
        }

        private mutating func finishString() {
            let target = captureTarget
            captureTarget = .none

            if readingObjectKey {
                readingObjectKey = false
                pendingTarget = (target == .key) ? resolvePendingTarget() : .none
                state = .objectColon
                return
            }

            switch target {
            case .key:
                pendingTarget = resolvePendingTarget()
                state = .objectColon
                return
            case .eventType:
                if captureOverflow {
                    eventType = .other
                } else if captureBytes == Self.valueFileCommitStarted {
                    eventType = .fileCommitStarted
                } else if captureBytes == Self.valueFileCommitted {
                    eventType = .fileCommitted
                } else if captureBytes == Self.valueSummary {
                    eventType = .summary
                } else if captureBytes == Self.valueSessionFinished {
                    eventType = .sessionFinished
                } else {
                    eventType = .other
                }
            case .phase:
                if !captureOverflow && captureBytes == Self.valueCommit {
                    phase = .commit
                } else {
                    phase = .other
                }
            case .dataStatus:
                if !captureOverflow && captureBytes == Self.valueCompleted {
                    dataStatus = .completed
                } else {
                    dataStatus = .other
                }
            case .none, .totalsCommitted, .totalsDuplicateNotCopied:
                break
            }

            state = .afterValue
        }

        private func resolvePendingTarget() -> PendingFieldTarget {
            guard !captureOverflow else {
                return .none
            }

            if stack.count == 1 && scope == .root {
                if captureBytes == Self.keyEventType { return .eventType }
                if captureBytes == Self.keyPhase { return .phase }
                if captureBytes == Self.keyData { return .data }
            } else if stack.count == 2 && scope == .dataObject {
                if captureBytes == Self.keyExecuted { return .dataExecuted }
                if captureBytes == Self.keyStatus { return .dataStatus }
                if captureBytes == Self.keyTotalsByOutcome { return .totalsByOutcome }
            } else if stack.count == 3 && scope == .totalsByOutcomeObject {
                if captureBytes == Self.keyCommitted { return .totalsCommitted }
                if captureBytes == Self.keyDuplicateNotCopied { return .totalsDuplicateNotCopied }
            }

            return .none
        }

        /// Returns `true` if `byte` was consumed as part of the number, or `false` if it terminates the number.
        private mutating func processNumberByte(_ byte: UInt8) -> Bool {
            switch numberPhase {
            case .start:
                state = .malformed
                return true
            case .afterMinus:
                if byte == 0x30 {
                    numberPhase = .zero
                } else if byte >= 0x31 && byte <= 0x39 {
                    numberPhase = .integerDigits
                } else {
                    state = .malformed
                    return true
                }
            case .zero:
                if byte == 0x2E { // '.'
                    numberPhase = .afterDot
                } else if byte == 0x65 || byte == 0x45 { // 'e' / 'E'
                    numberPhase = .afterExponent
                } else if byte >= 0x30 && byte <= 0x39 {
                    // Leading zeros are invalid in RFC 8259.
                    state = .malformed
                    return true
                } else {
                    return false
                }
            case .integerDigits:
                if byte >= 0x30 && byte <= 0x39 {
                    // stay
                } else if byte == 0x2E {
                    numberPhase = .afterDot
                } else if byte == 0x65 || byte == 0x45 {
                    numberPhase = .afterExponent
                } else {
                    return false
                }
            case .afterDot:
                if byte >= 0x30 && byte <= 0x39 {
                    numberPhase = .fractionDigits
                } else {
                    state = .malformed
                    return true
                }
            case .fractionDigits:
                if byte >= 0x30 && byte <= 0x39 {
                    // stay
                } else if byte == 0x65 || byte == 0x45 {
                    numberPhase = .afterExponent
                } else {
                    return false
                }
            case .afterExponent:
                if byte == 0x2B || byte == 0x2D { // '+' / '-'
                    numberPhase = .afterExponentSign
                } else if byte >= 0x30 && byte <= 0x39 {
                    numberPhase = .exponentDigits
                } else {
                    state = .malformed
                    return true
                }
            case .afterExponentSign:
                if byte >= 0x30 && byte <= 0x39 {
                    numberPhase = .exponentDigits
                } else {
                    state = .malformed
                    return true
                }
            case .exponentDigits:
                if byte >= 0x30 && byte <= 0x39 {
                    // stay
                } else {
                    return false
                }
            }

            if captureTarget != .none {
                appendCaptureByte(byte, limit: Self.maxNumberCaptureBytes)
            }
            return true
        }

        private mutating func finishNumber() {
            switch numberPhase {
            case .zero, .integerDigits, .fractionDigits, .exponentDigits:
                break
            case .start, .afterMinus, .afterDot, .afterExponent, .afterExponentSign:
                state = .malformed
                return
            }

            let target = captureTarget
            captureTarget = .none

            if !captureOverflow, target == .totalsCommitted || target == .totalsDuplicateNotCopied {
                let parsed = Self.parseStrictInt(captureBytes)
                if target == .totalsCommitted {
                    totalsCommitted = parsed
                } else {
                    totalsDuplicateNotCopied = parsed
                }
            }

            state = .afterValue
        }

        private mutating func finishLiteral() {
            let target = pendingTarget
            pendingTarget = .none

            if target == .dataExecuted {
                switch literalKind {
                case .trueLiteral:
                    dataExecuted = .trueValue
                case .falseLiteral:
                    dataExecuted = .falseValue
                case .nullLiteral:
                    dataExecuted = .absent
                }
            }

            state = .afterValue
        }

        private mutating func appendCaptureByte(_ byte: UInt8, limit: Int) {
            if captureOverflow {
                return
            }
            if captureBytes.count < limit {
                captureBytes.append(byte)
            } else {
                captureOverflow = true
            }
        }

        private mutating func appendCaptureScalar(_ scalar: UnicodeScalar) {
            for utf8Byte in scalar.utf8 {
                appendCaptureByte(utf8Byte, limit: Self.maxCaptureBytes)
            }
        }

        private func literalBytes(for kind: LiteralKind) -> [UInt8] {
            switch kind {
            case .trueLiteral: return Self.trueBytes
            case .falseLiteral: return Self.falseBytes
            case .nullLiteral: return Self.nullBytes
            }
        }

        private static func parseStrictInt(_ bytes: [UInt8]) -> Int? {
            guard let string = String(bytes: bytes, encoding: .ascii) else {
                return nil
            }
            if let exact = Int(string) {
                return exact
            }
            // Match NSNumber.intValue for fractional or scientific-notation JSON numbers without trapping.
            if let doubleValue = Double(string),
               doubleValue.isFinite,
               doubleValue >= -0x1p63,
               doubleValue < 0x1p63 {
                return Int(doubleValue)
            }
            return nil
        }

        private static func isJSONWhitespace(_ byte: UInt8) -> Bool {
            byte == 0x20 || byte == 0x09 || byte == 0x0D
        }

        private static func hexValue(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39: return byte - 0x30
            case 0x41...0x46: return byte - 0x41 + 10
            case 0x61...0x66: return byte - 0x61 + 10
            default: return nil
            }
        }
    }
}
