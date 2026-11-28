import AppKit
import Carbon
import CoreGraphics
import Foundation

/// Monitors a single user-configured global/local hotkey for push-to-talk or toggle dictation.
///
/// Ramble never listens to general keyboard input; this monitor only inspects events to detect
/// the configured trigger shortcut (and `Escape` while toggle recording is active).
@MainActor
public final class HotkeyManager: HotkeyMonitoring {
    public var shortcut: HotkeyShortcut {
        didSet {
            if oldValue != shortcut {
                resetState()
            }
        }
    }

    public var mode: HotkeyMode {
        didSet {
            if oldValue != mode {
                resetState()
            }
        }
    }

    public private(set) var isMonitoring: Bool = false

    public var onRecordingStartRequested: (() -> Void)?
    public var onRecordingStopRequested: (() -> Void)?
    public var onRecordingCancelRequested: (() -> Void)?

    private static let relevantCGMask: CGEventFlags = [
        .maskCommand,
        .maskAlternate,
        .maskControl,
        .maskShift,
    ]

    nonisolated private let tokens = MonitorTokens()

    // State for modifier-only shortcuts (e.g., Right Option, Right Command)
    private var isModifierPressed: Bool = false
    private var otherKeyPressedDuringModifierHold: Bool = false

    // State for key-combo shortcuts (e.g., Option + Space)
    private var isKeyComboDown: Bool = false

    // State for toggle mode
    private var isToggleRecordingActive: Bool = false

    // Deduplication guard across global/local monitors
    private var lastProcessedEvent: ProcessedEventSignature?

    public init(
        shortcut: HotkeyShortcut = .defaultRightOption,
        mode: HotkeyMode = .pushToTalk
    ) {
        self.shortcut = shortcut
        self.mode = mode
    }

    deinit {
        let tokens = self.tokens
        Task { @MainActor in
            if let global = tokens.global {
                NSEvent.removeMonitor(global)
                tokens.global = nil
            }
            if let local = tokens.local {
                NSEvent.removeMonitor(local)
                tokens.local = nil
            }
        }
    }

    public func startMonitoring() {
        guard !isMonitoring else { return }
        resetState()
        isMonitoring = true

        tokens.global = Self.installGlobalMonitor { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.handleEvent(snapshot, source: .global)
            }
        }

        tokens.local = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged]
        ) { [weak self] event in
            guard let self else { return event }
            let snapshot = Self.makeSnapshot(from: event)
            let shouldConsume = self.shouldConsumeLocalEvent(snapshot)
            Task { @MainActor [weak self] in
                self?.handleEvent(snapshot, source: .local)
            }
            return shouldConsume ? nil : event
        }
    }

    public func stopMonitoring() {
        guard isMonitoring || tokens.global != nil || tokens.local != nil else { return }
        isMonitoring = false
        resetState()

        if let global = tokens.global {
            NSEvent.removeMonitor(global)
            tokens.global = nil
        }
        if let local = tokens.local {
            NSEvent.removeMonitor(local)
            tokens.local = nil
        }
    }

    /// Synchronizes internal toggle state if recording was stopped or cancelled externally.
    public func syncRecordingState(isActive: Bool) {
        isToggleRecordingActive = isActive
        if !isActive {
            isKeyComboDown = false
            isModifierPressed = false
            otherKeyPressedDuringModifierHold = false
        }
    }

    /// Converts an `NSEvent` captured by a shortcut-recorder UI into a `HotkeyShortcut`.
    public static func shortcut(from event: NSEvent) -> HotkeyShortcut? {
        switch event.type {
        case .flagsChanged:
            guard let descriptor = modifierDescriptor(for: event.keyCode) else {
                return nil
            }
            let activeCGFlags = cgEventFlags(from: event.modifierFlags)
            let targetActive = event.modifierFlags.contains(descriptor.nsFlag)
            let otherFlags = activeCGFlags.subtracting(descriptor.cgFlag)
            guard targetActive, otherFlags.isEmpty else {
                return nil
            }
            return HotkeyShortcut(
                keyCode: event.keyCode,
                modifierFlagsRaw: 0,
                isModifierOnly: true,
                displayLabel: descriptor.displayLabel
            )

        case .keyDown:
            let cgFlags = cgEventFlags(from: event.modifierFlags)
            // Plain Escape cancels shortcut recording rather than binding Escape.
            if event.keyCode == UInt16(kVK_Escape), cgFlags.isEmpty {
                return nil
            }
            // Require at least one modifier or a function key so regular typing isn't hijacked.
            guard !cgFlags.isEmpty || isFunctionKey(event.keyCode) else {
                return nil
            }
            let label = formatComboLabel(
                cgFlags: cgFlags,
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            )
            return HotkeyShortcut(
                keyCode: event.keyCode,
                modifierFlagsRaw: cgFlags.rawValue,
                isModifierOnly: false,
                displayLabel: label
            )

        default:
            return nil
        }
    }

    // MARK: - Event Handling

    private func resetState() {
        isModifierPressed = false
        otherKeyPressedDuringModifierHold = false
        isKeyComboDown = false
        isToggleRecordingActive = false
        lastProcessedEvent = nil
    }

    private func shouldConsumeLocalEvent(_ snapshot: KeyEventSnapshot) -> Bool {
        guard isMonitoring else { return false }

        // Never consume flagsChanged events; responders still need modifier state.
        guard snapshot.type == .keyDown || snapshot.type == .keyUp else {
            return false
        }

        if mode == .toggle,
           isToggleRecordingActive,
           snapshot.type == .keyDown,
           snapshot.keyCode == UInt16(kVK_Escape),
           snapshot.cgFlags.isEmpty {
            return true
        }

        if !shortcut.isModifierOnly {
            if snapshot.type == .keyDown, matchesKeyCombo(snapshot) {
                return true
            }
            if snapshot.type == .keyUp, isKeyComboDown, snapshot.keyCode == shortcut.keyCode {
                return true
            }
        }

        return false
    }

    private func handleEvent(_ snapshot: KeyEventSnapshot, source: EventSource) {
        guard isMonitoring else { return }

        // Global monitor only handles events outside Ramble; skip if Ramble is active.
        if source == .global, NSApp?.isActive == true {
            return
        }

        let signature = ProcessedEventSignature(
            timestamp: snapshot.timestamp,
            typeRaw: snapshot.type.rawValue,
            keyCode: snapshot.keyCode
        )
        if lastProcessedEvent == signature {
            return
        }
        lastProcessedEvent = signature

        // Escape cancels active recording in toggle mode regardless of shortcut type.
        if mode == .toggle,
           isToggleRecordingActive,
           snapshot.type == .keyDown,
           !snapshot.isARepeat,
           snapshot.keyCode == UInt16(kVK_Escape),
           snapshot.cgFlags.isEmpty {
            isToggleRecordingActive = false
            onRecordingCancelRequested?()
            return
        }

        if shortcut.isModifierOnly {
            handleModifierOnlyEvent(snapshot)
        } else {
            handleKeyComboEvent(snapshot)
        }
    }

    private func handleModifierOnlyEvent(_ snapshot: KeyEventSnapshot) {
        guard let descriptor = Self.modifierDescriptor(for: shortcut.keyCode) else {
            return
        }

        switch snapshot.type {
        case .keyDown:
            // User pressed a non-modifier key while holding this modifier -> regular shortcut.
            if isModifierPressed, !otherKeyPressedDuringModifierHold {
                otherKeyPressedDuringModifierHold = true
                if mode == .pushToTalk {
                    isModifierPressed = false
                    onRecordingCancelRequested?()
                }
            }

        case .flagsChanged:
            let otherModifiers = snapshot.cgFlags.subtracting(descriptor.cgFlag)
            let isTargetFlagActive = snapshot.nsModifierFlags.contains(descriptor.nsFlag)

            if snapshot.keyCode == shortcut.keyCode {
                if isTargetFlagActive {
                    if !isModifierPressed {
                        guard otherModifiers.isEmpty else { return }
                        isModifierPressed = true
                        otherKeyPressedDuringModifierHold = false
                        if mode == .pushToTalk {
                            onRecordingStartRequested?()
                        }
                    } else if !otherModifiers.isEmpty {
                        invalidateModifierHold()
                    }
                } else if isModifierPressed {
                    completeModifierRelease()
                }
            } else if isModifierPressed {
                // Another modifier changed while our modifier was held.
                if !isTargetFlagActive {
                    completeModifierRelease()
                } else if !otherModifiers.isEmpty {
                    invalidateModifierHold()
                }
            }

        case .keyUp:
            break

        default:
            break
        }
    }

    private func invalidateModifierHold() {
        guard !otherKeyPressedDuringModifierHold else { return }
        otherKeyPressedDuringModifierHold = true
        if mode == .pushToTalk {
            isModifierPressed = false
            onRecordingCancelRequested?()
        }
    }

    private func completeModifierRelease() {
        let wasInvalidated = otherKeyPressedDuringModifierHold
        isModifierPressed = false
        otherKeyPressedDuringModifierHold = false

        guard !wasInvalidated else { return }

        switch mode {
        case .pushToTalk:
            onRecordingStopRequested?()
        case .toggle:
            isToggleRecordingActive.toggle()
            if isToggleRecordingActive {
                onRecordingStartRequested?()
            } else {
                onRecordingStopRequested?()
            }
        }
    }

    private func handleKeyComboEvent(_ snapshot: KeyEventSnapshot) {
        switch snapshot.type {
        case .keyDown:
            guard !snapshot.isARepeat, matchesKeyCombo(snapshot) else { return }

            switch mode {
            case .pushToTalk:
                guard !isKeyComboDown else { return }
                isKeyComboDown = true
                onRecordingStartRequested?()

            case .toggle:
                isKeyComboDown = true
                isToggleRecordingActive.toggle()
                if isToggleRecordingActive {
                    onRecordingStartRequested?()
                } else {
                    onRecordingStopRequested?()
                }
            }

        case .keyUp:
            guard isKeyComboDown, snapshot.keyCode == shortcut.keyCode else { return }
            isKeyComboDown = false
            if mode == .pushToTalk {
                onRecordingStopRequested?()
            }

        case .flagsChanged:
            break

        default:
            break
        }
    }

    private func matchesKeyCombo(_ snapshot: KeyEventSnapshot) -> Bool {
        let requiredFlags = shortcut.modifierFlagsRaw & Self.relevantCGMask.rawValue
        return snapshot.keyCode == shortcut.keyCode && snapshot.cgFlags.rawValue == requiredFlags
    }

    // MARK: - Nonisolated Event Monitor Installation

    nonisolated private static func installGlobalMonitor(
        onEvent: @Sendable @escaping (KeyEventSnapshot) -> Void
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
            onEvent(makeSnapshot(from: event))
        }
    }

    nonisolated private static func makeSnapshot(from event: NSEvent) -> KeyEventSnapshot {
        // Accessing `isARepeat` on `.flagsChanged` throws an NSException in AppKit.
        let isRepeat = (event.type == .keyDown || event.type == .keyUp) ? event.isARepeat : false
        return KeyEventSnapshot(
            type: event.type,
            keyCode: event.keyCode,
            nsModifierFlagsRaw: event.modifierFlags.rawValue,
            cgFlagsRaw: cgEventFlags(from: event.modifierFlags).rawValue,
            isARepeat: isRepeat,
            timestamp: event.timestamp
        )
    }

    // MARK: - Modifier & Display Helpers

    nonisolated private static func cgEventFlags(from flags: NSEvent.ModifierFlags) -> CGEventFlags {
        var result: CGEventFlags = []
        if flags.contains(.command) { result.insert(.maskCommand) }
        if flags.contains(.option) { result.insert(.maskAlternate) }
        if flags.contains(.control) { result.insert(.maskControl) }
        if flags.contains(.shift) { result.insert(.maskShift) }
        return result
    }

    private static func modifierDescriptor(for keyCode: UInt16) -> ModifierDescriptor? {
        switch Int(keyCode) {
        case kVK_RightOption:
            return ModifierDescriptor(
                nsFlag: .option,
                cgFlag: .maskAlternate,
                displayLabel: "Right ⌥ Option"
            )
        case kVK_Option:
            return ModifierDescriptor(
                nsFlag: .option,
                cgFlag: .maskAlternate,
                displayLabel: "Left ⌥ Option"
            )
        case kVK_RightCommand:
            return ModifierDescriptor(
                nsFlag: .command,
                cgFlag: .maskCommand,
                displayLabel: "Right ⌘ Command"
            )
        case kVK_Command:
            return ModifierDescriptor(
                nsFlag: .command,
                cgFlag: .maskCommand,
                displayLabel: "Left ⌘ Command"
            )
        case kVK_RightControl:
            return ModifierDescriptor(
                nsFlag: .control,
                cgFlag: .maskControl,
                displayLabel: "Right ⌃ Control"
            )
        case kVK_Control:
            return ModifierDescriptor(
                nsFlag: .control,
                cgFlag: .maskControl,
                displayLabel: "Left ⌃ Control"
            )
        case kVK_RightShift:
            return ModifierDescriptor(
                nsFlag: .shift,
                cgFlag: .maskShift,
                displayLabel: "Right ⇧ Shift"
            )
        case kVK_Shift:
            return ModifierDescriptor(
                nsFlag: .shift,
                cgFlag: .maskShift,
                displayLabel: "Left ⇧ Shift"
            )
        case kVK_Function:
            return ModifierDescriptor(
                nsFlag: .function,
                cgFlag: [],
                displayLabel: "Fn 🌐"
            )
        default:
            return nil
        }
    }

    private static func isFunctionKey(_ keyCode: UInt16) -> Bool {
        switch Int(keyCode) {
        case kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5,
             kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
             kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15,
             kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20:
            return true
        default:
            return false
        }
    }

    private static func formatComboLabel(
        cgFlags: CGEventFlags,
        keyCode: UInt16,
        charactersIgnoringModifiers: String?
    ) -> String {
        var parts: [String] = []
        if cgFlags.contains(.maskControl) { parts.append("⌃") }
        if cgFlags.contains(.maskAlternate) { parts.append("⌥") }
        if cgFlags.contains(.maskShift) { parts.append("⇧") }
        if cgFlags.contains(.maskCommand) { parts.append("⌘") }
        parts.append(keyDisplayName(for: keyCode, charactersIgnoringModifiers: charactersIgnoringModifiers))
        return parts.joined(separator: " ")
    }

    private static func keyDisplayName(
        for keyCode: UInt16,
        charactersIgnoringModifiers: String?
    ) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "Return"
        case kVK_Tab: return "Tab"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Fwd Del"
        case kVK_Escape: return "Esc"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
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
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        default:
            if let chars = charactersIgnoringModifiers?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !chars.isEmpty {
                return chars.uppercased()
            }
            return "Key \(keyCode)"
        }
    }
}

// MARK: - Supporting Types

private extension HotkeyManager {
    enum EventSource {
        case global
        case local
    }

    struct ModifierDescriptor {
        let nsFlag: NSEvent.ModifierFlags
        let cgFlag: CGEventFlags
        let displayLabel: String
    }

    struct ProcessedEventSignature: Equatable {
        let timestamp: TimeInterval
        let typeRaw: UInt
        let keyCode: UInt16
    }

    nonisolated struct KeyEventSnapshot: Sendable {
        let type: NSEvent.EventType
        let keyCode: UInt16
        let nsModifierFlagsRaw: UInt
        let cgFlagsRaw: UInt64
        let isARepeat: Bool
        let timestamp: TimeInterval

        var nsModifierFlags: NSEvent.ModifierFlags {
            NSEvent.ModifierFlags(rawValue: nsModifierFlagsRaw)
        }

        var cgFlags: CGEventFlags {
            CGEventFlags(rawValue: cgFlagsRaw)
        }
    }

    nonisolated final class MonitorTokens: @unchecked Sendable {
        var global: Any?
        var local: Any?
    }
}
