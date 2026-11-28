import AppKit
import ApplicationServices
import Foundation

@MainActor
public final class ActiveAppContextService: ContextCapturing {
    private static let maxFocusedExcerptLength = 1_200
    private static let maxSurroundingTextLength = 1_500
    private static let maxAncestorDepth = 4
    private static let maxTraversalNodes = 80
    private static let traversalBudgetSeconds: CFAbsoluteTime = 0.012
    private static let axMessagingTimeoutSeconds: Float = 0.15

    private static let ignoredChromeRoles: Set<String> = [
        "AXButton",
        "AXPopUpButton",
        "AXMenuButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXScrollBar",
        "AXImage",
        "AXToolbar",
        "AXMenuBar",
        "AXMenu",
        "AXMenuItem",
        "AXTabGroup",
        "AXSlider",
        "AXSplitter",
        "AXBusyIndicator",
        "AXProgressIndicator",
    ]

    private var lastExternalApp: NSRunningApplication?
    private nonisolated(unsafe) var workspaceObserver: NSObjectProtocol?
    private let workspaceNotificationCenter: NotificationCenter

    public init() {
        let center = NSWorkspace.shared.notificationCenter
        self.workspaceNotificationCenter = center

        if let frontmost = NSWorkspace.shared.frontmostApplication, Self.isExternalApplication(frontmost) {
            self.lastExternalApp = frontmost
        }

        self.workspaceObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                self?.handleApplicationActivated(pid: activatedPID)
            }
        }
    }

    deinit {
        if let observer = workspaceObserver {
            workspaceNotificationCenter.removeObserver(observer)
        }
    }

    public var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    public func promptForAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt": kCFBooleanTrue as Any] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted {
            openAccessibilitySettings()
        }
    }

    public func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func captureActiveContext() -> CapturedAppContext {
        guard let targetApp = resolveTargetApplication() else {
            return CapturedAppContext()
        }

        let bundleIdentifier = targetApp.bundleIdentifier
        let appName = targetApp.localizedName
        let pid = targetApp.processIdentifier
        let category = Self.classifyApp(bundleIdentifier: bundleIdentifier, appName: appName)

        guard isAccessibilityTrusted else {
            return CapturedAppContext(
                bundleIdentifier: bundleIdentifier,
                appName: appName,
                processIdentifier: pid,
                category: category
            )
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSeconds)

        let windowTitle = readFocusedWindowTitle(appElement: appElement)

        var focusedRole: String?
        var selectedText: String?
        var surroundingText: String?

        if let focusedElement = copyElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute) {
            focusedRole = copyStringAttribute(focusedElement, attribute: kAXRoleAttribute)

            if let rawSelected = copyStringAttribute(focusedElement, attribute: kAXSelectedTextAttribute),
               !rawSelected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                selectedText = Self.truncateTail(rawSelected, maxLength: Self.maxFocusedExcerptLength)
            }

            let rawValue = copyStringAttribute(focusedElement, attribute: kAXValueAttribute) ?? ""
            let focusedExcerpt = Self.extractFocusedExcerpt(
                from: rawValue,
                selectedRange: copySelectedTextRange(focusedElement),
                maxLength: Self.maxFocusedExcerptLength
            )

            let shouldCollectNearby = category == .chat
                || category == .browser
                || focusedExcerpt == nil

            let nearbyExcerpt: String? = shouldCollectNearby
                ? collectNearbyContext(
                    from: focusedElement,
                    windowTitle: windowTitle
                )
                : nil

            surroundingText = Self.combineSurroundingContext(
                focusedExcerpt: focusedExcerpt,
                nearbyExcerpt: nearbyExcerpt,
                maxLength: Self.maxSurroundingTextLength
            )
        }

        return CapturedAppContext(
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            processIdentifier: pid,
            windowTitle: windowTitle,
            focusedElementRole: focusedRole,
            selectedText: selectedText,
            surroundingText: surroundingText,
            category: category
        )
    }

    // MARK: - App Tracking & Classification

    private func handleApplicationActivated(pid: pid_t?) {
        if let pid, let app = NSRunningApplication(processIdentifier: pid), Self.isExternalApplication(app) {
            lastExternalApp = app
            return
        }
        if let frontmost = NSWorkspace.shared.frontmostApplication, Self.isExternalApplication(frontmost) {
            lastExternalApp = frontmost
        }
    }

    private func resolveTargetApplication() -> NSRunningApplication? {
        if let frontmost = NSWorkspace.shared.frontmostApplication, Self.isExternalApplication(frontmost) {
            lastExternalApp = frontmost
            return frontmost
        }
        if let cached = lastExternalApp, !cached.isTerminated, Self.isExternalApplication(cached) {
            return cached
        }
        return nil
    }

    private static func isExternalApplication(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return false
        }
        if let ownBundleID = Bundle.main.bundleIdentifier,
           let appBundleID = app.bundleIdentifier,
           appBundleID == ownBundleID {
            return false
        }
        return true
    }

    public static func classifyApp(bundleIdentifier: String?, appName: String?) -> AppCategory {
        let bundle = (bundleIdentifier ?? "").lowercased()
        let name = (appName ?? "").lowercased()

        // Bundle ID classification (highest confidence)
        if !bundle.isEmpty {
            if chatBundleIDs.contains(bundle) || bundle.hasPrefix("com.tinyspeck.slack") {
                return .chat
            }
            if codeEditorBundleIDs.contains(bundle)
                || bundle.hasPrefix("com.jetbrains.")
                || bundle.hasPrefix("com.sublimetext.") {
                return .codeEditor
            }
            if browserBundleIDs.contains(bundle) {
                return .browser
            }
            if emailBundleIDs.contains(bundle) {
                return .email
            }
            if terminalBundleIDs.contains(bundle) {
                return .terminal
            }
            if documentBundleIDs.contains(bundle) {
                return .document
            }
        }

        // App name fallback classification
        if !name.isEmpty {
            if matchesAnyKeyword(name, keywords: chatNameKeywords) {
                return .chat
            }
            if matchesAnyKeyword(name, keywords: codeEditorNameKeywords) {
                return .codeEditor
            }
            if matchesAnyKeyword(name, keywords: browserNameKeywords) {
                return .browser
            }
            if matchesAnyKeyword(name, keywords: emailNameKeywords) {
                return .email
            }
            if matchesAnyKeyword(name, keywords: terminalNameKeywords) {
                return .terminal
            }
            if matchesAnyKeyword(name, keywords: documentNameKeywords) {
                return .document
            }
        }

        return .general
    }

    private static func matchesAnyKeyword(_ value: String, keywords: [String]) -> Bool {
        keywords.contains { value == $0 || value.contains($0) }
    }

    private static let chatBundleIDs: Set<String> = [
        "com.tinyspeck.slackmacgap",
        "com.microsoft.teams",
        "com.microsoft.teams2",
        "com.hnc.discord",
        "com.apple.mobilesms",
        "ru.keepcoder.telegram",
        "org.telegram.desktop",
        "net.whatsapp.whatsapp",
        "desktop.whatsapp",
        "org.whispersystems.signal-desktop",
        "com.linear",
    ]

    private static let codeEditorBundleIDs: Set<String> = [
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.microsoft.vscodeinsiders",
        "com.vscodium",
        "com.todesktop.230313mzl4w4u92",
        "dev.zed.zed",
        "dev.zed.zed-preview",
        "com.sublimetext.4",
        "com.sublimetext.3",
        "com.panic.nova",
        "com.exafunction.windsurf",
    ]

    private static let browserBundleIDs: Set<String> = [
        "com.apple.safari",
        "com.apple.safaritechnologypreview",
        "com.google.chrome",
        "com.google.chrome.canary",
        "company.thebrowser.browser",
        "com.brave.browser",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "com.microsoft.edgemac",
        "com.kagi.kagimacos",
        "app.zen-browser.zen",
        "org.mozilla.zen",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
    ]

    private static let emailBundleIDs: Set<String> = [
        "com.apple.mail",
        "com.microsoft.outlook",
        "com.superhuman.electron",
        "com.superhuman.mail",
        "com.readdle.sparkdesktop",
        "com.readdle.smartemail-mac",
        "com.mimestream.mimestream",
        "org.mozilla.thunderbird",
    ]

    private static let terminalBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.warp-stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "io.alacritty",
        "com.github.wez.wezterm",
    ]

    private static let documentBundleIDs: Set<String> = [
        "notion.id",
        "md.obsidian",
        "com.apple.iwork.pages",
        "com.microsoft.word",
        "net.shinyfrog.bear",
        "com.lukilabs.lukiapp",
        "com.apple.textedit",
        "com.apple.notes",
    ]

    private static let chatNameKeywords = [
        "slack", "microsoft teams", "discord", "messages", "telegram", "whatsapp", "signal", "linear",
    ]
    private static let codeEditorNameKeywords = [
        "xcode", "visual studio code", "vs code", "cursor", "zed", "jetbrains",
        "intellij", "pycharm", "webstorm", "clion", "goland", "rustrover", "phpstorm",
        "rubymine", "datagrip", "rider", "android studio", "sublime text", "nova", "windsurf",
    ]
    private static let browserNameKeywords = [
        "safari", "google chrome", "chrome", "arc", "brave", "firefox", "microsoft edge",
        "edge", "orion", "zen browser", "vivaldi",
    ]
    private static let emailNameKeywords = [
        "mail", "outlook", "superhuman", "spark", "mimestream", "thunderbird",
    ]
    private static let terminalNameKeywords = [
        "terminal", "iterm", "ghostty", "warp", "kitty", "alacritty", "wezterm",
    ]
    private static let documentNameKeywords = [
        "notion", "obsidian", "pages", "microsoft word", "bear", "craft", "textedit", "notes",
    ]

    // MARK: - Accessibility Tree Inspection

    private func readFocusedWindowTitle(appElement: AXUIElement) -> String? {
        guard let windowElement = copyElementAttribute(appElement, attribute: kAXFocusedWindowAttribute) else {
            return nil
        }
        guard let title = copyStringAttribute(windowElement, attribute: kAXTitleAttribute)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !title.isEmpty else {
            return nil
        }
        return title
    }

    private func collectNearbyContext(from focusedElement: AXUIElement, windowTitle: String?) -> String? {
        let deadline = CFAbsoluteTimeGetCurrent() + Self.traversalBudgetSeconds
        var visitedNodes = 0
        var seenElements = Set<AXUIElement>()
        seenElements.insert(focusedElement)

        var collectedLines: [String] = []
        var seenLines = Set<String>()
        var totalCollectedChars = 0

        var current: AXUIElement = focusedElement
        for depth in 1...Self.maxAncestorDepth {
            if visitedNodes >= Self.maxTraversalNodes || CFAbsoluteTimeGetCurrent() >= deadline {
                break
            }
            guard let parent = copyElementAttribute(current, attribute: kAXParentAttribute) else {
                break
            }
            let parentRole = copyStringAttribute(parent, attribute: kAXRoleAttribute)
            if parentRole == "AXApplication" {
                break
            }

            var queue = copyChildren(parent)
            var queueIndex = 0

            while queueIndex < queue.count,
                  visitedNodes < Self.maxTraversalNodes,
                  CFAbsoluteTimeGetCurrent() < deadline {
                let node = queue[queueIndex]
                queueIndex += 1

                if seenElements.contains(node) {
                    continue
                }
                seenElements.insert(node)
                visitedNodes += 1

                let role = copyStringAttribute(node, attribute: kAXRoleAttribute) ?? ""
                if Self.ignoredChromeRoles.contains(role) {
                    continue
                }

                if let text = extractReadableText(from: node, windowTitle: windowTitle),
                   !seenLines.contains(text) {
                    seenLines.insert(text)
                    collectedLines.append(text)
                    totalCollectedChars += text.count
                }

                if visitedNodes < Self.maxTraversalNodes {
                    let children = copyChildren(node)
                    if !children.isEmpty {
                        queue.append(contentsOf: children)
                    }
                }
            }

            current = parent
            if depth >= 2 && totalCollectedChars >= Self.maxSurroundingTextLength {
                break
            }
        }

        guard !collectedLines.isEmpty else { return nil }
        let joined = collectedLines.joined(separator: "\n")
        return Self.truncateTail(joined, maxLength: Self.maxSurroundingTextLength)
    }

    private func extractReadableText(from element: AXUIElement, windowTitle: String?) -> String? {
        let candidates = [
            copyStringAttribute(element, attribute: kAXValueAttribute),
            copyStringAttribute(element, attribute: kAXTitleAttribute),
            copyStringAttribute(element, attribute: kAXDescriptionAttribute),
        ]

        for candidate in candidates {
            guard let raw = candidate else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            if let windowTitle, trimmed == windowTitle { continue }
            return trimmed
        }
        return nil
    }

    // MARK: - Text Excerpt & Truncation Helpers

    private static func extractFocusedExcerpt(
        from rawValue: String,
        selectedRange: CFRange?,
        maxLength: Int
    ) -> String? {
        guard !rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if rawValue.count <= maxLength {
            return rawValue
        }

        if let range = selectedRange, range.location >= 0 {
            let utf16 = rawValue.utf16
            let utf16Count = utf16.count
            let cursor = min(max(0, range.location + max(0, range.length)), utf16Count)
            let beforeBudget = (maxLength * 3) / 4
            let afterBudget = maxLength - beforeBudget

            var startOffset = max(0, cursor - beforeBudget)
            var endOffset = min(utf16Count, cursor + afterBudget)
            if endOffset - startOffset < maxLength {
                if startOffset == 0 {
                    endOffset = min(utf16Count, maxLength)
                } else if endOffset == utf16Count {
                    startOffset = max(0, utf16Count - maxLength)
                }
            }

            let rawStart = String.Index(utf16Offset: startOffset, in: rawValue)
            let rawEnd = String.Index(utf16Offset: endOffset, in: rawValue)
            let start = rawStart.samePosition(in: rawValue) ?? rawValue.index(before: rawStart)
            let end = rawEnd.samePosition(in: rawValue) ?? rawValue.index(after: rawEnd)
            if start < end {
                return String(rawValue[start..<end])
            }
        }

        return truncateTail(rawValue, maxLength: maxLength)
    }

    private static func combineSurroundingContext(
        focusedExcerpt: String?,
        nearbyExcerpt: String?,
        maxLength: Int
    ) -> String? {
        switch (focusedExcerpt, nearbyExcerpt) {
        case (nil, nil):
            return nil
        case (let focused?, nil):
            return truncateTail(focused, maxLength: maxLength)
        case (nil, let nearby?):
            return truncateTail(nearby, maxLength: maxLength)
        case (let focused?, let nearby?):
            let inputBlock = "[Current Input]\n\(focused)"
            if inputBlock.count >= maxLength {
                return truncateTail(inputBlock, maxLength: maxLength)
            }
            let remaining = maxLength - inputBlock.count - 2
            guard remaining > 40 else {
                return truncateTail(inputBlock, maxLength: maxLength)
            }
            let nearbySlice = truncateTail(nearby, maxLength: remaining)
            return "\(nearbySlice)\n\n\(inputBlock)"
        }
    }

    private static func truncateTail(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength, maxLength > 0 else { return text }
        let suffix = String(text.suffix(maxLength))
        if let firstNewline = suffix.firstIndex(of: "\n"),
           suffix.distance(from: suffix.startIndex, to: firstNewline) < maxLength / 4 {
            let trimmed = String(suffix[suffix.index(after: firstNewline)...])
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return suffix
    }

    // MARK: - Low-Level AX Helpers

    private func copyAttributeValue(_ element: AXUIElement, attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else { return nil }
        return value
    }

    private func copyStringAttribute(_ element: AXUIElement, attribute: String) -> String? {
        copyAttributeValue(element, attribute: attribute) as? String
    }

    private func copyElementAttribute(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        guard let value = copyAttributeValue(element, attribute: attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyChildren(_ element: AXUIElement) -> [AXUIElement] {
        guard let value = copyAttributeValue(element, attribute: kAXChildrenAttribute),
              let array = value as? [AXUIElement] else {
            return []
        }
        return array
    }

    private func copySelectedTextRange(_ element: AXUIElement) -> CFRange? {
        guard let value = copyAttributeValue(element, attribute: kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        guard AXValueGetType(axValue) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range) else { return nil }
        return range
    }
}
