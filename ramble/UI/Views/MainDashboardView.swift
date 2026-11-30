import AppKit
import Foundation
import SwiftUI

public enum DashboardSection: String, CaseIterable, Identifiable, Hashable {
    case history
    case rubrics
    case contextProfiles
    case backends
    case hotkeyPermissions

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .history: return "History & Feedback"
        case .rubrics: return "Rubrics & Tuning"
        case .contextProfiles: return "App Context & Styles"
        case .backends: return "AI Backends"
        case .hotkeyPermissions: return "Hotkey & Permissions"
        }
    }

    public var symbolName: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .rubrics: return "checklist.checked"
        case .contextProfiles: return "sparkles.rectangle.stack"
        case .backends: return "cpu"
        case .hotkeyPermissions: return "keyboard"
        }
    }
}

public struct MainDashboardView: View {
    @Bindable public var coordinator: DictationCoordinator
    @State private var selectedSection: DashboardSection? = .history
    @State private var showSimulatorSheet = false

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        NavigationSplitView {
            List(DashboardSection.allCases, selection: $selectedSection) { section in
                Label(section.title, systemImage: section.symbolName)
                    .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 225, ideal: 250, max: 300)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                sidebarStatusCard
            }
        } detail: {
            VStack(spacing: 0) {
                if let banner = coordinator.statusBannerMessage, !banner.isEmpty {
                    statusBanner(banner)
                }

                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 960, minHeight: 620)
        .onAppear {
            coordinator.refreshPermissionsStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            coordinator.refreshPermissionsStatus()
        }
        .sheet(isPresented: $showSimulatorSheet) {
            SampleCleanupSimulatorSheet(coordinator: coordinator)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selectedSection ?? .history {
        case .history:
            HistoryDashboardView(
                coordinator: coordinator,
                onNavigateToRubrics: { selectedSection = .rubrics }
            )
        case .rubrics:
            RubricsTuningView(coordinator: coordinator)
        case .contextProfiles:
            ContextProfilesView(coordinator: coordinator)
        case .backends:
            BackendsSettingsView(coordinator: coordinator)
        case .hotkeyPermissions:
            HotkeyPermissionsView(coordinator: coordinator)
        }
    }

    private func statusBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            Text(message)
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button("Settings") {
                selectedSection = .hotkeyPermissions
            }
            .buttonStyle(.link)
            .font(.callout)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.10))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }

    private var sidebarStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 8, height: 8)
                    Text(pipelineStatusLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                // Active hotkey badge
                HStack(spacing: 6) {
                    Text(coordinator.settings.hotkeyShortcut.displayLabel)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Text(shortHotkeyModeLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                // Active AI backend
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(coordinator.settings.activeBackend.name)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 8) {
                    if isRecording {
                        Button {
                            coordinator.triggerStopAndProcess()
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)

                        Button {
                            coordinator.triggerCancelRecording()
                        } label: {
                            Image(systemName: "xmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Cancel recording")
                    } else {
                        Button {
                            coordinator.triggerStartRecording()
                        } label: {
                            Label(
                                coordinator.pipelineState.isActive ? "Working…" : "Start Dictation",
                                systemImage: "mic.fill"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(coordinator.pipelineState.isActive)
                    }
                }

                Button {
                    showSimulatorSheet = true
                } label: {
                    Label("Try Sample Cleanup", systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(.quaternary, lineWidth: 1)
            )
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
            .padding(.top, 6)
        }
    }

    private var isRecording: Bool {
        if case .recording = coordinator.pipelineState {
            return true
        }
        return false
    }

    private var shortHotkeyModeLabel: String {
        switch coordinator.settings.hotkeyMode {
        case .pushToTalk: return "Push-to-Talk"
        case .toggle: return "Toggle"
        }
    }

    private var statusDotColor: Color {
        switch coordinator.pipelineState {
        case .idle, .completed:
            return .green
        case .recording:
            return .red
        case .transcribing, .refining, .inserting:
            return .blue
        case .error:
            return .orange
        }
    }

    private var pipelineStatusLabel: String {
        switch coordinator.pipelineState {
        case .idle:
            return "Ready · Explicit Hotkey Only"
        case .recording(_, _, let app):
            return app.map { "Listening (\($0))…" } ?? "Listening…"
        case .transcribing:
            return "Transcribing…"
        case .refining(_, let backendName, _):
            return "Refining (\(backendName))…"
        case .inserting:
            return "Inserting text…"
        case .completed:
            return "Completed & Saved"
        case .error(let message):
            return "Error: \(message)"
        }
    }
}

internal struct SampleCleanupSimulatorSheet: View {
    @Bindable var coordinator: DictationCoordinator
    @Environment(\.dismiss) private var dismiss

    private static let samples: [SampleCleanupScenario] = SampleCleanupScenario.presets

    @State private var selectedPresetTitle: String = samples[0].title
    @State private var selectedPresetSubtitle: String = samples[0].subtitle
    @State private var rawInput: String = samples[0].text
    @State private var selectedCategory: AppCategory = samples[0].category
    @State private var simulatedAppName: String = samples[0].appName
    @State private var simulatedBundleID: String = samples[0].bundleID
    @State private var simulatedWindowTitle: String = samples[0].windowTitle
    @State private var simulatedFieldLabel: String = samples[0].fieldLabel
    @State private var simulatedConversation: String = samples[0].conversation
    @State private var simulatedVocabularyText: String = samples[0].customVocabulary.joined(separator: ", ")
    @State private var renderFormattedMarkdown: Bool = true
    @State private var isRunning: Bool = false
    @State private var lastResult: String = ""
    @State private var lastError: String?
    @State private var copied: Bool = false

    private var substantiveWords: Int {
        PromptBuilder.substantiveWordCount(in: rawInput)
    }

    private var isRambleConsolidationActive: Bool {
        PromptBuilder.isStructuredRambleCandidate(rawTranscript: rawInput, category: selectedCategory)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sample Cleanup & Ramble Simulator")
                        .font(.title3.weight(.semibold))
                    Text("Try consolidating long rambles into structured Markdown or cleaning quick replies with Accessibility context.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") {
                    dismiss()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Presets:")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    ForEach(Self.samples) { sample in
                        if selectedPresetTitle == sample.title {
                            Button(sample.title) {
                                applySample(sample)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            Button(sample.title) {
                                applySample(sample)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
                if !selectedPresetSubtitle.isEmpty {
                    Text(selectedPresetSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                Picker("Target App Category", selection: $selectedCategory) {
                    ForEach(AppCategory.allCases) { category in
                        Label(category.displayName, systemImage: category.symbolName)
                            .tag(category)
                    }
                }
                .frame(maxWidth: 280)

                Spacer()

                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .foregroundStyle(.secondary)
                    Text(coordinator.settings.activeBackend.name)
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary, in: Capsule())
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Simulated Pulled Accessibility Thread / UI Context")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !simulatedWindowTitle.isEmpty {
                        Text("\(simulatedAppName) · \(simulatedWindowTitle)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                TextEditor(text: $simulatedConversation)
                    .font(.caption.monospaced())
                    .frame(height: 64)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
            }

            HStack(spacing: 8) {
                Text("Custom Vocabulary:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("Optional comma-separated proper nouns or terms", text: $simulatedVocabularyText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Raw Speech Transcript")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(
                        isRambleConsolidationActive
                            ? "\(substantiveWords) substantive words · Ramble consolidation active"
                            : "\(substantiveWords) substantive words"
                    )
                    .font(.caption2)
                    .foregroundStyle(isRambleConsolidationActive ? .blue : .secondary)
                }
                TextEditor(text: $rawInput)
                    .font(.body)
                    .frame(height: 135)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
            }

            HStack {
                Button {
                    runSample()
                } label: {
                    if isRunning {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Refining…")
                        }
                    } else {
                        Label("Run AI Cleanup", systemImage: "wand.and.stars")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isRunning || rawInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()
            }

            if let lastError {
                Label(lastError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            if !lastResult.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Refined Output (Saved to History with Full Context)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Display", selection: $renderFormattedMarkdown) {
                            Text("Rendered").tag(true)
                            Text("Markdown").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 148)

                        Button {
                            coordinator.copyToClipboard(lastResult)
                            copied = true
                        } label: {
                            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    ScrollView {
                        Group {
                            if renderFormattedMarkdown {
                                FormattedMarkdownView(markdown: lastResult)
                            } else {
                                Text(lastResult)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(10)
                    }
                    .frame(height: 185)
                    .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.green.opacity(0.25), lineWidth: 1)
                    )
                }
            }
        }
        .padding(20)
        .frame(width: 680)
    }

    private func applySample(_ sample: SampleCleanupScenario) {
        selectedPresetTitle = sample.title
        selectedPresetSubtitle = sample.subtitle
        rawInput = sample.text
        selectedCategory = sample.category
        simulatedAppName = sample.appName
        simulatedBundleID = sample.bundleID
        simulatedWindowTitle = sample.windowTitle
        simulatedFieldLabel = sample.fieldLabel
        simulatedConversation = sample.conversation
        simulatedVocabularyText = sample.customVocabulary.joined(separator: ", ")
        lastError = nil
    }

    private func runSample() {
        isRunning = true
        lastError = nil
        copied = false

        let inferredTask = ActiveAppContextService.inferTask(
            category: selectedCategory,
            appName: simulatedAppName,
            windowTitle: simulatedWindowTitle,
            documentURL: nil,
            focusedRole: "AXTextArea",
            focusedSubrole: nil,
            focusedLabel: simulatedFieldLabel,
            hasSelectedText: false,
            hasFocusedValue: false,
            hasConversationContext: !simulatedConversation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )

        let simulatedContext = CapturedAppContext(
            bundleIdentifier: simulatedBundleID,
            appName: simulatedAppName,
            windowTitle: simulatedWindowTitle,
            focusedElementRole: "AXTextArea",
            focusedElementLabel: simulatedFieldLabel,
            conversationContext: simulatedConversation,
            surroundingText: simulatedConversation,
            inferredTask: inferredTask,
            accessibilityNodeCount: 28,
            category: selectedCategory
        )

        let vocabulary = simulatedVocabularyText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        Task {
            await coordinator.runSimulatedDictation(
                rawText: rawInput,
                context: simulatedContext,
                additionalVocabulary: vocabulary
            )
            isRunning = false
            switch coordinator.pipelineState {
            case .completed(let refined):
                lastResult = refined
            case .error(let msg):
                lastError = msg
            default:
                break
            }
        }
    }
}
