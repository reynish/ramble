import AppKit
import ApplicationServices
import Foundation

@MainActor
public final class ActiveAppContextService: ContextCapturing {
    private static let maxFocusedExcerptLength = 1_400
    private static let maxConversationContextLength = 2_400
    private static let maxSurroundingTextLength = 3_200
    private static let maxAncestorDepth = 9
    private static let maxTraversalNodes = 260
    private static let maxChildrenHeaderSlice = 2
    private static let maxChildrenTailSlice = 24
    private static let traversalBudgetSeconds: CFAbsoluteTime = 0.045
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
        "AXColorWell",
        "AXIncrementor",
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
            let inferredTask = Self.inferTask(
                category: category,
                appName: appName,
                windowTitle: nil,
                documentURL: nil,
                focusedRole: nil,
                focusedSubrole: nil,
                focusedLabel: nil,
                hasSelectedText: false,
                hasFocusedValue: false,
                hasConversationContext: false
            )
            return CapturedAppContext(
                bundleIdentifier: bundleIdentifier,
                appName: appName,
                processIdentifier: pid,
                inferredTask: inferredTask,
                category: category
            )
        }

        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, Self.axMessagingTimeoutSeconds)

        let windowMeta = readWindowMetadata(appElement: appElement)
        let windowTitle = windowMeta.title
        var documentURL = windowMeta.documentURL

        var focusedRole: String?
        var focusedSubrole: String?
        var focusedLabel: String?
        var focusedExcerpt: String?
        var selectedText: String?
        var conversationContext: String?
        var surroundingText: String?
        var inspectedNodes = 0

        if let focusedElement = copyElementAttribute(appElement, attribute: kAXFocusedUIElementAttribute) {
            focusedRole = copyStringAttribute(focusedElement, attribute: kAXRoleAttribute)
            focusedSubrole = copyStringAttribute(focusedElement, attribute: kAXSubroleAttribute)
            let isSecureField = (focusedSubrole == "AXSecureTextField")

            let rawValue = isSecureField
                ? ""
                : (copyStringAttribute(focusedElement, attribute: kAXValueAttribute) ?? "")

            focusedLabel = readFocusedElementLabel(from: focusedElement, rawValue: rawValue, windowTitle: windowTitle)

            if documentURL == nil {
                documentURL = readURLOrDocumentAttribute(from: focusedElement)
            }

            if !isSecureField {
                if let rawSelected = copyStringAttribute(focusedElement, attribute: kAXSelectedTextAttribute),
                   !rawSelected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selectedText = Self.truncateTail(rawSelected, maxLength: Self.maxFocusedExcerptLength)
                }

                focusedExcerpt = Self.extractFocusedExcerpt(
                    from: rawValue,
                    selectedRange: copySelectedTextRange(focusedElement),
                    maxLength: Self.maxFocusedExcerptLength
                )
            }

            let nearbyResult = collectNearbyContext(
                from: focusedElement,
                windowElement: windowMeta.windowElement,
                windowTitle: windowTitle,
                focusedRawValue: rawValue
            )
            conversationContext = nearbyResult.text
            inspectedNodes = nearbyResult.visitedNodes
            if documentURL == nil, let discoveredURL = nearbyResult.discoveredURL {
                documentURL = discoveredURL
            }

            surroundingText = Self.combineSurroundingContext(
                focusedExcerpt: focusedExcerpt,
                nearbyExcerpt: conversationContext,
                maxLength: Self.maxSurroundingTextLength
            )
        } else if let windowElement = windowMeta.windowElement {
            let fallbackResult = collectWindowFallbackContext(
                windowElement: windowElement,
                windowTitle: windowTitle
            )
            conversationContext = fallbackResult.text
            surroundingText = fallbackResult.text
            inspectedNodes = fallbackResult.visitedNodes
            if documentURL == nil, let discoveredURL = fallbackResult.discoveredURL {
                documentURL = discoveredURL
            }
        }

        let inferredTask = Self.inferTask(
            category: category,
            appName: appName,
            windowTitle: windowTitle,
            documentURL: documentURL,
            focusedRole: focusedRole,
            focusedSubrole: focusedSubrole,
            focusedLabel: focusedLabel,
            hasSelectedText: selectedText != nil,
            hasFocusedValue: focusedExcerpt != nil,
            hasConversationContext: conversationContext != nil
        )

        return CapturedAppContext(
            bundleIdentifier: bundleIdentifier,
            appName: appName,
            processIdentifier: pid,
            windowTitle: windowTitle,
            documentURL: documentURL,
            focusedElementRole: focusedRole,
            focusedElementSubrole: focusedSubrole,
            focusedElementLabel: focusedLabel,
            focusedValueExcerpt: focusedExcerpt,
            selectedText: selectedText,
            conversationContext: conversationContext,
            surroundingText: surroundingText,
            inferredTask: inferredTask,
            accessibilityNodeCount: inspectedNodes,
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

    nonisolated public static func classifyApp(bundleIdentifier: String?, appName: String?) -> AppCategory {
        let bundle = (bundleIdentifier ?? "").lowercased()
        let name = (appName ?? "").lowercased()

        // Bundle ID classification (highest confidence)
        if !bundle.isEmpty {
            if chatBundleIDs.contains(bundle) || bundle.hasPrefix("com.tinyspeck.slack") {
                return .chat
            }
            if codeEditorBundleIDs.contains(bundle)
                || bundle.hasPrefix("com.jetbrains.")
                || bundle.hasPrefix("com.sublimetext.")
                || bundle.hasPrefix("dev.orca.") {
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

    nonisolated public static func inferTask(
        category: AppCategory,
        appName: String?,
        windowTitle: String?,
        documentURL: String?,
        focusedRole: String?,
        focusedSubrole: String?,
        focusedLabel: String?,
        hasSelectedText: Bool,
        hasFocusedValue: Bool,
        hasConversationContext: Bool
    ) -> String {
        let cleanApp = trimmedNonEmpty(appName) ?? category.displayName
        let cleanWindow = trimmedNonEmpty(windowTitle)
        let cleanLabel = trimmedNonEmpty(focusedLabel)
        let lowerLabel = (cleanLabel ?? "").lowercased()
        let lowerWindow = (cleanWindow ?? "").lowercased()
        let hostOrFile = summarizeDocumentTarget(documentURL)

        if focusedSubrole == "AXSecureTextField" {
            return "Focused on secure field in \(cleanApp)"
        }

        if focusedSubrole == "AXSearchField"
            || lowerLabel.contains("search")
            || lowerLabel.contains("filter")
            || lowerLabel.contains("find") {
            let scope = cleanWindow ?? hostOrFile ?? cleanApp
            return "Searching or filtering in \(scope)"
        }

        // Detect AI assistant / agent prompt inputs across IDEs, browsers, or chat clients
        let assistantPrompts = ["ask ", "prompt", "composer", "copilot", "claude", "chatgpt", "assistant", "agent"]
        if assistantPrompts.contains(where: { lowerLabel.contains($0) }) {
            let target = cleanLabel ?? cleanWindow ?? cleanApp
            return "Prompting AI assistant (\(shortLabel(target, max: 60)))"
        }

        switch category {
        case .chat:
            if lowerLabel.contains("thread") || lowerWindow.contains("thread") {
                let target = cleanWindow ?? cleanLabel ?? cleanApp
                return "Replying in chat thread · \(shortLabel(target, max: 64))"
            }
            if let label = cleanLabel {
                return "Messaging in \(cleanApp) · \(shortLabel(label, max: 64))"
            }
            if let win = cleanWindow {
                return hasConversationContext
                    ? "Replying in conversation · \(shortLabel(win, max: 64))"
                    : "Messaging in \(shortLabel(win, max: 64))"
            }
            return "Messaging in \(cleanApp)"

        case .email:
            if lowerLabel.contains("subject") {
                return "Writing email subject in \(cleanApp)"
            }
            if lowerWindow.hasPrefix("re:") || lowerLabel.contains("reply") {
                let subj = cleanWindow ?? cleanLabel ?? cleanApp
                return "Replying to email · \(shortLabel(subj, max: 64))"
            }
            if let win = cleanWindow {
                return "Composing email · \(shortLabel(win, max: 64))"
            }
            return "Composing email in \(cleanApp)"

        case .codeEditor:
            if lowerLabel.contains("commit") {
                return "Writing commit message in \(cleanApp)"
            }
            if lowerLabel.contains("chat") || lowerLabel.contains("message") || lowerLabel.contains("reply") {
                return "Messaging in IDE chat · \(cleanApp)"
            }
            let targetFile = hostOrFile ?? cleanWindow
            if hasSelectedText, let targetFile {
                return "Editing selection in \(shortLabel(targetFile, max: 60)) (\(cleanApp))"
            }
            if let targetFile {
                return "Editing code or comments in \(shortLabel(targetFile, max: 60))"
            }
            return "Writing code or technical notes in \(cleanApp)"

        case .browser:
            let site = hostOrFile ?? cleanWindow ?? cleanApp
            if lowerLabel.contains("message") || lowerLabel.contains("reply") || lowerLabel.contains("comment") || lowerLabel.contains("chat") {
                return "Replying in web chat/comment · \(shortLabel(site, max: 60))"
            }
            if let label = cleanLabel {
                return "Typing into \"\(shortLabel(label, max: 44))\" on \(shortLabel(site, max: 44))"
            }
            return "Writing in web app · \(shortLabel(site, max: 64))"

        case .terminal:
            if let win = cleanWindow {
                return "Entering terminal command · \(shortLabel(win, max: 60))"
            }
            return "Entering shell command in \(cleanApp)"

        case .document:
            let doc = hostOrFile ?? cleanWindow ?? cleanLabel
            if let doc {
                return "Writing document/notes · \(shortLabel(doc, max: 64))"
            }
            return "Writing notes in \(cleanApp)"

        case .general:
            if let label = cleanLabel {
                return "Dictating into \"\(shortLabel(label, max: 52))\" (\(cleanApp))"
            }
            if let win = cleanWindow {
                return "Dictating in \(cleanApp) · \(shortLabel(win, max: 56))"
            }
            if hasFocusedValue {
                return "Continuing draft in \(cleanApp)"
            }
            return "Dictating into \(cleanApp)"
        }
    }

    nonisolated private static func summarizeDocumentTarget(_ rawURL: String?) -> String? {
        guard let trimmed = trimmedNonEmpty(rawURL) else { return nil }
        if let url = URL(string: trimmed) {
            if url.isFileURL {
                let last = url.lastPathComponent
                return last.isEmpty ? nil : last
            }
            if let host = url.host, !host.isEmpty {
                return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            }
        }
        if trimmed.contains("/") {
            let last = (trimmed as NSString).lastPathComponent
            if !last.isEmpty && last != "/" {
                return last
            }
        }
        return shortLabel(trimmed, max: 48)
    }

    nonisolated private static func shortLabel(_ text: String, max: Int) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > max, max > 1 else { return singleLine }
        let idx = singleLine.index(singleLine.startIndex, offsetBy: max - 1)
        return String(singleLine[..<idx]) + "…"
    }

    nonisolated private static func matchesAnyKeyword(_ value: String, keywords: [String]) -> Bool {
        keywords.contains { value == $0 || value.contains($0) }
    }

    nonisolated private static let chatBundleIDs: Set<String> = [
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
        "com.anthropic.claudefordesktop",
        "com.openai.chat",
        "Mattermost.Desktop",
        "org.zulip.zulip-electron",
    ]

    nonisolated private static let codeEditorBundleIDs: Set<String> = [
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

    nonisolated private static let browserBundleIDs: Set<String> = [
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

    nonisolated private static let emailBundleIDs: Set<String> = [
        "com.apple.mail",
        "com.microsoft.outlook",
        "com.superhuman.electron",
        "com.superhuman.mail",
        "com.readdle.sparkdesktop",
        "com.readdle.smartemail-mac",
        "com.mimestream.mimestream",
        "org.mozilla.thunderbird",
    ]

    nonisolated private static let terminalBundleIDs: Set<String> = [
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.warp-stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "io.alacritty",
        "com.github.wez.wezterm",
    ]

    nonisolated private static let documentBundleIDs: Set<String> = [
        "notion.id",
        "md.obsidian",
        "com.apple.iwork.pages",
        "com.microsoft.word",
        "net.shinyfrog.bear",
        "com.lukilabs.lukiapp",
        "com.apple.textedit",
        "com.apple.notes",
    ]

    nonisolated private static let chatNameKeywords = [
        "slack", "microsoft teams", "discord", "messages", "telegram", "whatsapp", "signal", "linear", "claude", "chatgpt", "mattermost", "beeper",
    ]
    nonisolated private static let codeEditorNameKeywords = [
        "xcode", "visual studio code", "vs code", "cursor", "zed", "jetbrains",
        "intellij", "pycharm", "webstorm", "clion", "goland", "rustrover", "phpstorm",
        "rubymine", "datagrip", "rider", "android studio", "sublime text", "nova", "windsurf", "orca",
    ]
    nonisolated private static let browserNameKeywords = [
        "safari", "google chrome", "chrome", "arc", "brave", "firefox", "microsoft edge",
        "edge", "orion", "zen browser", "vivaldi",
    ]
    nonisolated private static let emailNameKeywords = [
        "mail", "outlook", "superhuman", "spark", "mimestream", "thunderbird",
    ]
    nonisolated private static let terminalNameKeywords = [
        "terminal", "iterm", "ghostty", "warp", "kitty", "alacritty", "wezterm",
    ]
    nonisolated private static let documentNameKeywords = [
        "notion", "obsidian", "pages", "microsoft word", "bear", "craft", "textedit", "notes",
    ]

    // MARK: - Accessibility Tree Inspection

    private struct WindowMetadata {
        var windowElement: AXUIElement?
        var title: String?
        var documentURL: String?
    }

    private struct TraversalResult {
        var text: String?
        var visitedNodes: Int
        var discoveredURL: String?
    }

    private func readWindowMetadata(appElement: AXUIElement) -> WindowMetadata {
        let windowElement = copyElementAttribute(appElement, attribute: kAXFocusedWindowAttribute)
            ?? copyElementAttribute(appElement, attribute: kAXMainWindowAttribute)
        guard let windowElement else {
            return WindowMetadata()
        }

        let title = Self.trimmedNonEmpty(copyStringAttribute(windowElement, attribute: kAXTitleAttribute))
        let documentURL = readURLOrDocumentAttribute(from: windowElement)
        return WindowMetadata(windowElement: windowElement, title: title, documentURL: documentURL)
    }

    private func readFocusedElementLabel(
        from element: AXUIElement,
        rawValue: String,
        windowTitle: String?
    ) -> String? {
        var candidates: [String?] = [
            copyStringAttribute(element, attribute: kAXPlaceholderValueAttribute),
            copyStringAttribute(element, attribute: kAXDescriptionAttribute),
            copyStringAttribute(element, attribute: kAXTitleAttribute),
        ]

        if let titleElement = copyElementAttribute(element, attribute: kAXTitleUIElementAttribute) {
            candidates.append(copyStringAttribute(titleElement, attribute: kAXValueAttribute))
            candidates.append(copyStringAttribute(titleElement, attribute: kAXTitleAttribute))
        }

        let trimmedRaw = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)

        for candidate in candidates {
            guard let clean = Self.trimmedNonEmpty(candidate), clean.count >= 2 else { continue }
            if !trimmedRaw.isEmpty && clean == trimmedRaw { continue }
            if let windowTitle, clean == windowTitle { continue }
            return Self.shortLabel(clean, max: 140)
        }
        return nil
    }

    private func readURLOrDocumentAttribute(from element: AXUIElement) -> String? {
        if let doc = Self.trimmedNonEmpty(copyStringAttribute(element, attribute: kAXDocumentAttribute)) {
            return doc
        }
        if let urlValue = copyAttributeValue(element, attribute: kAXURLAttribute) {
            if let url = urlValue as? URL {
                return Self.trimmedNonEmpty(url.absoluteString)
            }
            if let str = urlValue as? String {
                return Self.trimmedNonEmpty(str)
            }
        }
        return nil
    }

    private func collectNearbyContext(
        from focusedElement: AXUIElement,
        windowElement: AXUIElement?,
        windowTitle: String?,
        focusedRawValue: String
    ) -> TraversalResult {
        let deadline = CFAbsoluteTimeGetCurrent() + Self.traversalBudgetSeconds
        var visitedNodes = 0
        var seenElements = Set<AXUIElement>()
        seenElements.insert(focusedElement)

        var collectedLines: [String] = []
        var seenLines = Set<String>()
        var totalCollectedChars = 0
        var discoveredURL: String?

        let trimmedFocusedRaw = focusedRawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFocusedRaw.isEmpty {
            seenLines.insert(trimmedFocusedRaw)
        }

        var current: AXUIElement = focusedElement
        for depth in 1...Self.maxAncestorDepth {
            if visitedNodes >= Self.maxTraversalNodes || CFAbsoluteTimeGetCurrent() >= deadline {
                break
            }
            guard let parent = copyElementAttribute(current, attribute: kAXParentAttribute) else {
                break
            }
            let parentRole = copyStringAttribute(parent, attribute: kAXRoleAttribute) ?? ""
            if parentRole == "AXApplication" {
                break
            }

            if discoveredURL == nil && (parentRole == "AXWebArea" || parentRole == "AXWindow") {
                discoveredURL = readURLOrDocumentAttribute(from: parent)
            }

            let initialChildren = sliceRelevantChildren(copyChildren(parent))
            var queue = initialChildren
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
                let subrole = copyStringAttribute(node, attribute: kAXSubroleAttribute) ?? ""
                if subrole == "AXSecureTextField" {
                    continue
                }

                if discoveredURL == nil && role == "AXWebArea" {
                    discoveredURL = readURLOrDocumentAttribute(from: node)
                }

                if let text = extractReadableText(from: node, role: role, windowTitle: windowTitle),
                   !seenLines.contains(text) {
                    seenLines.insert(text)
                    collectedLines.append(text)
                    totalCollectedChars += text.count
                }

                if visitedNodes < Self.maxTraversalNodes {
                    let children = sliceRelevantChildren(copyChildren(node))
                    if !children.isEmpty {
                        queue.append(contentsOf: children)
                    }
                }
            }

            current = parent
            if let windowElement, parent == windowElement {
                break
            }
            if depth >= 3 && totalCollectedChars >= Self.maxConversationContextLength {
                break
            }
        }

        guard !collectedLines.isEmpty else {
            return TraversalResult(text: nil, visitedNodes: visitedNodes, discoveredURL: discoveredURL)
        }
        let joined = collectedLines.joined(separator: "\n")
        let truncated = Self.truncateTail(joined, maxLength: Self.maxConversationContextLength)
        return TraversalResult(text: truncated, visitedNodes: visitedNodes, discoveredURL: discoveredURL)
    }

    private func collectWindowFallbackContext(
        windowElement: AXUIElement,
        windowTitle: String?
    ) -> TraversalResult {
        let deadline = CFAbsoluteTimeGetCurrent() + Self.traversalBudgetSeconds
        var visitedNodes = 0
        var seenElements: Set<AXUIElement> = [windowElement]
        var collectedLines: [String] = []
        var seenLines = Set<String>()
        var discoveredURL: String?

        var queue = sliceRelevantChildren(copyChildren(windowElement))
        var queueIndex = 0

        while queueIndex < queue.count,
              visitedNodes < Self.maxTraversalNodes,
              CFAbsoluteTimeGetCurrent() < deadline {
            let node = queue[queueIndex]
            queueIndex += 1

            if seenElements.contains(node) { continue }
            seenElements.insert(node)
            visitedNodes += 1

            let role = copyStringAttribute(node, attribute: kAXRoleAttribute) ?? ""
            if Self.ignoredChromeRoles.contains(role) { continue }
            if copyStringAttribute(node, attribute: kAXSubroleAttribute) == "AXSecureTextField" { continue }

            if discoveredURL == nil && role == "AXWebArea" {
                discoveredURL = readURLOrDocumentAttribute(from: node)
            }

            if let text = extractReadableText(from: node, role: role, windowTitle: windowTitle),
               !seenLines.contains(text) {
                seenLines.insert(text)
                collectedLines.append(text)
            }

            if visitedNodes < Self.maxTraversalNodes {
                queue.append(contentsOf: sliceRelevantChildren(copyChildren(node)))
            }
        }

        guard !collectedLines.isEmpty else {
            return TraversalResult(text: nil, visitedNodes: visitedNodes, discoveredURL: discoveredURL)
        }
        let joined = collectedLines.joined(separator: "\n")
        return TraversalResult(
            text: Self.truncateTail(joined, maxLength: Self.maxConversationContextLength),
            visitedNodes: visitedNodes,
            discoveredURL: discoveredURL
        )
    }

    /// Keeps chronological order while bounding wide message lists to header items + latest tail items,
    /// ensuring recent chat messages right above the input field are never starved by older history.
    nonisolated public static func selectRelevantChildIndices(
        totalCount: Int,
        headerCount: Int = 2,
        tailCount: Int = 24
    ) -> [Int] {
        guard totalCount > 0 else { return [] }
        let maxKeep = max(1, headerCount + tailCount)
        if totalCount <= maxKeep {
            return Array(0..<totalCount)
        }
        let safeHeader = min(max(0, headerCount), totalCount)
        let tailStart = max(safeHeader, totalCount - max(1, tailCount))
        return Array(0..<safeHeader) + Array(tailStart..<totalCount)
    }

    private func sliceRelevantChildren(_ children: [AXUIElement]) -> [AXUIElement] {
        let indices = Self.selectRelevantChildIndices(
            totalCount: children.count,
            headerCount: Self.maxChildrenHeaderSlice,
            tailCount: Self.maxChildrenTailSlice
        )
        if indices.count == children.count {
            return children
        }
        return indices.map { children[$0] }
    }

    private func extractReadableText(from element: AXUIElement, role: String, windowTitle: String?) -> String? {
        let rawValue = Self.trimmedNonEmpty(copyStringAttribute(element, attribute: kAXValueAttribute))
        let rawTitle = Self.trimmedNonEmpty(copyStringAttribute(element, attribute: kAXTitleAttribute))
        let rawDesc = Self.trimmedNonEmpty(copyStringAttribute(element, attribute: kAXDescriptionAttribute))

        // Combine short speaker/label title with message body when distinct (common in chat rows and form fields).
        if let title = rawTitle,
           let value = rawValue,
           title != value,
           title.count <= 60,
           value.count >= 2,
           title != windowTitle {
            if !value.hasPrefix(title) {
                return "\(title): \(value)"
            }
        }

        let candidates = [rawValue, rawTitle, rawDesc]
        for candidate in candidates {
            guard let trimmed = candidate, trimmed.count >= 2 else { continue }
            if let windowTitle, trimmed == windowTitle { continue }
            if role == "AXHeading" {
                return "[Heading] \(trimmed)"
            }
            return trimmed
        }
        return nil
    }

    // MARK: - Text Excerpt & Truncation Helpers

    nonisolated public static func extractFocusedExcerpt(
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

    nonisolated public static func combineSurroundingContext(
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
            let remaining = maxLength - inputBlock.count - 20
            guard remaining > 40 else {
                return truncateTail(inputBlock, maxLength: maxLength)
            }
            let nearbySlice = truncateTail(nearby, maxLength: remaining)
            return "[Nearby UI / Thread]\n\(nearbySlice)\n\n\(inputBlock)"
        }
    }

    nonisolated public static func truncateTail(_ text: String, maxLength: Int) -> String {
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

    nonisolated private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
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
