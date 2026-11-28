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

private struct SampleCleanupSimulatorSheet: View {
    @Bindable var coordinator: DictationCoordinator
    @Environment(\.dismiss) private var dismiss

    private struct SampleScenario {
        let title: String
        let appName: String
        let bundleID: String
        let windowTitle: String
        let fieldLabel: String
        let conversation: String
        let category: AppCategory
        let text: String
    }

    private static let samples: [SampleScenario] = [
        SampleScenario(
            title: "Slack Thread",
            appName: "Slack",
            bundleID: "com.tinyspeck.slackmacgap",
            windowTitle: "#eng-release — Thread",
            fieldLabel: "Reply in thread (#eng-release)",
            conversation: """
            Alice Chen: Are we still shipping v2.4 today or waiting on auth tests?
            Marcus Rivera: Auth migration PR #418 merged, just running integration checks now.
            """,
            category: .chat,
            text: "um hey Alice and Marcus so basically I think we should uh push the release to Thursday morning because PR 418 still needs like two more staging tests"
        ),
        SampleScenario(
            title: "Code Review",
            appName: "Xcode",
            bundleID: "com.apple.dt.Xcode",
            windowTitle: "DictationCoordinator.swift — ramble",
            fieldLabel: "Review comment",
            conversation: """
            File: ramble/App/DictationCoordinator.swift
            func triggerStopAndProcess() { ... }
            """,
            category: .codeEditor,
            text: "uh yeah let's rename fetch user data to fetchUserProfile in dictation coordinator and make sure we handle empty transcript error without crashing"
        ),
        SampleScenario(
            title: "Email Reply",
            appName: "Mail",
            bundleID: "com.apple.mail",
            windowTitle: "Re: Q3 Metrics Deck Review",
            fieldLabel: "Message Body",
            conversation: """
            From: Sarah Jenkins <sarah@acme.io>
            Subject: Q3 Metrics Deck Review
            Let me know once you've reviewed slides 4–9 so we can lock Tuesday's sync.
            """,
            category: .email,
            text: "hi Sarah thanks for sending over the Q3 metrics um I reviewed the deck and I think we are ready to schedule the sync for Tuesday at 2 PM let me know if that works best"
        ),
    ]

    @State private var rawInput: String = samples[0].text
    @State private var selectedCategory: AppCategory = samples[0].category
    @State private var simulatedAppName: String = samples[0].appName
    @State private var simulatedBundleID: String = samples[0].bundleID
    @State private var simulatedWindowTitle: String = samples[0].windowTitle
    @State private var simulatedFieldLabel: String = samples[0].fieldLabel
    @State private var simulatedConversation: String = samples[0].conversation
    @State private var isRunning: Bool = false
    @State private var lastResult: String = ""
    @State private var lastError: String?
    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sample Cleanup & Context Simulator")
                        .font(.title3.weight(.semibold))
                    Text("Simulate dictation with Accessibility thread context, active rubrics, and learned feedback.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") {
                    dismiss()
                }
            }

            HStack(spacing: 8) {
                Text("Presets:")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ForEach(Self.samples, id: \.title) { sample in
                    Button(sample.title) {
                        rawInput = sample.text
                        selectedCategory = sample.category
                        simulatedAppName = sample.appName
                        simulatedBundleID = sample.bundleID
                        simulatedWindowTitle = sample.windowTitle
                        simulatedFieldLabel = sample.fieldLabel
                        simulatedConversation = sample.conversation
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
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
                Text("Simulated Pulled Accessibility Thread / UI Context")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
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

            VStack(alignment: .leading, spacing: 6) {
                Text("Raw Speech Transcript")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextEditor(text: $rawInput)
                    .font(.body)
                    .frame(height: 80)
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
                        Text(lastResult)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 95)
                    .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.green.opacity(0.25), lineWidth: 1)
                    )
                }
            }
        }
        .padding(20)
        .frame(width: 600)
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

        Task {
            await coordinator.runSimulatedDictation(rawText: rawInput, context: simulatedContext)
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
