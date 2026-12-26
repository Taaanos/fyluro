import Foundation
import FyluroCore
import SwiftUI

struct EditableSegmentToken: Equatable, Identifiable, Sendable {
    let id: UUID
    var precedingSeparator: FolderTemplateSeparator
    var token: FolderTemplateToken

    init(
        id: UUID = UUID(),
        precedingSeparator: FolderTemplateSeparator = .hyphen,
        token: FolderTemplateToken
    ) {
        self.id = id
        self.precedingSeparator = precedingSeparator
        self.token = token
    }
}

struct EditablePathSegment: Equatable, Identifiable, Sendable {
    let id: UUID
    var tokens: [EditableSegmentToken]

    init(id: UUID = UUID(), tokens: [EditableSegmentToken] = []) {
        self.id = id
        self.tokens = tokens
    }
}

enum EditablePathTemplateConverter {
    static func segments(from template: FolderTemplate) -> [EditablePathSegment] {
        template.segments.map { segment in
            var editableTokens: [EditableSegmentToken] = [
                EditableSegmentToken(precedingSeparator: .hyphen, token: segment.firstToken),
            ]
            for continuation in segment.continuations {
                editableTokens.append(EditableSegmentToken(
                    precedingSeparator: continuation.separator,
                    token: continuation.token
                ))
            }
            return EditablePathSegment(tokens: editableTokens)
        }
    }

    static func validate(_ editableSegments: [EditablePathSegment]) -> Result<FolderTemplate, FolderTemplateValidationError> {
        guard (FolderTemplate.minSegments...FolderTemplate.maxSegments).contains(editableSegments.count) else {
            return .failure(.invalidSegmentCount(editableSegments.count))
        }

        var builtSegments: [FolderTemplateSegment] = []
        builtSegments.reserveCapacity(editableSegments.count)

        for (index, segment) in editableSegments.enumerated() {
            guard let first = segment.tokens.first else {
                return .failure(.invalidTokenCountInSegment(segmentIndex: index, count: 0))
            }
            guard segment.tokens.count <= FolderTemplate.maxTokensPerSegment else {
                return .failure(.invalidTokenCountInSegment(segmentIndex: index, count: segment.tokens.count))
            }
            let continuations = segment.tokens.dropFirst().map { item in
                FolderTemplateSegment.Continuation(separator: item.precedingSeparator, token: item.token)
            }
            builtSegments.append(FolderTemplateSegment(firstToken: first.token, continuations: continuations))
        }

        do {
            let template = try FolderTemplate(segments: builtSegments)
            return .success(template)
        } catch let validationError as FolderTemplateValidationError {
            return .failure(validationError)
        } catch {
            return .failure(.invalidSyntax(error.localizedDescription))
        }
    }
}

@MainActor
final class LauncherPathSchemeSettingsStore: ObservableObject {
    @Published private(set) var appliedConfiguration: LauncherPathSchemeConfiguration
    @Published var draftSegments: [EditablePathSegment]
    @Published var selectedSegmentIndex: Int
    @Published var defaultSeparator: FolderTemplateSeparator = .hyphen

    private let pathSchemeRemembering: LauncherPathSchemeRemembering

    init(pathSchemeRemembering: LauncherPathSchemeRemembering = LauncherPathSchemeMemory()) {
        self.pathSchemeRemembering = pathSchemeRemembering
        let loaded = pathSchemeRemembering.loadAppliedPathScheme()
        let initialSegments = EditablePathTemplateConverter.segments(from: loaded.template)
        self.appliedConfiguration = loaded
        self.draftSegments = initialSegments
        self.selectedSegmentIndex = max(0, initialSegments.count - 1)
    }

    var draftConfiguration: LauncherPathSchemeConfiguration {
        get {
            validatedDraftTemplate.map(LauncherPathSchemeConfiguration.init(template:)) ?? appliedConfiguration
        }
        set {
            loadDraft(template: newValue.template)
        }
    }

    var draftValidationResult: Result<FolderTemplate, FolderTemplateValidationError> {
        EditablePathTemplateConverter.validate(draftSegments)
    }

    var validatedDraftTemplate: FolderTemplate? {
        if case let .success(template) = draftValidationResult {
            return template
        }
        return nil
    }

    var draftValidationErrorMessage: String? {
        if case let .failure(error) = draftValidationResult {
            return error.errorDescription
        }
        return nil
    }

    var hasPendingChanges: Bool {
        guard let draftTemplate = validatedDraftTemplate else {
            return false
        }
        return draftTemplate != appliedConfiguration.template
    }

    var canApplyDraft: Bool {
        hasPendingChanges
    }

    var pendingWarningMessages: [String] {
        guard let draftTemplate = validatedDraftTemplate,
              draftTemplate != appliedConfiguration.template else {
            return []
        }

        var messages: [String] = [
            "Changing the folder template often can mix older and newer folder structures.",
        ]
        if appliedConfiguration.template.usesCameraModel && !draftTemplate.usesCameraModel {
            messages.append("Turning off camera grouping may add numbered suffixes (-1, -2, …) when file names match.")
        }
        return messages
    }

    var shouldShowPendingWarnings: Bool {
        !pendingWarningMessages.isEmpty
    }

    var draftPreviewTreeRows: [LauncherPathPreviewTreeRow] {
        let previewTemplate = validatedDraftTemplate ?? appliedConfiguration.template
        return LauncherPathPreviewTreeBuilder.buildTreeRows(for: previewTemplate)
    }

    func loadDraft(template: FolderTemplate) {
        let segments = EditablePathTemplateConverter.segments(from: template)
        draftSegments = segments
        selectedSegmentIndex = max(0, segments.count - 1)
    }

    func appendToken(_ token: FolderTemplateToken) {
        ensureActiveSegment()
        guard draftSegments.indices.contains(selectedSegmentIndex) else {
            return
        }
        draftSegments[selectedSegmentIndex].tokens.append(
            EditableSegmentToken(precedingSeparator: defaultSeparator, token: token)
        )
    }

    func appendQuickYearMonth() {
        ensureActiveSegment()
        guard draftSegments.indices.contains(selectedSegmentIndex) else {
            return
        }
        draftSegments[selectedSegmentIndex].tokens.append(
            EditableSegmentToken(precedingSeparator: defaultSeparator, token: .year)
        )
        draftSegments[selectedSegmentIndex].tokens.append(
            EditableSegmentToken(precedingSeparator: .hyphen, token: .month)
        )
    }

    func appendQuickYearMonthDay() {
        ensureActiveSegment()
        guard draftSegments.indices.contains(selectedSegmentIndex) else {
            return
        }
        draftSegments[selectedSegmentIndex].tokens.append(
            EditableSegmentToken(precedingSeparator: defaultSeparator, token: .year)
        )
        draftSegments[selectedSegmentIndex].tokens.append(
            EditableSegmentToken(precedingSeparator: .hyphen, token: .month)
        )
        draftSegments[selectedSegmentIndex].tokens.append(
            EditableSegmentToken(precedingSeparator: .hyphen, token: .day)
        )
    }

    func addSegment() {
        guard draftSegments.count < FolderTemplate.maxSegments else {
            return
        }
        draftSegments.append(EditablePathSegment())
        selectedSegmentIndex = draftSegments.count - 1
    }

    func removeSegment(at index: Int) {
        guard draftSegments.indices.contains(index) else {
            return
        }
        if draftSegments.count == 1 {
            draftSegments[0].tokens.removeAll()
            selectedSegmentIndex = 0
            return
        }
        draftSegments.remove(at: index)
        selectedSegmentIndex = min(max(0, selectedSegmentIndex), draftSegments.count - 1)
    }

    func removeToken(at tokenIndex: Int, inSegmentAt segmentIndex: Int) {
        guard draftSegments.indices.contains(segmentIndex),
              draftSegments[segmentIndex].tokens.indices.contains(tokenIndex) else {
            return
        }
        draftSegments[segmentIndex].tokens.remove(at: tokenIndex)
        if draftSegments[segmentIndex].tokens.isEmpty && draftSegments.count > 1 {
            draftSegments.remove(at: segmentIndex)
            selectedSegmentIndex = min(max(0, selectedSegmentIndex), draftSegments.count - 1)
        }
    }

    func toggleSeparator(forTokenAt tokenIndex: Int, inSegmentAt segmentIndex: Int) {
        guard draftSegments.indices.contains(segmentIndex),
              draftSegments[segmentIndex].tokens.indices.contains(tokenIndex),
              tokenIndex > 0 else {
            return
        }
        let current = draftSegments[segmentIndex].tokens[tokenIndex].precedingSeparator
        draftSegments[segmentIndex].tokens[tokenIndex].precedingSeparator = (current == .hyphen) ? .underscore : .hyphen
    }

    func applyTemplate(_ template: FolderTemplate) {
        loadDraft(template: template)
        applyDraft()
    }

    func applyDraft() {
        guard let validTemplate = validatedDraftTemplate else {
            return
        }
        let updated = LauncherPathSchemeConfiguration(template: validTemplate)
        appliedConfiguration = updated
        pathSchemeRemembering.saveAppliedPathScheme(updated)
    }

    func resetDraftToDefault() {
        loadDraft(template: LauncherPathSchemeConfiguration.default.template)
    }

    private func ensureActiveSegment() {
        if draftSegments.isEmpty {
            draftSegments = [EditablePathSegment()]
            selectedSegmentIndex = 0
        } else if !draftSegments.indices.contains(selectedSegmentIndex) {
            selectedSegmentIndex = draftSegments.count - 1
        }
    }
}
