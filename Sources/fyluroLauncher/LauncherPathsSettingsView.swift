import AppKit
import FyluroCore
import SwiftUI
import UniformTypeIdentifiers

struct LauncherPathsSettingsView: View {
    @ObservedObject var pathSchemeSettingsStore: LauncherPathSchemeSettingsStore
    @ObservedObject var pathTemplatesStore: LauncherPathTemplatesStore

    @State private var newTemplateName = ""
    @State private var editingCustomTemplateID: UUID?
    @State private var renamingTemplateID: UUID?
    @State private var renameDraftText = ""
    @State private var transferStatusNotice: String?

    @MainActor
    init(
        pathSchemeSettingsStore: LauncherPathSchemeSettingsStore,
        pathTemplatesStore: LauncherPathTemplatesStore
    ) {
        self.pathSchemeSettingsStore = pathSchemeSettingsStore
        self.pathTemplatesStore = pathTemplatesStore
        let initialTemplate = pathSchemeSettingsStore.validatedDraftTemplate
        let matchedID = initialTemplate.flatMap { draft in
            pathTemplatesStore.customTemplates.first(where: { $0.parsedTemplate == draft })?.id
        }
        _editingCustomTemplateID = State(initialValue: matchedID)
    }

    var body: some View {
        Form {
            if pathTemplatesStore.loadWarning != nil
                || pathTemplatesStore.recoveryNotice != nil
                || pathTemplatesStore.saveError != nil
                || transferStatusNotice != nil {
                Section {
                    if let warning = pathTemplatesStore.loadWarning {
                        NoticeBanner(tone: .attention, text: warning, emphasizedText: true)
                    }
                    if let notice = pathTemplatesStore.recoveryNotice {
                        NoticeBanner(tone: .info, text: notice, emphasizedText: true)
                    }
                    if let error = pathTemplatesStore.saveError {
                        NoticeBanner(tone: .error, text: error, emphasizedText: true)
                    }
                    if let transferStatusNotice {
                        NoticeBanner(tone: .info, text: transferStatusNotice, emphasizedText: true)
                    }
                }
            }

            presetsSection
            folderTemplateSection
            previewSection

            if !pathSchemeSettingsStore.pendingWarningMessages.isEmpty {
                Section {
                    NoticeBanner(
                        tone: .attention,
                        text: pathSchemeSettingsStore.pendingWarningMessages.joined(separator: "\n"),
                        emphasizedText: true
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actionBar
        }
        .frame(width: LauncherSettingsWindowMetrics.width, height: paneHeight)
    }

    private var paneHeight: CGFloat {
        var height: CGFloat = 620
        if pathTemplatesStore.loadWarning != nil
            || pathTemplatesStore.recoveryNotice != nil
            || pathTemplatesStore.saveError != nil
            || transferStatusNotice != nil {
            height += 60
        }
        if !pathTemplatesStore.customTemplates.isEmpty {
            height += CGFloat(min(pathTemplatesStore.customTemplates.count, 4)) * 30
        }
        if canUpdateEditingCustomTemplate {
            height += 32
        }
        if pathSchemeSettingsStore.draftValidationErrorMessage != nil {
            height += 54
        }
        if !pathSchemeSettingsStore.pendingWarningMessages.isEmpty {
            height += 76
        }
        return min(height, LauncherSettingsWindowMetrics.maxPaneHeight)
    }

    private var presetsSection: some View {
        Section("Presets") {
            Picker("Preset", selection: presetSelectionBinding) {
                if !pathTemplatesStore.pinnedCustomTemplates.isEmpty {
                    Section("Pinned") {
                        ForEach(pathTemplatesStore.pinnedCustomTemplates) { entry in
                            Text(entry.name)
                                .tag(PresetSelection.custom(entry.id))
                        }
                    }
                }

                Section("Standard (v1)") {
                    ForEach(BuiltInPathPreset.standardV1Presets) { preset in
                        Text(preset.name)
                            .tag(PresetSelection.builtIn(preset.id))
                    }
                }

                Section("Day & Flat") {
                    ForEach(BuiltInPathPreset.dayAndFlatPresets) { preset in
                        Text(preset.name)
                            .tag(PresetSelection.builtIn(preset.id))
                    }
                }

                if !pathTemplatesStore.unpinnedCustomTemplates.isEmpty {
                    Section("Custom") {
                        ForEach(pathTemplatesStore.unpinnedCustomTemplates) { entry in
                            Text(entry.name)
                                .tag(PresetSelection.custom(entry.id))
                        }
                    }
                }

                if currentPresetSelection == .unsavedCustom {
                    Text("Custom (Unsaved)")
                        .tag(PresetSelection.unsavedCustom)
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel("Preset template")
            .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsPresetPicker)

            HStack(spacing: 8) {
                Button("Duplicate") {
                    duplicateCurrentTemplate()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(pathSchemeSettingsStore.validatedDraftTemplate == nil)
                .accessibilityLabel("Duplicate current template as custom preset")
                .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsDuplicate)

                Spacer()

                Button("Import…") {
                    importTemplatesFromPanel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Import path templates from JSON file")
                .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsImport)

                Button("Export…") {
                    exportTemplatesWithPanel()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(pathTemplatesStore.customTemplates.isEmpty)
                .accessibilityLabel("Export custom path templates to JSON file")
                .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsExport)
            }

            if let active = activeEditingCustomTemplate, canUpdateEditingCustomTemplate {
                HStack(spacing: 8) {
                    Text("Editing \"\(active.name)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Button("Save Changes") {
                        updateActiveCustomTemplate(active)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("Save changes to \(active.name)")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsUpdateCustom)
                }
            }

            saveCustomTemplateRow

            if !pathTemplatesStore.customTemplates.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(pathTemplatesStore.customTemplates) { entry in
                        customTemplateRow(entry)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private var saveCustomTemplateRow: some View {
        HStack(spacing: 8) {
            TextField("Save template as…", text: $newTemplateName)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("New custom template name")
                .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsCustomName)

            Button("Save") {
                saveCurrentAsCustomTemplate()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(
                pathSchemeSettingsStore.validatedDraftTemplate == nil
                    || newTemplateName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
            .accessibilityLabel("Save current template as custom preset")
            .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsSaveCustom)
        }
    }

    private func customTemplateRow(_ entry: SavedPathTemplate) -> some View {
        HStack(spacing: 8) {
            Button {
                pathTemplatesStore.togglePinned(id: entry.id)
            } label: {
                Image(systemName: entry.pinned ? "pin.fill" : "pin")
                    .foregroundStyle(entry.pinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(entry.pinned ? "Unpin \(entry.name)" : "Pin \(entry.name)")

            if renamingTemplateID == entry.id {
                TextField("Template name", text: $renameDraftText)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Rename \(entry.name)")
                    .onSubmit {
                        pathTemplatesStore.renameTemplate(id: entry.id, name: renameDraftText)
                        renamingTemplateID = nil
                    }
                Button("Done") {
                    pathTemplatesStore.renameTemplate(id: entry.id, name: renameDraftText)
                    renamingTemplateID = nil
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityLabel("Finish renaming \(entry.name)")
            } else {
                Button {
                    if let parsed = entry.parsedTemplate {
                        pathSchemeSettingsStore.loadDraft(template: parsed)
                        editingCustomTemplateID = entry.id
                        transferStatusNotice = nil
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.name)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(entry.template)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Load custom template \(entry.name)")

                Button {
                    renameDraftText = entry.name
                    renamingTemplateID = entry.id
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Rename \(entry.name)")
            }

            Button(role: .destructive) {
                if editingCustomTemplateID == entry.id {
                    editingCustomTemplateID = nil
                }
                pathTemplatesStore.deleteTemplate(id: entry.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Delete \(entry.name)")
        }
    }

    private var folderTemplateSection: some View {
        Section {
            structuredTokenBar

            if let errorMessage = pathSchemeSettingsStore.draftValidationErrorMessage {
                NoticeBanner(tone: .error, text: errorMessage, emphasizedText: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Tokens")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    HStack(spacing: 6) {
                        Text("Separator")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Picker("Separator", selection: $pathSchemeSettingsStore.defaultSeparator) {
                            Text("-").tag(FolderTemplateSeparator.hyphen)
                            Text("_").tag(FolderTemplateSeparator.underscore)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 68)
                        .accessibilityLabel("Default token separator")
                        .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsSeparatorPicker)
                    }
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(FolderTemplateToken.allCases, id: \.self) { token in
                        Button {
                            pathSchemeSettingsStore.appendToken(token)
                        } label: {
                            Text(token.displayName)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Insert \(token.displayName) token")
                        .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsToken(token))
                    }
                }

                HStack(spacing: 6) {
                    Text("Quick insert")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button("YYYY-MM") {
                        pathSchemeSettingsStore.appendQuickYearMonth()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityLabel("Insert year and month tokens")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsQuickYearMonth)

                    Button("YYYY-MM-DD") {
                        pathSchemeSettingsStore.appendQuickYearMonthDay()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .accessibilityLabel("Insert year, month, and day tokens")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsQuickYearMonthDay)

                    Spacer()

                    Button("+ Segment") {
                        pathSchemeSettingsStore.addSegment()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(pathSchemeSettingsStore.draftSegments.count >= FolderTemplate.maxSegments)
                    .accessibilityLabel("Add folder segment")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsAddSegment)
                }
            }
        } header: {
            Text("Folder Template")
        } footer: {
            SettingsFootnote("Select a folder segment above, then add tokens. Every template needs at least one date token. RAW/Non-RAW applies to photos only and collapses on videos and audio.")
        }
    }

    private var structuredTokenBar: some View {
        TemplateSegmentFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(pathSchemeSettingsStore.draftSegments.enumerated()), id: \.element.id) { segmentIndex, segment in
                HStack(spacing: 6) {
                    if segmentIndex > 0 {
                        Text("/")
                            .font(.system(.body, design: .monospaced).weight(.semibold))
                            .foregroundStyle(.secondary)
                    }

                    segmentPill(segment, index: segmentIndex)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func segmentPill(_ segment: EditablePathSegment, index: Int) -> some View {
        let selected = pathSchemeSettingsStore.selectedSegmentIndex == index
        return TemplateSegmentFlowLayout(horizontalSpacing: 4, verticalSpacing: 4) {
            if segment.tokens.isEmpty {
                Button("Empty") {
                    pathSchemeSettingsStore.selectedSegmentIndex = index
                }
                .buttonStyle(.plain)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .accessibilityLabel("Select empty folder segment \(index + 1)")
            } else {
                ForEach(Array(segment.tokens.enumerated()), id: \.element.id) { tokenIndex, item in
                    if tokenIndex > 0 {
                        Button(item.precedingSeparator.rawValue) {
                            pathSchemeSettingsStore.toggleSeparator(
                                forTokenAt: tokenIndex,
                                inSegmentAt: index
                            )
                        }
                        .buttonStyle(.plain)
                        .font(.caption.monospaced().weight(.bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                        .accessibilityLabel("Toggle separator before \(item.token.displayName)")
                    }

                    HStack(spacing: 3) {
                        Button(item.token.displayName) {
                            pathSchemeSettingsStore.selectedSegmentIndex = index
                        }
                        .buttonStyle(.plain)
                        .font(.caption.weight(.medium))
                        .accessibilityLabel("Select segment \(index + 1) containing \(item.token.displayName)")

                        Button {
                            pathSchemeSettingsStore.removeToken(at: tokenIndex, inSegmentAt: index)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Remove \(item.token.displayName) from segment \(index + 1)")
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(selected ? 0.2 : 0.12), in: Capsule())
                }
            }

            if pathSchemeSettingsStore.draftSegments.count > 1 && segment.tokens.isEmpty {
                Button {
                    pathSchemeSettingsStore.removeSegment(at: index)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove folder segment \(index + 1)")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 1.5 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            pathSchemeSettingsStore.selectedSegmentIndex = index
        }
        .contextMenu {
            if pathSchemeSettingsStore.draftSegments.count > 1 {
                Button("Remove Segment", role: .destructive) {
                    pathSchemeSettingsStore.removeSegment(at: index)
                }
            }
        }
    }

    private var previewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(pathSchemeSettingsStore.draftPreviewTreeRows) { row in
                    previewTreeRow(row)
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text("Preview")
        } footer: {
            SettingsFootnote("Sample paths rendered by Fyluro's path planner (RAW, JPEG, video with sidecar, audio, and undated photo). Click Apply to use this template for the next import.")
        }
    }

    private func previewTreeRow(_ row: LauncherPathPreviewTreeRow) -> some View {
        HStack(spacing: 6) {
            switch row.kind {
            case .folder:
                Image(systemName: "folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(row.name)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.primary)
            case .file(let symbolName, let badge):
                Image(systemName: symbolName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(row.name)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                if let badge {
                    Text(badge)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .lineLimit(1)
        .truncationMode(.middle)
    }

    private var actionBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Button("Reset to Default", action: resetDraftToDefault)
                    .accessibilityLabel("Reset folder template to default")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsReset)
                Spacer()
                Button("Apply", action: pathSchemeSettingsStore.applyDraft)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!pathSchemeSettingsStore.canApplyDraft)
                    .accessibilityLabel("Apply folder template")
                    .accessibilityIdentifier(LauncherAccessibilityID.settingsPathsApply)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(.bar)
    }

    // MARK: - Preset Selection & Actions

    private enum PresetSelection: Hashable {
        case builtIn(String)
        case custom(UUID)
        case unsavedCustom
    }

    private var currentPresetSelection: PresetSelection {
        guard let draft = pathSchemeSettingsStore.validatedDraftTemplate else {
            return .unsavedCustom
        }
        if let customMatch = pathTemplatesStore.customTemplates.first(where: { $0.parsedTemplate == draft }) {
            return .custom(customMatch.id)
        }
        if let builtInMatch = BuiltInPathPreset.matching(template: draft) {
            return .builtIn(builtInMatch.id)
        }
        return .unsavedCustom
    }

    private var activeEditingCustomTemplate: SavedPathTemplate? {
        guard let editingCustomTemplateID else {
            return nil
        }
        return pathTemplatesStore.customTemplates.first(where: { $0.id == editingCustomTemplateID })
    }

    private var canUpdateEditingCustomTemplate: Bool {
        guard let entry = activeEditingCustomTemplate,
              let draft = pathSchemeSettingsStore.validatedDraftTemplate else {
            return false
        }
        return entry.parsedTemplate != draft
    }

    private var presetSelectionBinding: Binding<PresetSelection> {
        Binding(
            get: { currentPresetSelection },
            set: { selection in
                switch selection {
                case .builtIn(let id):
                    if let preset = BuiltInPathPreset.all.first(where: { $0.id == id }) {
                        pathSchemeSettingsStore.loadDraft(template: preset.template)
                        editingCustomTemplateID = nil
                        transferStatusNotice = nil
                    }
                case .custom(let id):
                    if let custom = pathTemplatesStore.customTemplates.first(where: { $0.id == id }),
                       let parsed = custom.parsedTemplate {
                        pathSchemeSettingsStore.loadDraft(template: parsed)
                        editingCustomTemplateID = id
                        transferStatusNotice = nil
                    }
                case .unsavedCustom:
                    break
                }
            }
        )
    }

    private func resetDraftToDefault() {
        pathSchemeSettingsStore.resetDraftToDefault()
        editingCustomTemplateID = nil
        transferStatusNotice = nil
    }

    private func updateActiveCustomTemplate(_ entry: SavedPathTemplate) {
        guard let draft = pathSchemeSettingsStore.validatedDraftTemplate else {
            return
        }
        if pathTemplatesStore.updateTemplate(id: entry.id, template: draft) {
            transferStatusNotice = "Updated template \"\(entry.name)\"."
        }
    }

    private func saveCurrentAsCustomTemplate() {
        guard let draft = pathSchemeSettingsStore.validatedDraftTemplate else {
            return
        }
        if let created = pathTemplatesStore.addCustomTemplate(name: newTemplateName, template: draft) {
            newTemplateName = ""
            editingCustomTemplateID = created.id
            transferStatusNotice = nil
        }
    }

    private func duplicateCurrentTemplate() {
        guard let draft = pathSchemeSettingsStore.validatedDraftTemplate else {
            return
        }
        let sourceName: String
        if let customMatch = pathTemplatesStore.customTemplates.first(where: { $0.parsedTemplate == draft }) {
            sourceName = customMatch.name
        } else if let builtInMatch = BuiltInPathPreset.matching(template: draft) {
            sourceName = builtInMatch.name
        } else {
            sourceName = "Custom Template"
        }
        if let created = pathTemplatesStore.duplicate(name: sourceName, template: draft) {
            editingCustomTemplateID = created.id
            transferStatusNotice = "Saved duplicate template \"\(created.name)\"."
        }
    }

    private func importTemplatesFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Path Templates"
        panel.prompt = "Import"
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            let data = try Data(contentsOf: url)
            if let count = pathTemplatesStore.importTemplates(from: data) {
                let noun = count == 1 ? "template" : "templates"
                transferStatusNotice = "Imported \(count) \(noun)."
            }
        } catch {
            transferStatusNotice = "Could not read selected file: \(error.localizedDescription)"
        }
    }

    private func exportTemplatesWithPanel() {
        guard let data = pathTemplatesStore.exportTemplatesData() else {
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export Path Templates"
        panel.prompt = "Export"
        panel.nameFieldStringValue = "PathTemplates.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        do {
            try data.write(to: url, options: .atomic)
            transferStatusNotice = "Exported path templates to \(url.lastPathComponent)."
        } catch {
            transferStatusNotice = "Could not export templates: \(error.localizedDescription)"
        }
    }
}

private struct TemplateSegmentFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    init(horizontalSpacing: CGFloat = 6, verticalSpacing: CGFloat = 6) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = computeLines(maxWidth: maxWidth, subviews: subviews)

        var maxLineWidth: CGFloat = 0
        var totalHeight: CGFloat = 0

        for (lineIndex, line) in lines.enumerated() {
            if lineIndex > 0 {
                totalHeight += verticalSpacing
            }
            maxLineWidth = max(maxLineWidth, line.width)
            totalHeight += line.height
        }

        let resolvedWidth = maxWidth.isFinite ? min(maxLineWidth, maxWidth) : maxLineWidth
        return CGSize(width: resolvedWidth, height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let lines = computeLines(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY

        for line in lines {
            var x = bounds.minX
            for item in line.items {
                let itemY = y + (line.height - item.size.height) / 2
                item.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += line.height + verticalSpacing
        }
    }

    private struct LineItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Line {
        var items: [LineItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeLines(maxWidth: CGFloat, subviews: Subviews) -> [Line] {
        let itemProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var lines: [Line] = []
        var currentLine = Line()

        for subview in subviews {
            let size = subview.sizeThatFits(itemProposal)
            let candidateWidth = currentLine.items.isEmpty
                ? size.width
                : currentLine.width + horizontalSpacing + size.width

            if !currentLine.items.isEmpty && candidateWidth > maxWidth {
                lines.append(currentLine)
                currentLine = Line(
                    items: [LineItem(subview: subview, size: size)],
                    width: size.width,
                    height: size.height
                )
            } else {
                currentLine.items.append(LineItem(subview: subview, size: size))
                currentLine.width = candidateWidth
                currentLine.height = max(currentLine.height, size.height)
            }
        }

        if !currentLine.items.isEmpty {
            lines.append(currentLine)
        }

        return lines
    }
}
