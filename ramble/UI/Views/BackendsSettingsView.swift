import AppKit
import Foundation
import SwiftUI

public struct BackendsSettingsView: View {
    @Bindable public var coordinator: DictationCoordinator

    @State private var editedBackendID: UUID?
    @State private var apiKeyInput: String = ""
    @State private var keychainHasSecret: Bool = false
    @State private var isTestingConnection: Bool = false
    @State private var connectionTestResult: ConnectionTestResult?
    @State private var tursoTokenInput: String = ""
    @State private var tursoTokenSaved: Bool = false
    @State private var newArgText: String = ""

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    private var activeEditedID: UUID {
        if let editedBackendID,
           coordinator.settings.backends.contains(where: { $0.id == editedBackendID }) {
            return editedBackendID
        }
        return coordinator.settings.activeBackend.id
    }

    private var editedBackendIndex: Int? {
        coordinator.settings.backends.firstIndex(where: { $0.id == activeEditedID })
    }

    public var body: some View {
        HSplitView {
            backendsListPane
                .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)

            backendEditorPane
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            if editedBackendID == nil {
                editedBackendID = coordinator.settings.selectedBackendID
            }
            syncBackendCredentialState()
            syncTursoTokenState()
        }
        .onChange(of: editedBackendID) { _, _ in
            connectionTestResult = nil
            syncBackendCredentialState()
        }
    }

    // MARK: - Left List Pane

    private var backendsListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("AI Backends")
                    .font(.headline)
                Spacer()
                Menu {
                    Button {
                        addBackend(kind: .localCLI)
                    } label: {
                        Label("Local AI CLI Tool", systemImage: "terminal")
                    }
                    Button {
                        addBackend(kind: .customServer)
                    } label: {
                        Label("Custom URL Server (Ollama / LiteLLM)", systemImage: "server.rack")
                    }
                    Button {
                        addBackend(kind: .cloudAPI)
                    } label: {
                        Label("Cloud Provider API", systemImage: "cloud")
                    }
                } label: {
                    Label("Add Backend", systemImage: "plus")
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            List(coordinator.settings.backends, selection: $editedBackendID) { backend in
                BackendListRow(
                    backend: backend,
                    isActive: coordinator.settings.selectedBackendID == backend.id,
                    onSetActive: {
                        coordinator.settings.selectedBackendID = backend.id
                    }
                )
                .tag(backend.id)
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Right Editor Pane

    private var backendEditorPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let index = editedBackendIndex {
                    let backend = coordinator.settings.backends[index]
                    backendHeader(backend)
                    backendConfigurationCard(index: index, backend: backend)
                    connectionTestCard(backend: backend)
                }

                fallbackAndSyncCard
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func backendHeader(_ backend: AIBackendConfig) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(backend.name)
                        .font(.title3.weight(.semibold))
                    if coordinator.settings.selectedBackendID == backend.id {
                        Text("Active")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.green.opacity(0.16), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text(backend.kind.subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if coordinator.settings.selectedBackendID != backend.id {
                Button("Set Active") {
                    coordinator.settings.selectedBackendID = backend.id
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button(role: .destructive) {
                let idToDelete = backend.id
                coordinator.settings.deleteBackend(id: idToDelete)
                editedBackendID = coordinator.settings.selectedBackendID
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(coordinator.settings.backends.count <= 1)
            .help(coordinator.settings.backends.count <= 1 ? "At least one backend must remain configured." : "Delete backend")
        }
    }

    private func backendConfigurationCard(index: Int, backend: AIBackendConfig) -> some View {
        let binding = backendBinding(at: index)

        return VStack(alignment: .leading, spacing: 14) {
            Text("Configuration")
                .font(.subheadline.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("Display Name")
                    TextField("Backend Name", text: binding.name)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    fieldLabel("Backend Type")
                    Picker("Backend Type", selection: binding.kind) {
                        ForEach(AIBackendKind.allCases) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280, alignment: .leading)
                }
            }

            Divider()

            switch backend.kind {
            case .localCLI:
                localCLIEditor(binding: binding, backend: backend)
            case .customServer:
                customServerEditor(binding: binding, backend: backend)
            case .cloudAPI:
                cloudAPIEditor(binding: binding, backend: backend)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("Timeout")
                    HStack(spacing: 10) {
                        Slider(value: binding.timeoutSeconds, in: 5...90, step: 1)
                            .frame(maxWidth: 220)
                        Text("\(Int(backend.timeoutSeconds))s")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if backend.kind != .localCLI {
                    GridRow {
                        fieldLabel("Temperature")
                        HStack(spacing: 10) {
                            Slider(value: binding.temperature, in: 0...1, step: 0.05)
                                .frame(maxWidth: 220)
                            Text(String(format: "%.2f", backend.temperature))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Kind-Specific Editors

    private func localCLIEditor(binding: Binding<AIBackendConfig>, backend: AIBackendConfig) -> some View {
        let executableExists = FileManager.default.isExecutableFile(atPath: backend.cliExecutablePath)

        return VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("Executable Path")
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            TextField("/opt/homebrew/bin/claude or claude", text: binding.cliExecutablePath)
                                .textFieldStyle(.roundedBorder)
                                .font(.callout.monospaced())
                            Button("Browse…") {
                                pickExecutable(binding: binding)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        HStack(spacing: 6) {
                            Image(systemName: executableExists ? "checkmark.circle.fill" : "info.circle")
                                .foregroundStyle(executableExists ? .green : .secondary)
                                .font(.caption)
                            Text(
                                executableExists
                                    ? "Executable verified on disk"
                                    : "If not an absolute path, Ramble resolves via login shell PATH."
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                }

                GridRow {
                    fieldLabel("Model Hint")
                    TextField("haiku, sonnet, o4-mini, etc.", text: binding.model)
                        .textFieldStyle(.roundedBorder)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("CLI Arguments")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Claude Code Preset") {
                        binding.wrappedValue.cliExecutablePath = "/opt/homebrew/bin/claude"
                        binding.wrappedValue.cliArguments = ["-p", "--model", "haiku", "--output-format", "text"]
                        binding.wrappedValue.model = "haiku"
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Button("Codex CLI Preset") {
                        binding.wrappedValue.cliExecutablePath = "codex"
                        binding.wrappedValue.cliArguments = ["exec", "{{PROMPT}}"]
                        binding.wrappedValue.model = "codex"
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Text("Pass flags one per token. Include {{PROMPT}} to inject the prompt as an argument; omit {{PROMPT}} to pipe the prompt via stdin.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(backend.cliArguments.enumerated()), id: \.offset) { idx, _ in
                        HStack(spacing: 6) {
                            Text("\(idx + 1).")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 22, alignment: .trailing)

                            TextField(
                                "Argument",
                                text: Binding(
                                    get: {
                                        guard idx < binding.wrappedValue.cliArguments.count else { return "" }
                                        return binding.wrappedValue.cliArguments[idx]
                                    },
                                    set: { newValue in
                                        guard idx < binding.wrappedValue.cliArguments.count else { return }
                                        binding.wrappedValue.cliArguments[idx] = newValue
                                    }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.monospaced())

                            Button {
                                guard idx < binding.wrappedValue.cliArguments.count else { return }
                                binding.wrappedValue.cliArguments.remove(at: idx)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 6) {
                        TextField("New argument (e.g. --model or {{PROMPT}})", text: $newArgText)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.monospaced())
                            .onSubmit {
                                appendNewArg(to: binding)
                            }
                        Button("Add Arg") {
                            appendNewArg(to: binding)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(newArgText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func customServerEditor(binding: Binding<AIBackendConfig>, backend: AIBackendConfig) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Quick Endpoints:")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Button("Ollama") {
                    binding.wrappedValue.baseURL = "http://127.0.0.1:11434/v1"
                    if binding.wrappedValue.model.isEmpty { binding.wrappedValue.model = "llama3.2" }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("LiteLLM") {
                    binding.wrappedValue.baseURL = "http://127.0.0.1:4000/v1"
                    if binding.wrappedValue.model.isEmpty { binding.wrappedValue.model = "gpt-4o-mini" }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("LM Studio") {
                    binding.wrappedValue.baseURL = "http://127.0.0.1:1234/v1"
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    fieldLabel("Base URL")
                    TextField("http://127.0.0.1:11434/v1", text: binding.baseURL)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                }

                GridRow {
                    fieldLabel("Model Name")
                    modelFieldWithPicker(binding: binding)
                }

                GridRow {
                    fieldLabel("API Key (Optional)")
                    keychainSecretEditor(account: backend.keychainAccount, placeholder: "Optional bearer token for proxy/server")
                }
            }
        }
    }

    private func cloudAPIEditor(binding: Binding<AIBackendConfig>, backend: AIBackendConfig) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
            GridRow {
                fieldLabel("Provider Preset")
                Picker(
                    "Provider Preset",
                    selection: Binding(
                        get: { binding.wrappedValue.cloudPreset },
                        set: { newPreset in
                            let oldPreset = binding.wrappedValue.cloudPreset
                            binding.wrappedValue.cloudPreset = newPreset
                            if binding.wrappedValue.baseURL.isEmpty || binding.wrappedValue.baseURL == oldPreset.defaultBaseURL {
                                binding.wrappedValue.baseURL = newPreset.defaultBaseURL
                            }
                            if binding.wrappedValue.model.isEmpty || binding.wrappedValue.model == oldPreset.defaultModel {
                                binding.wrappedValue.model = newPreset.defaultModel
                            }
                        }
                    )
                ) {
                    ForEach(CloudProviderPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260, alignment: .leading)
            }

            GridRow {
                fieldLabel("Base URL")
                TextField(backend.cloudPreset.defaultBaseURL, text: binding.baseURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
            }

            GridRow {
                fieldLabel("Model Name")
                modelFieldWithPicker(binding: binding)
            }

            GridRow {
                fieldLabel("API Key")
                keychainSecretEditor(account: backend.keychainAccount, placeholder: "Enter API key (stored in macOS Keychain)")
            }
        }
    }

    @ViewBuilder
    private func modelFieldWithPicker(binding: Binding<AIBackendConfig>) -> some View {
        HStack(spacing: 8) {
            TextField("Model identifier", text: binding.model)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())

            if let models = connectionTestResult?.discoveredModels, !models.isEmpty {
                Picker("Discovered Models", selection: binding.model) {
                    ForEach(models, id: \.self) { model in
                        Text(model).tag(model)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 190)
            }
        }
    }

    private func keychainSecretEditor(account: String, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                SecureField(placeholder, text: $apiKeyInput)
                    .textFieldStyle(.roundedBorder)

                Button("Save Key") {
                    KeychainHelper.saveSecret(apiKeyInput, account: account)
                    keychainHasSecret = KeychainHelper.hasSecret(account: account)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if keychainHasSecret {
                    Button("Clear") {
                        KeychainHelper.deleteSecret(account: account)
                        apiKeyInput = ""
                        keychainHasSecret = false
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: keychainHasSecret ? "lock.shield.fill" : "key")
                    .font(.caption)
                    .foregroundStyle(keychainHasSecret ? .green : .secondary)
                Text(
                    keychainHasSecret
                        ? "Saved in macOS Keychain"
                        : "Not stored in Keychain yet"
                )
                .font(.caption)
                .foregroundStyle(keychainHasSecret ? .green : .secondary)
            }
        }
    }

    // MARK: - Connection Test

    private func connectionTestCard(backend: AIBackendConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connection & Model Discovery")
                        .font(.subheadline.weight(.semibold))
                    Text("Verify reachability, credentials, and available models for this backend.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    runConnectionTest(backend: backend)
                } label: {
                    if isTestingConnection {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Testing…")
                        }
                    } else {
                        Label("Test Connection", systemImage: "bolt.horizontal.circle")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTestingConnection)
            }

            if let result = connectionTestResult {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(result.succeeded ? .green : .red)
                        Text(result.message)
                            .font(.callout.weight(.medium))
                        Spacer()
                        Text("\(result.latencyMilliseconds) ms")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }

                    if !result.discoveredModels.isEmpty, let index = editedBackendIndex {
                        Text("Discovered Models (click to select):")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(result.discoveredModels, id: \.self) { model in
                                    let isSelected = coordinator.settings.backends[index].model == model
                                    Button(model) {
                                        coordinator.settings.backends[index].model = model
                                    }
                                    .buttonStyle(.bordered)
                                    .tint(isSelected ? .accentColor : .secondary)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
                .padding(12)
                .background(
                    (result.succeeded ? Color.green : Color.red).opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder((result.succeeded ? Color.green : Color.red).opacity(0.25), lineWidth: 1)
                )
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Fallback & Turso Remote Replica Sync

    private var fallbackAndSyncCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Resilience & Turso History Sync")
                .font(.subheadline.weight(.semibold))

            Toggle(isOn: $coordinator.settings.useFallbackCleanupOnFailure) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fallback Local Cleanup on AI Failure")
                        .font(.callout.weight(.medium))
                    Text("If the selected CLI, server, or cloud backend fails or times out, apply deterministic filler-word & punctuation cleanup locally.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            Toggle(isOn: $coordinator.settings.tursoSyncConfig.isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Turso / libSQL Remote Replica Sync")
                        .font(.callout.weight(.medium))
                    Text("Optionally replicate your local libSQL dictation & 512-dim vector history database to a Turso remote URL.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if coordinator.settings.tursoSyncConfig.isEnabled {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                    GridRow {
                        fieldLabel("Turso Remote URL")
                        TextField("libsql://your-db.turso.io", text: $coordinator.settings.tursoSyncConfig.remoteURL)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.monospaced())
                    }

                    GridRow {
                        fieldLabel("Auth Token")
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                SecureField("Turso database auth token", text: $tursoTokenInput)
                                    .textFieldStyle(.roundedBorder)
                                Button("Save Token") {
                                    KeychainHelper.saveSecret(
                                        tursoTokenInput,
                                        account: coordinator.settings.tursoSyncConfig.keychainTokenAccount
                                    )
                                    tursoTokenSaved = KeychainHelper.hasSecret(
                                        account: coordinator.settings.tursoSyncConfig.keychainTokenAccount
                                    )
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(tursoTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                if tursoTokenSaved {
                                    Button("Clear") {
                                        KeychainHelper.deleteSecret(
                                            account: coordinator.settings.tursoSyncConfig.keychainTokenAccount
                                        )
                                        tursoTokenInput = ""
                                        tursoTokenSaved = false
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }

                            HStack(spacing: 6) {
                                Image(systemName: tursoTokenSaved ? "lock.shield.fill" : "key")
                                    .font(.caption)
                                    .foregroundStyle(tursoTokenSaved ? .green : .secondary)
                                Text(tursoTokenSaved ? "Saved in macOS Keychain" : "Token not stored in Keychain")
                                    .font(.caption)
                                    .foregroundStyle(tursoTokenSaved ? .green : .secondary)
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Helpers

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(width: 125, alignment: .leading)
    }

    private func backendBinding(at index: Int) -> Binding<AIBackendConfig> {
        Binding(
            get: {
                guard coordinator.settings.backends.indices.contains(index) else {
                    return coordinator.settings.activeBackend
                }
                return coordinator.settings.backends[index]
            },
            set: { newValue in
                guard coordinator.settings.backends.indices.contains(index) else { return }
                coordinator.settings.backends[index] = newValue
            }
        )
    }

    private func addBackend(kind: AIBackendKind) {
        let newBackend: AIBackendConfig
        switch kind {
        case .localCLI:
            newBackend = AIBackendConfig(
                name: "New Local CLI",
                kind: .localCLI,
                model: "haiku",
                cliExecutablePath: "/opt/homebrew/bin/claude",
                cliArguments: ["-p", "--model", "haiku", "--output-format", "text"]
            )
        case .customServer:
            newBackend = AIBackendConfig(
                name: "New Model Server",
                kind: .customServer,
                baseURL: "http://127.0.0.1:11434/v1",
                model: "llama3.2"
            )
        case .cloudAPI:
            newBackend = AIBackendConfig(
                name: "New Cloud API",
                kind: .cloudAPI,
                cloudPreset: .openAI,
                baseURL: CloudProviderPreset.openAI.defaultBaseURL,
                model: CloudProviderPreset.openAI.defaultModel
            )
        }
        coordinator.settings.upsertBackend(newBackend)
        editedBackendID = newBackend.id
        connectionTestResult = nil
    }

    private func appendNewArg(to binding: Binding<AIBackendConfig>) {
        let trimmed = newArgText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        binding.wrappedValue.cliArguments.append(trimmed)
        newArgText = ""
    }

    private func pickExecutable(binding: Binding<AIBackendConfig>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        if panel.runModal() == .OK, let url = panel.url {
            binding.wrappedValue.cliExecutablePath = url.path
        }
    }

    private func runConnectionTest(backend: AIBackendConfig) {
        isTestingConnection = true
        connectionTestResult = nil
        Task {
            let result = await coordinator.refinerService.testConnection(backend: backend)
            connectionTestResult = result
            isTestingConnection = false
        }
    }

    private func syncBackendCredentialState() {
        guard let index = editedBackendIndex else { return }
        let account = coordinator.settings.backends[index].keychainAccount
        let existing = KeychainHelper.loadSecret(account: account) ?? ""
        apiKeyInput = existing
        keychainHasSecret = !existing.isEmpty
    }

    private func syncTursoTokenState() {
        let account = coordinator.settings.tursoSyncConfig.keychainTokenAccount
        let existing = KeychainHelper.loadSecret(account: account) ?? ""
        tursoTokenInput = existing
        tursoTokenSaved = !existing.isEmpty
    }
}

private struct BackendListRow: View {
    let backend: AIBackendConfig
    let isActive: Bool
    let onSetActive: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSetActive) {
                Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isActive ? .green : .secondary)
                    .font(.body)
            }
            .buttonStyle(.plain)
            .help(isActive ? "Active backend" : "Set as active backend")

            VStack(alignment: .leading, spacing: 2) {
                Text(backend.name)
                    .font(.callout.weight(isActive ? .semibold : .regular))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(kindBadge)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if !backend.model.isEmpty {
                        Text("· \(backend.model)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer()
        }
        .padding(.vertical, 3)
    }

    private var kindBadge: String {
        switch backend.kind {
        case .localCLI: return "CLI"
        case .customServer: return "Server"
        case .cloudAPI: return backend.cloudPreset.displayName
        }
    }
}
