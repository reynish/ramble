import AppKit
import Foundation
import SwiftUI

public struct MenuBarContentView: View {
    @Bindable public var coordinator: DictationCoordinator
    @Environment(\.openWindow) private var openWindow

    @State private var copiedEntryID: UUID?

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            Divider()

            controlsSection

            Divider()

            backendPickerSection

            Divider()

            recentDictationsSection

            Divider()

            footerActionsSection
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            coordinator.refreshPermissionsStatus()
        }
    }

    // MARK: - Header & State

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                Text(statusTitle)
                    .font(.headline)
                Spacer()
                Text(coordinator.settings.hotkeyShortcut.displayLabel)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            }

            Text(hotkeyHintText)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Quick Recording Controls

    private var controlsSection: some View {
        HStack(spacing: 8) {
            if isRecording {
                Button {
                    coordinator.triggerStopAndProcess()
                } label: {
                    Label("Stop & Refine", systemImage: "stop.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)

                Button {
                    coordinator.triggerCancelRecording()
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)
                .help("Cancel recording")
            } else {
                Button {
                    coordinator.triggerStartRecording()
                } label: {
                    Label(
                        coordinator.pipelineState.isActive ? "Processing…" : "Start Recording",
                        systemImage: "mic.fill"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(coordinator.pipelineState.isActive)
            }
        }
    }

    // MARK: - Backend Picker

    private var backendPickerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Active AI Backend")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Picker("AI Backend", selection: $coordinator.settings.selectedBackendID) {
                ForEach(coordinator.settings.backends) { backend in
                    Text(backend.name).tag(backend.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Recent 3 Dictations

    private var recentDictationsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Dictations")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            let recent = Array(coordinator.historyEntries.prefix(3))
            if recent.isEmpty {
                Text("No dictations recorded yet.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(recent) { entry in
                        HStack(alignment: .center, spacing: 8) {
                            Image(systemName: entry.appCategory.symbolName)
                                .font(.caption)
                                .foregroundStyle(.blue)
                                .frame(width: 16)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.refinedText)
                                    .font(.caption)
                                    .lineLimit(2)
                                Text(entry.appName ?? entry.appCategory.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }

                            Spacer(minLength: 4)

                            Button {
                                coordinator.copyToClipboard(entry.refinedText)
                                markCopied(entry.id)
                            } label: {
                                Image(systemName: copiedEntryID == entry.id ? "checkmark" : "doc.on.doc")
                                    .font(.caption)
                                    .foregroundStyle(copiedEntryID == entry.id ? .green : .secondary)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .help("Copy refined text")
                        }
                        .padding(6)
                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }
    }

    // MARK: - Footer Actions

    private var footerActionsSection: some View {
        HStack {
            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: {
                Label("Open Ramble Window", systemImage: "macwindow")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Button("Quit Ramble") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Helpers

    private var isRecording: Bool {
        if case .recording = coordinator.pipelineState {
            return true
        }
        return false
    }

    private var statusColor: Color {
        switch coordinator.pipelineState {
        case .idle, .completed: return .green
        case .recording: return .red
        case .transcribing, .refining, .inserting: return .blue
        case .error: return .orange
        }
    }

    private var statusTitle: String {
        switch coordinator.pipelineState {
        case .idle: return "Ramble Ready"
        case .recording(_, _, let app): return app.map { "Listening (\($0))" } ?? "Listening…"
        case .transcribing: return "Transcribing…"
        case .refining(_, let backend, _): return "Refining (\(backend))…"
        case .inserting: return "Inserting…"
        case .completed: return "Done"
        case .error: return "Error"
        }
    }

    private var hotkeyHintText: String {
        let label = coordinator.settings.hotkeyShortcut.displayLabel
        switch coordinator.settings.hotkeyMode {
        case .pushToTalk:
            return "Hold \(label) to dictate"
        case .toggle:
            return "Press \(label) to start/stop"
        }
    }

    private func markCopied(_ id: UUID) {
        copiedEntryID = id
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if copiedEntryID == id {
                copiedEntryID = nil
            }
        }
    }
}
