import Foundation

enum LauncherPhase: String, Equatable {
    case idle
    case scan
    case plan
    case copy
    case verify
    case commit
    case finalize
    case finished

    var displayName: String {
        switch self {
        case .idle:
            return "Idle"
        case .scan:
            return "Scan"
        case .plan:
            return "Plan"
        case .copy:
            return "Copy"
        case .verify:
            return "Verify"
        case .commit:
            return "Commit"
        case .finalize:
            return "Finalize"
        case .finished:
            return "Finished"
        }
    }

    static func fromReceiptPhase(_ value: String) -> LauncherPhase? {
        switch value {
        case "scan":
            return .scan
        case "plan":
            return .plan
        case "copy":
            return .copy
        case "verify":
            return .verify
        case "commit":
            return .commit
        case "finalize":
            return .finalize
        default:
            return nil
        }
    }
}

enum LauncherRunResult: Equatable {
    case success(idempotentRerun: Bool)
    case failure
}

struct ReceiptErrorItem: Equatable {
    let eventIndex: Int
    let phase: LauncherPhase?
    let message: String
    let paths: [String]
}

struct LauncherCompletionStat: Identifiable, Equatable {
    let title: String
    let value: String

    var id: String { title }
}

struct LauncherCompletionWarningEntry: Identifiable, Equatable {
    let path: String
    let message: String
    var id: String { path }
}
