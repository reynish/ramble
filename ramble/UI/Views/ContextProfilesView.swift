import AppKit
import Foundation
import SwiftUI

public struct ContextProfilesView: View {
    @Bindable public var coordinator: DictationCoordinator

    @State private var selectedProfileID: UUID?
    @State private var showAddOverrideSheet = false
    @State private var vocabularyText: String = ""

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    private var categoryProfiles: [AppWritingProfile] {
        coordinator.settings.writingProfiles.filter {
            $0.bundleIdentifier == nil || $0.bundleIdentifier?.isEmpty == true
        }
    }

    private var appOverrideProfiles: [AppWritingProfile] {
        coordinator.settings.writingProfiles.filter {
            if let id = $0.bundleIdentifier {
                return !id.isEmpty
            }
            return false
        }
    }

    private var selectedProfileIndex: Int? {
        guard let id = selectedProfileID else {
            return coordinator.settings.writingProfiles.indices.first
        }
        return coordinator.settings.writingProfiles.firstIndex(where: { $0.id == id })
            ?? coordinator.settings.writingProfiles.indices.first
    }

    public var body: some View {
        HSplitView {
            profilesListPane
                .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let index = selectedProfileIndex {
                        profileEditorCard(index: index)
                    }
                    accessibilityInspectorCard
                }
                .padding(20)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if selectedProfileID == nil {
                selectedProfileID = coordinator.settings.writingProfiles.first?.id
            }
            syncVocabularyText()
        }
        .onChange(of: selectedProfileID) { _, _ in
            syncVocabularyText()
        }
        .sheet(isPresented: $showAddOverrideSheet) {
            AddAppOverrideSheet { newProfile in
                coordinator.settings.upsertProfile(newProfile)
                selectedProfileID = newProfile.id
            }
        }
    }

    // MARK: - Left Profiles List

    private var profilesListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Writing Profiles")
                    .font(.headline)
                Spacer()
                Button {
                    showAddOverrideSheet = true
                } label: {
                    Label("App Override", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            List(selection: $selectedProfileID) {
                Section("App-Specific Overrides") {
                    if appOverrideProfiles.isEmpty {
                        Text("No bundle overrides yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(appOverrideProfiles) { profile in
                            profileRow(profile)
                                .tag(profile.id)
                        }
                    }
                }

                Section("Category Defaults") {
                    ForEach(categoryProfiles) { profile in
                        profileRow(profile)
                            .tag(profile.id)
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func profileRow(_ profile: AppWritingProfile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: profile.category.symbolName)
                .foregroundStyle(profile.isEnabled ? .blue : .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 1) {
                Text(profile.displayName)
                    .font(.callout)
                    .foregroundStyle(profile.isEnabled ? .primary : .secondary)
                    .lineLimit(1)
                if let bundleID = profile.bundleIdentifier, !bundleID.isEmpty {
                    Text(bundleID)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if !profile.isEnabled {
                Text("Off")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Profile Editor Card

    private func profileEditorCard(index: Int) -> some View {
        let profile = coordinator.settings.writingProfiles[index]
        let isOverride = !(profile.bundleIdentifier?.isEmpty ?? true)
        let binding = Binding(
            get: {
                guard coordinator.settings.writingProfiles.indices.contains(index) else {
                    return profile
                }
                return coordinator.settings.writingProfiles[index]
            },
            set: { newValue in
                guard coordinator.settings.writingProfiles.indices.contains(index) else { return }
                coordinator.settings.writingProfiles[index] = newValue
            }
        )

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                HStack(spacing: 10) {
                    Image(systemName: profile.category.symbolName)
                        .font(.title3)
                        .foregroundStyle(.blue)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.displayName)
                            .font(.title3.weight(.semibold))
                        Text(isOverride ? (profile.bundleIdentifier ?? "") : "Category Default · \(profile.category.displayName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Toggle("Enabled", isOn: binding.isEnabled)
                    .toggleStyle(.switch)

                if isOverride {
                    Button(role: .destructive) {
                        let id = profile.id
                        coordinator.settings.deleteProfile(id: id)
                        selectedProfileID = coordinator.settings.writingProfiles.first?.id
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Delete app override")
                }
            }

            Divider()

            if isOverride {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        Text("App Name")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        TextField("Slack", text: binding.displayName)
                            .textFieldStyle(.roundedBorder)
                    }

                    GridRow {
                        Text("Bundle ID")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        TextField(
                            "com.tinyspeck.slackmacgap",
                            text: Binding(
                                get: { binding.wrappedValue.bundleIdentifier ?? "" },
                                set: { binding.wrappedValue.bundleIdentifier = $0 }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                    }

                    GridRow {
                        Text("Category")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(width: 110, alignment: .leading)
                        Picker("Category", selection: binding.category) {
                            ForEach(AppCategory.allCases) { category in
                                Label(category.displayName, systemImage: category.symbolName)
                                    .tag(category)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 240, alignment: .leading)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Style Instruction")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to Category Default") {
                        binding.wrappedValue.styleInstruction = profile.category.defaultStyleInstruction
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                TextEditor(text: binding.styleInstruction)
                    .font(.callout)
                    .frame(height: 92)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Custom Vocabulary (comma-separated names, acronyms, symbols)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextField("e.g. Ramble, Turso, libSQL, SwiftUI, @MainActor", text: $vocabularyText)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: vocabularyText) { _, newValue in
                        guard coordinator.settings.writingProfiles.indices.contains(index) else { return }
                        let parsed = newValue
                            .split(separator: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        coordinator.settings.writingProfiles[index].customVocabulary = parsed
                    }

                if !profile.customVocabulary.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(profile.customVocabulary, id: \.self) { term in
                                Text(term)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(.blue.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Live Accessibility Context Inspector

    private var accessibilityInspectorCard: some View {
        let context = coordinator.lastCapturedContext
        let matchedProfile = coordinator.settings.profile(for: context)
        let matchedRubrics = coordinator.settings.activeRubrics(for: context)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Accessibility & User Task Inspector", systemImage: "macwindow.and.cursorarrow")
                        .font(.subheadline.weight(.semibold))
                    Text("Inspect the frontmost external app, inferred task, input field placeholder, and conversation thread context.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    coordinator.inspectCurrentExternalContext()
                } label: {
                    Label("Capture Last Active App", systemImage: "viewfinder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if !coordinator.accessibilityAuthorized {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Accessibility permission is required to read surrounding chat threads, field labels, and window titles.")
                        .font(.caption)
                    Spacer()
                    Button("Grant Accessibility") {
                        coordinator.requestAccessibilityPermission()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(10)
                .background(.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                inspectorRow("Detected App", context.appName ?? "None captured yet")
                inspectorRow("Bundle ID", context.bundleIdentifier ?? "—")
                inspectorRow("Detected Category", context.category.displayName)
                inspectorRow("Detected Task", context.inferredTask ?? "—")
                inspectorRow("Window Title", context.windowTitle ?? "—")
                inspectorRow("Document / URL", context.documentURL ?? "—")
                inspectorRow(
                    "Focused Element",
                    [context.focusedElementRole, context.focusedElementSubrole, context.focusedElementLabel.map { "\"\($0)\"" }]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                        .ifEmpty("—")
                )
                inspectorRow("AX Nodes Scanned", context.accessibilityNodeCount > 0 ? "\(context.accessibilityNodeCount)" : "—")
                inspectorRow("Matched Profile", matchedProfile?.displayName ?? "Default")
                inspectorRow("Active Rubrics", matchedRubrics.isEmpty ? "None" : matchedRubrics.map(\.name).joined(separator: ", "))
            }

            if let bundleID = context.bundleIdentifier,
               !bundleID.isEmpty,
               !appOverrideProfiles.contains(where: { $0.bundleIdentifier?.caseInsensitiveCompare(bundleID) == .orderedSame }) {
                Button {
                    let override = AppWritingProfile(
                        bundleIdentifier: bundleID,
                        displayName: context.appName ?? bundleID,
                        category: context.category,
                        styleInstruction: context.category.defaultStyleInstruction
                    )
                    coordinator.settings.upsertProfile(override)
                    selectedProfileID = override.id
                } label: {
                    Label("Create Override for \(context.appName ?? bundleID)", systemImage: "plus.app")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let selected = context.selectedText, !selected.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Selected Text")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(selected)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            if let draft = context.focusedValueExcerpt, !draft.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Focused Input Field Draft")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(draft)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Pulled Conversation / Nearby UI Context")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let nearby = context.conversationContext ?? context.surroundingText, !nearby.isEmpty {
                    ScrollView {
                        Text(nearby)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(height: 130)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
                } else {
                    Text("No surrounding UI text captured yet. Focus Slack, Messages, Mail, Notes, or an editor and click \"Capture Last Active App\".")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func inspectorRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 120, alignment: .leading)
            Text(value)
                .font(.caption.weight(.medium))
                .textSelection(.enabled)
        }
    }

    private func syncVocabularyText() {
        guard let index = selectedProfileIndex else {
            vocabularyText = ""
            return
        }
        vocabularyText = coordinator.settings.writingProfiles[index].customVocabulary.joined(separator: ", ")
    }
}

private extension String {
    func ifEmpty(_ fallback: String) -> String {
        isEmpty ? fallback : self
    }
}

private struct AddAppOverrideSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (AppWritingProfile) -> Void

    @State private var bundleID: String = ""
    @State private var displayName: String = ""
    @State private var category: AppCategory = .general
    @State private var runningApps: [NSRunningApplication] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Add App-Specific Override")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") { dismiss() }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Pick from Running Applications")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(runningApps, id: \.processIdentifier) { app in
                            Button {
                                selectRunningApp(app)
                            } label: {
                                HStack(spacing: 10) {
                                    if let icon = app.icon {
                                        Image(nsImage: icon)
                                            .resizable()
                                            .frame(width: 20, height: 20)
                                    }
                                    Text(app.localizedName ?? "Unknown")
                                        .font(.callout)
                                    Spacer()
                                    Text(app.bundleIdentifier ?? "")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(
                                bundleID == app.bundleIdentifier
                                    ? Color.accentColor.opacity(0.14)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                        }
                    }
                }
                .frame(height: 150)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.quaternary, lineWidth: 1)
                )
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("App Name")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("e.g. Slack", text: $displayName)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Bundle ID")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("e.g. com.tinyspeck.slackmacgap", text: $bundleID)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                }

                GridRow {
                    Text("Category")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("Category", selection: $category) {
                        ForEach(AppCategory.allCases) { cat in
                            Label(cat.displayName, systemImage: cat.symbolName).tag(cat)
                        }
                    }
                    .labelsHidden()
                }
            }

            HStack {
                Spacer()
                Button("Add Override") {
                    let trimmedID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let profile = AppWritingProfile(
                        bundleIdentifier: trimmedID,
                        displayName: trimmedName.isEmpty ? trimmedID : trimmedName,
                        category: category,
                        styleInstruction: category.defaultStyleInstruction
                    )
                    onCreate(profile)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            let currentBundle = Bundle.main.bundleIdentifier
            runningApps = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != currentBundle }
                .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        }
    }

    private func selectRunningApp(_ app: NSRunningApplication) {
        let id = app.bundleIdentifier ?? ""
        bundleID = id
        displayName = app.localizedName ?? id
        category = ActiveAppContextService.classifyApp(bundleIdentifier: id, appName: displayName)
    }
}
