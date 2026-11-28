import AppKit
import Carbon
import CoreGraphics
import Foundation
import Speech
import SwiftUI

public struct HotkeyPermissionsView: View {
    @Bindable public var coordinator: DictationCoordinator
    @State private var recorder = ShortcutRecorderController()

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                privacyCalloutCard
                hotkeyConfigurationCard
                speechAndInsertionCard
                permissionsChecklistCard
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            coordinator.refreshPermissionsStatus()
        }
        .onDisappear {
            recorder.stopRecording()
        }
        .onChange(of: coordinator.settings.hotkeyMode) { _, _ in
            coordinator.syncHotkeyConfiguration()
        }
        .onChange(of: coordinator.settings.hotkeyShortcut) { _, _ in
            coordinator.syncHotkeyConfiguration()
        }
    }

    // MARK: - Explicit-Only Privacy Guarantee

    private var privacyCalloutCard: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(.green.opacity(0.15))
                    .frame(width: 38, height: 38)
                Image(systemName: "lock.shield.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Explicit-Only Audio Capture")
                    .font(.headline)
                Text("Ramble never listens in the background. Audio capture only runs while your explicit hotkey is active.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(14)
        .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.green.opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Hotkey Configuration

    private var hotkeyConfigurationCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Dictation Hotkey")
                .font(.subheadline.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                Picker("Trigger Mode", selection: $coordinator.settings.hotkeyMode) {
                    ForEach(HotkeyMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)

                Text(coordinator.settings.hotkeyMode.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Active Shortcut:")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    Text(coordinator.settings.hotkeyShortcut.displayLabel)
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                        .foregroundStyle(.blue)

                    if coordinator.settings.hotkeyShortcut.isModifierOnly {
                        Text("Modifier-Only")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if recorder.isRecording {
                        Button("Press keys… (Esc to cancel)") {
                            recorder.stopRecording()
                            coordinator.hotkeyManager.startMonitoring()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    } else {
                        Button {
                            coordinator.hotkeyManager.stopMonitoring()
                            recorder.startRecording(
                                onCaptured: { shortcut in
                                    coordinator.settings.hotkeyShortcut = shortcut
                                    coordinator.syncHotkeyConfiguration()
                                    coordinator.hotkeyManager.startMonitoring()
                                },
                                onCancelled: {
                                    coordinator.hotkeyManager.startMonitoring()
                                }
                            )
                        } label: {
                            Label("Record Custom Shortcut", systemImage: "record.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }

                if recorder.isRecording {
                    Text("Press a key combination (like ⌥⇧D) or tap and release a single modifier key (like Right ⌥ or Fn). Press Esc to cancel.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Quick Presets")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        ForEach(HotkeyShortcut.presets, id: \.displayLabel) { preset in
                            let isSelected = coordinator.settings.hotkeyShortcut == preset
                            Button {
                                recorder.stopRecording()
                                coordinator.settings.hotkeyShortcut = preset
                                coordinator.syncHotkeyConfiguration()
                            } label: {
                                Text(preset.displayLabel)
                            }
                            .buttonStyle(.bordered)
                            .tint(isSelected ? .accentColor : .secondary)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Speech & Text Insertion

    private var speechAndInsertionCard: some View {
        let localeOptions = sortedSpeechLocales(including: coordinator.settings.speechLocaleIdentifier)

        return VStack(alignment: .leading, spacing: 14) {
            Text("Speech Recognition & Text Insertion")
                .font(.subheadline.weight(.semibold))

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Speech Language")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 130, alignment: .leading)

                    Picker("Speech Language", selection: $coordinator.settings.speechLocaleIdentifier) {
                        ForEach(localeOptions, id: \.identifier) { option in
                            Text(option.displayName).tag(option.identifier)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320, alignment: .leading)
                }
            }

            Divider()

            Toggle(isOn: $coordinator.settings.autoInsertText) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Insert Refined Text into Active App")
                        .font(.callout.weight(.medium))
                    Text("Automatically pastes refined dictation into the focused field using macOS Accessibility; falls back to copying to clipboard if Accessibility is unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Permissions Checklist

    private var permissionsChecklistCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("macOS Permissions")
                        .font(.subheadline.weight(.semibold))
                    Text("All three permissions are needed for global hotkeys, speech transcription, app context, and auto-insertion.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    coordinator.refreshPermissionsStatus()
                } label: {
                    Label("Refresh Status", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            VStack(spacing: 10) {
                permissionRow(
                    title: "Microphone",
                    description: "Captures audio strictly while your explicit dictation hotkey is active.",
                    isGranted: coordinator.microphoneAuthorized,
                    buttonTitle: coordinator.microphoneAuthorized ? "Granted" : "Grant Microphone & Speech",
                    settingsAnchor: "Privacy_Microphone"
                ) {
                    Task {
                        await coordinator.requestAudioAndSpeechPermissions()
                    }
                }

                Divider()

                permissionRow(
                    title: "Speech Recognition",
                    description: "Uses Apple SFSpeechRecognizer for fast on-device / system speech-to-text.",
                    isGranted: coordinator.speechAuthorized,
                    buttonTitle: coordinator.speechAuthorized ? "Granted" : "Grant Microphone & Speech",
                    settingsAnchor: "Privacy_SpeechRecognition"
                ) {
                    Task {
                        await coordinator.requestAudioAndSpeechPermissions()
                    }
                }

                Divider()

                permissionRow(
                    title: "macOS Accessibility",
                    description: "Required for global hotkey monitoring, reading active thread context, and auto-inserting text. App location: \(Bundle.main.bundleURL.path)",
                    isGranted: coordinator.accessibilityAuthorized,
                    buttonTitle: coordinator.accessibilityAuthorized ? "Granted" : "Grant Accessibility",
                    settingsAnchor: "Privacy_Accessibility",
                    showRevealInFinder: true
                ) {
                    coordinator.requestAccessibilityPermission()
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    private func permissionRow(
        title: String,
        description: String,
        isGranted: Bool,
        buttonTitle: String,
        settingsAnchor: String,
        showRevealInFinder: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: isGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(isGranted ? .green : .orange)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(isGranted ? "Authorized" : "Action Needed")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isGranted ? Color.green : Color.orange).opacity(0.14),
                            in: Capsule()
                        )
                        .foregroundStyle(isGranted ? .green : .orange)
                }
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Spacer()

            if !isGranted {
                Button(buttonTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            if showRevealInFinder {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Show Ramble.app in Finder (you can drag it directly into System Settings > Accessibility)")
            }

            Button("System Settings") {
                openPrivacySettings(anchor: settingsAnchor)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func openPrivacySettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private struct LocaleOption: Identifiable {
        let identifier: String
        let displayName: String
        var id: String { identifier }
    }

    private func sortedSpeechLocales(including currentIdentifier: String) -> [LocaleOption] {
        var locales = Array(SFSpeechRecognizer.supportedLocales())
        if !locales.contains(where: { $0.identifier == currentIdentifier }) {
            locales.append(Locale(identifier: currentIdentifier))
        }
        return locales
            .map { locale in
                let localized = Locale.current.localizedString(forIdentifier: locale.identifier)
                let label = localized.map { "\($0) (\(locale.identifier))" } ?? locale.identifier
                return LocaleOption(identifier: locale.identifier, displayName: label)
            }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}

// MARK: - Local Shortcut Recorder

@Observable
@MainActor
private final class ShortcutRecorderController {
    var isRecording: Bool = false

    private var eventMonitor: Any?
    private var pendingModifierKeyCode: UInt16?

    func startRecording(
        onCaptured: @escaping @MainActor (HotkeyShortcut) -> Void,
        onCancelled: @escaping @MainActor () -> Void = {}
    ) {
        stopRecording()
        isRecording = true
        pendingModifierKeyCode = nil

        eventMonitor = Self.installMonitor { [weak self] event in
            guard let self else { return event }
            return self.handleEvent(event, onCaptured: onCaptured, onCancelled: onCancelled)
        }
    }

    func stopRecording() {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        pendingModifierKeyCode = nil
        isRecording = false
    }

    private nonisolated static func installMonitor(
        handler: @escaping @MainActor @Sendable (NSEvent) -> NSEvent?
    ) -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            MainActor.assumeIsolated {
                handler(event)
            }
        }
    }

    private func handleEvent(
        _ event: NSEvent,
        onCaptured: @MainActor (HotkeyShortcut) -> Void,
        onCancelled: @MainActor () -> Void
    ) -> NSEvent? {
        if event.type == .keyDown {
            pendingModifierKeyCode = nil
            let modifiers = relevantModifierFlags(from: event.modifierFlags)

            if event.keyCode == UInt16(kVK_Escape) && modifiers.isEmpty {
                stopRecording()
                onCancelled()
                return nil
            }

            let cgFlags = cgEventFlags(from: modifiers)
            let label = comboDisplayLabel(keyCode: event.keyCode, modifiers: modifiers, characters: event.charactersIgnoringModifiers)
            let shortcut = HotkeyShortcut(
                keyCode: event.keyCode,
                modifierFlagsRaw: cgFlags.rawValue,
                isModifierOnly: false,
                displayLabel: label
            )
            onCaptured(shortcut)
            stopRecording()
            return nil
        }

        if event.type == .flagsChanged {
            guard let modFlag = modifierFlag(forKeyCode: event.keyCode) else {
                return event
            }
            let isPressed = event.modifierFlags.contains(modFlag)
            if isPressed {
                pendingModifierKeyCode = event.keyCode
            } else if pendingModifierKeyCode == event.keyCode {
                let label = modifierDisplayLabel(forKeyCode: event.keyCode)
                let shortcut = HotkeyShortcut(
                    keyCode: event.keyCode,
                    modifierFlagsRaw: 0,
                    isModifierOnly: true,
                    displayLabel: label
                )
                onCaptured(shortcut)
                stopRecording()
            }
            return nil
        }

        return event
    }

    private func relevantModifierFlags(from flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags.intersection([.command, .option, .control, .shift, .function])
    }

    private func cgEventFlags(from flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var result: CGEventFlags = []
        if flags.contains(.command) { result.insert(.maskCommand) }
        if flags.contains(.option) { result.insert(.maskAlternate) }
        if flags.contains(.control) { result.insert(.maskControl) }
        if flags.contains(.shift) { result.insert(.maskShift) }
        if flags.contains(.function) { result.insert(.maskSecondaryFn) }
        return result
    }

    private func modifierFlag(forKeyCode keyCode: UInt16) -> NSEvent.ModifierFlags? {
        switch Int(keyCode) {
        case kVK_RightOption, kVK_Option:
            return .option
        case kVK_RightCommand, kVK_Command:
            return .command
        case kVK_RightControl, kVK_Control:
            return .control
        case kVK_RightShift, kVK_Shift:
            return .shift
        case kVK_Function:
            return .function
        default:
            return nil
        }
    }

    private func modifierDisplayLabel(forKeyCode keyCode: UInt16) -> String {
        switch Int(keyCode) {
        case kVK_RightOption: return "Right ⌥ Option"
        case kVK_Option: return "Left ⌥ Option"
        case kVK_RightCommand: return "Right ⌘ Command"
        case kVK_Command: return "Left ⌘ Command"
        case kVK_RightControl: return "Right ⌃ Control"
        case kVK_Control: return "Left ⌃ Control"
        case kVK_RightShift: return "Right ⇧ Shift"
        case kVK_Shift: return "Left ⇧ Shift"
        case kVK_Function: return "Fn / Globe"
        default: return "Modifier (\(keyCode))"
        }
    }

    private func comboDisplayLabel(
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        characters: String?
    ) -> String {
        var parts: [String] = []
        if modifiers.contains(.control) { parts.append("⌃") }
        if modifiers.contains(.option) { parts.append("⌥") }
        if modifiers.contains(.shift) { parts.append("⇧") }
        if modifiers.contains(.command) { parts.append("⌘") }
        if modifiers.contains(.function) { parts.append("Fn") }
        parts.append(keyName(forKeyCode: keyCode, characters: characters))
        return parts.joined(separator: " ")
    }

    private func keyName(forKeyCode keyCode: UInt16, characters: String?) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Fwd Del"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default:
            if let chars = characters?.trimmingCharacters(in: .whitespacesAndNewlines), !chars.isEmpty {
                return chars.uppercased()
            }
            return "Key \(keyCode)"
        }
    }
}
