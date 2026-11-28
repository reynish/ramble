import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import Foundation

@MainActor
public final class TextInsertionService: TextInserting {
    private static let appActivationDelay: Duration = .milliseconds(40)
    private static let pasteRestoreDelay: Duration = .milliseconds(180)

    private struct PasteboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    public init() {}

    @discardableResult
    public func insertText(_ text: String, into context: CapturedAppContext) async throws -> Bool {
        guard !text.isEmpty else {
            return false
        }

        try Task.checkCancellation()
        await reactivateTargetApplicationIfNeeded(pid: context.processIdentifier)
        try Task.checkCancellation()

        let pasteboard = NSPasteboard.general

        guard AXIsProcessTrusted() else {
            copyTextToPasteboard(text, on: pasteboard)
            throw RambleError.insertionFailed(
                "Accessibility permission is required to paste automatically. Dictated text was copied to your clipboard."
            )
        }

        let snapshot = capturePasteboardSnapshot(from: pasteboard)

        guard copyTextToPasteboard(text, on: pasteboard) else {
            restorePasteboard(snapshot, on: pasteboard)
            throw RambleError.insertionFailed("Could not write dictated text to the system clipboard.")
        }

        let expectedChangeCount = pasteboard.changeCount

        guard postCommandV() else {
            if tryDirectAccessibilityInsertion(text, pid: context.processIdentifier) {
                restorePasteboard(snapshot, on: pasteboard)
                return true
            }
            // Leave dictated text on the clipboard so the user never loses it.
            throw RambleError.insertionFailed(
                "Could not post Command+V keyboard event. Dictated text remains on your clipboard."
            )
        }

        try? await Task.sleep(for: Self.pasteRestoreDelay)

        if pasteboard.changeCount == expectedChangeCount {
            restorePasteboard(snapshot, on: pasteboard)
        }

        return true
    }

    // MARK: - App Reactivation

    private func reactivateTargetApplicationIfNeeded(pid: pid_t?) async {
        guard let pid,
              pid != ProcessInfo.processInfo.processIdentifier,
              let targetApp = NSRunningApplication(processIdentifier: pid),
              !targetApp.isTerminated else {
            return
        }

        if let ownBundleID = Bundle.main.bundleIdentifier,
           targetApp.bundleIdentifier == ownBundleID {
            return
        }

        let currentFrontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard currentFrontmostPID != pid else {
            return
        }

        _ = targetApp.activate()
        try? await Task.sleep(for: Self.appActivationDelay)
    }

    // MARK: - Clipboard Snapshot & Restore

    private func capturePasteboardSnapshot(from pasteboard: NSPasteboard) -> PasteboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]] = (pasteboard.pasteboardItems ?? []).compactMap { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    entry[type] = data
                }
            }
            return entry.isEmpty ? nil : entry
        }
        return PasteboardSnapshot(items: items)
    }

    @discardableResult
    private func copyTextToPasteboard(_ text: String, on pasteboard: NSPasteboard) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    private func restorePasteboard(_ snapshot: PasteboardSnapshot, on pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !snapshot.items.isEmpty else {
            return
        }

        let restoredItems: [NSPasteboardItem] = snapshot.items.map { typeDataMap in
            let item = NSPasteboardItem()
            for (type, data) in typeDataMap {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restoredItems)
    }

    // MARK: - Keyboard Event & Direct AX Insertion

    private func postCommandV() -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: CGKeyCode(kVK_ANSI_V),
                  keyDown: true
              ),
              let keyUp = CGEvent(
                  keyboardEventSource: source,
                  virtualKey: CGKeyCode(kVK_ANSI_V),
                  keyDown: false
              ) else {
            return false
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    private func tryDirectAccessibilityInsertion(_ text: String, pid: pid_t?) -> Bool {
        guard let pid else { return false }
        let appElement = AXUIElementCreateApplication(pid)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return false
        }
        let focusedElement = unsafeDowncast(focusedRef, to: AXUIElement.self)

        var isSettable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(focusedElement, kAXSelectedTextAttribute as CFString, &isSettable) == .success,
              isSettable.boolValue else {
            return false
        }

        var beforeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedElement, kAXValueAttribute as CFString, &beforeRef) == .success,
              let beforeValue = beforeRef as? String else {
            return false
        }

        var selectedRef: CFTypeRef?
        let selectedUTF16Length: Int
        if AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextAttribute as CFString, &selectedRef) == .success,
           let selected = selectedRef as? String {
            selectedUTF16Length = selected.utf16.count
        } else {
            selectedUTF16Length = 0
        }

        guard AXUIElementSetAttributeValue(focusedElement, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success else {
            return false
        }

        var afterRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedElement, kAXValueAttribute as CFString, &afterRef) == .success,
              let afterValue = afterRef as? String else {
            return false
        }

        let expectedDelta = text.utf16.count - selectedUTF16Length
        let actualDelta = afterValue.utf16.count - beforeValue.utf16.count
        return actualDelta == expectedDelta && afterValue != beforeValue
    }
}
