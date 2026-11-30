import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import Libsql
import Speech
import SwiftUI
import Testing
@testable import ramble

@Suite("Ramble Subsystem & Pipeline Tests")
struct RambleCoreTests {
    // MARK: - Models, Profiles & Rubrics

    @Test func defaultProfilesAndRubricsCoverCoreWorkflows() {
        let profiles = AppWritingProfile.defaults
        #expect(profiles.count == AppCategory.allCases.count)

        let rubrics = EvaluationRubric.defaults
        #expect(rubrics.count >= 5)
        #expect(rubrics.allSatisfy { $0.isEnabled })
    }

    // MARK: - App Classification & Accessibility Task Inference

    @Test @MainActor func classifyKnownMacAppsAccurately() {
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "com.tinyspeck.slackmacgap", appName: "Slack") == .chat)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "com.microsoft.teams2", appName: "Microsoft Teams") == .chat)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "com.apple.dt.Xcode", appName: "Xcode") == .codeEditor)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "com.todesktop.230313mzl4w4u92", appName: "Cursor") == .codeEditor)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "company.thebrowser.Browser", appName: "Arc") == .browser)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "com.apple.mail", appName: "Mail") == .email)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "com.mitchellh.ghostty", appName: "Ghostty") == .terminal)
        #expect(ActiveAppContextService.classifyApp(bundleIdentifier: "notion.id", appName: "Notion") == .document)
    }

    @Test func inferTaskAndTailChildSelectionCaptureMessagingAndEditingTasks() {
        let slackThreadTask = ActiveAppContextService.inferTask(
            category: .chat,
            appName: "Slack",
            windowTitle: "#eng-release — Thread",
            documentURL: nil,
            focusedRole: "AXTextArea",
            focusedSubrole: nil,
            focusedLabel: "Reply to thread",
            hasSelectedText: false,
            hasFocusedValue: false,
            hasConversationContext: true
        )
        #expect(slackThreadTask.contains("Replying in chat thread"))
        #expect(slackThreadTask.contains("#eng-release"))

        let codeSelectionTask = ActiveAppContextService.inferTask(
            category: .codeEditor,
            appName: "Xcode",
            windowTitle: "ramble",
            documentURL: "file:///Users/dev/ramble/ActiveAppContextService.swift",
            focusedRole: "AXTextArea",
            focusedSubrole: nil,
            focusedLabel: nil,
            hasSelectedText: true,
            hasFocusedValue: true,
            hasConversationContext: true
        )
        #expect(codeSelectionTask.contains("Editing selection in ActiveAppContextService.swift"))

        let emailReplyTask = ActiveAppContextService.inferTask(
            category: .email,
            appName: "Mail",
            windowTitle: "Re: Q4 Roadmap",
            documentURL: nil,
            focusedRole: "AXTextArea",
            focusedSubrole: nil,
            focusedLabel: "Message Body",
            hasSelectedText: false,
            hasFocusedValue: false,
            hasConversationContext: true
        )
        #expect(emailReplyTask.contains("Replying to email"))

        // Verify wide chat containers keep header + latest tail messages in chronological order
        let indices = ActiveAppContextService.selectRelevantChildIndices(
            totalCount: 100,
            headerCount: 2,
            tailCount: 10
        )
        #expect(indices == [0, 1, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99])
    }

    // MARK: - Prompt Builder, Rubrics, Feedback Lessons & Fallback Cleanup

    @Test func promptBuilderInjectsContextTaskRubricsAndFeedbackLessons() {
        let context = CapturedAppContext(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            appName: "Slack",
            windowTitle: "#eng-release",
            focusedElementRole: "AXTextArea",
            focusedElementLabel: "Message #eng-release",
            focusedValueExcerpt: "Hey Alice,",
            conversationContext: "Alice: Are we shipping v2.4 today?\nMarcus: Waiting on staging checks.",
            surroundingText: "Alice: Are we shipping v2.4 today?",
            inferredTask: "Messaging in Slack · Message #eng-release",
            accessibilityNodeCount: 42,
            category: .chat
        )
        let profile = AppWritingProfile(
            displayName: "Slack",
            category: .chat,
            styleInstruction: "Keep replies casual and concise.",
            customVocabulary: ["Turso", "libSQL", "Ramble"]
        )
        let rubrics = [
            EvaluationRubric(
                name: "No Email Sign-offs in Chat",
                criteria: "Never append Best regards or Sincerely to Slack messages.",
                targetCategory: .chat,
                weight: 5
            )
        ]
        let feedback = [
            FeedbackExample(
                entryID: UUID(),
                appName: "Slack",
                appBundleID: "com.tinyspeck.slackmacgap",
                appCategory: .chat,
                inferredTask: "Messaging in Slack",
                rawTranscript: "um tell marcus staging looks good",
                modelOutput: "Dear Marcus, Staging looks good. Best regards,",
                rating: .bad,
                feedbackNotes: "Good: spelled Marcus right. Bad: added Dear and Best regards in Slack.",
                correctedOutput: "Staging looks good, Marcus!",
                failedRubrics: ["No Email Sign-offs in Chat (Fail)"]
            )
        ]

        let (system, user) = PromptBuilder.buildPrompts(
            rawTranscript: "um yeah we are shipping lib sql and ramble at 4pm",
            context: context,
            profile: profile,
            rubrics: rubrics,
            feedbackExamples: feedback
        )

        #expect(system.contains("Keep replies casual and concise."))
        #expect(system.contains("DETECTED USER TASK: Messaging in Slack · Message #eng-release"))
        #expect(system.contains("Turso, libSQL, Ramble"))
        #expect(system.contains("No Email Sign-offs in Chat"))
        #expect(system.contains("LEARNED USER FEEDBACK FROM PAST RUNS"))
        #expect(system.contains("Good: spelled Marcus right. Bad: added Dear and Best regards in Slack."))
        #expect(system.contains("Preferred output: \"Staging looks good, Marcus!\""))
        #expect(user.contains("#eng-release"))
        #expect(user.contains("Message #eng-release"))
        #expect(user.contains("<application_ui_and_thread_context>\nAlice: Are we shipping v2.4 today?"))
        #expect(user.contains("<focused_input_draft>\nHey Alice,\n</focused_input_draft>"))
        #expect(user.contains("<raw_dictation>\num yeah we are shipping lib sql and ramble at 4pm\n</raw_dictation>"))
    }

    @Test func heuristicFallbackRemovesFillersAndRespectsTerminalRule() {
        let prose = PromptBuilder.heuristicFallbackCleanup("um, hello world, uh how are you", category: .chat)
        #expect(prose == "Hello world, how are you.")

        let shellCmd = PromptBuilder.heuristicFallbackCleanup("um git status --short", category: .terminal)
        #expect(shellCmd == "Git status --short")
        #expect(!shellCmd.hasSuffix("."))
    }

    // MARK: - Remote URL Normalization

    @Test func remoteRefinerNormalizesOllamaAndCloudURLs() throws {
        let refiner = RemoteAPIRefiner()

        let bareOllama = AIBackendConfig(
            name: "Ollama",
            kind: .customServer,
            baseURL: "localhost:11434/",
            model: "llama3.2"
        )
        let normalizedOllama = try refiner.normalizedBaseURL(for: bareOllama)
        #expect(normalizedOllama.absoluteString == "http://localhost:11434/v1")

        let kimi = AIBackendConfig(
            name: "Kimi",
            kind: .cloudAPI,
            cloudPreset: .moonshotKimi,
            baseURL: "https://api.moonshot.ai/v1/chat/completions",
            model: "kimi-k2-0711-preview"
        )
        let normalizedKimi = try refiner.normalizedBaseURL(for: kimi)
        #expect(normalizedKimi.absoluteString == "https://api.moonshot.ai/v1")
    }

    // MARK: - Embeddings, Schema Migration & Feedback Vector Store

    @Test func embeddingServiceProducesNormalized512Vector() {
        let service = EmbeddingService()
        let vec = service.embed(text: "Schedule engineering design review with Sarah tomorrow afternoon.")
        #expect(vec.count == 512)

        let normSq = vec.reduce(0.0) { $0 + Double($1 * $1) }
        #expect(abs(normSq - 1.0) < 1e-3)

        let literal = EmbeddingService.vectorLiteral(vec)
        #expect(literal.hasPrefix("["))
        #expect(literal.hasSuffix("]"))
    }

    @Test @MainActor func historyStoreSavesRichContextEvaluationsAndRetrievesFeedback() throws {
        let store = try HistoryStore(databasePath: ":memory:")

        let e1 = DictationEntry(
            createdAt: Date(timeIntervalSince1970: 1_700_000_100),
            rawTranscript: "um deploy kubernetes cluster to staging",
            refinedText: "Deploy the Kubernetes cluster to staging.",
            appBundleID: "com.tinyspeck.slackmacgap",
            appName: "Slack",
            appCategory: .chat,
            windowTitle: "#infra",
            focusedElementRole: "AXTextArea",
            focusedElementLabel: "Message #infra",
            inferredTask: "Messaging in Slack · Message #infra",
            conversationContext: "DevOps Bot: Staging deploy window open.\nNina: Can someone roll out k8s?",
            surroundingContext: "Nina: Can someone roll out k8s?",
            accessibilityNodeCount: 54,
            appliedProfileName: "Chat & Messaging",
            appliedRubricNames: ["Tone & App Register", "Thread Continuity"],
            backendName: "Claude CLI",
            modelName: "haiku",
            durationSeconds: 3.5
        )
        let e2 = DictationEntry(
            createdAt: Date(timeIntervalSince1970: 1_700_000_200),
            rawTranscript: "uh pick up groceries milk eggs sourdough bread",
            refinedText: "Pick up groceries: milk, eggs, and sourdough bread.",
            appBundleID: "com.apple.Notes",
            appName: "Notes",
            appCategory: .document,
            windowTitle: "Shopping List",
            inferredTask: "Writing document/notes · Shopping List",
            backendName: "Ollama",
            modelName: "llama3.2",
            durationSeconds: 4.0
        )

        try store.save(entry: e1)
        try store.save(entry: e2)

        let eval1 = RunEvaluation(
            entryID: e1.id,
            rating: .mixed,
            feedbackNotes: "Good: capitalized Kubernetes properly. Bad: keep #infra replies lowercase and ultra-short.",
            correctedOutput: "deploying Kubernetes cluster to staging now",
            rubricGrades: [
                RubricEvaluationItem(rubricID: UUID(), rubricName: "Tone & App Register", grade: .partial),
                RubricEvaluationItem(rubricID: UUID(), rubricName: "Context Terms & Proper Nouns", grade: .pass),
            ],
            applyToFutureRuns: true
        )
        try store.saveEvaluation(eval1, for: e1)

        let recent = try store.fetchRecent(limit: 10, category: nil)
        #expect(recent.count == 2)
        let loadedE1 = try #require(recent.first(where: { $0.id == e1.id }))
        #expect(loadedE1.focusedElementLabel == "Message #infra")
        #expect(loadedE1.inferredTask == "Messaging in Slack · Message #infra")
        #expect(loadedE1.conversationContext?.contains("Nina: Can someone roll out k8s?") == true)
        #expect(loadedE1.accessibilityNodeCount == 54)
        #expect(loadedE1.appliedRubricNames == ["Tone & App Register", "Thread Continuity"])
        #expect(loadedE1.evaluation?.rating == .mixed)
        #expect(loadedE1.evaluation?.correctedOutput == "deploying Kubernetes cluster to staging now")

        // Keyword search should also match conversation_context
        let threadMatches = try store.searchKeyword(query: "Nina", limit: 10, category: nil)
        #expect(threadMatches.count == 1)
        #expect(threadMatches.first?.id == e1.id)

        let semanticMatches = try store.searchSemantic(query: "kubernetes infrastructure deployment", limit: 2, category: nil)
        #expect(!semanticMatches.isEmpty)
        #expect(semanticMatches.first?.id == e1.id)
        #expect(semanticMatches.first?.evaluation?.feedbackNotes.contains("lowercase") == true)

        // Retrieve relevant feedback for a new Slack #infra dictation
        let newSlackContext = CapturedAppContext(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            appName: "Slack",
            windowTitle: "#infra",
            inferredTask: "Messaging in Slack · Message #infra",
            category: .chat
        )
        let lessons = try store.fetchRelevantFeedback(
            rawTranscript: "um roll back staging kubernetes pod",
            context: newSlackContext,
            limit: 4
        )
        #expect(lessons.count == 1)
        #expect(lessons.first?.entryID == e1.id)
        #expect(lessons.first?.failedRubrics == ["Tone & App Register (Partial)"])
        #expect(lessons.first?.passedRubrics == ["Context Terms & Proper Nouns"])

        let stats = try store.computeStats()
        #expect(stats.totalEntries == 2)
        #expect(stats.evaluatedEntries == 1)
        #expect(stats.activeFeedbackLessons == 1)

        try store.deleteEvaluation(entryID: e1.id)
        #expect(try store.computeStats().evaluatedEntries == 0)

        try store.delete(id: e1.id)
        #expect(try store.fetchRecent(limit: 10, category: nil).count == 1)

        try store.clearAll()
        #expect(try store.fetchRecent(limit: 10, category: nil).isEmpty)
    }

    @Test @MainActor func historyStoreMigratesLegacyV1DatabaseWithoutDataLoss() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ramble-migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbPath = tempDir.appendingPathComponent("legacy_v1.db").path
        do {
            let legacyDB = try Database(dbPath)
            let conn = try legacyDB.connect()
            try conn.executeBatch("""
            CREATE TABLE dictation_entries (
                row_id INTEGER PRIMARY KEY AUTOINCREMENT,
                id TEXT NOT NULL UNIQUE,
                created_at REAL NOT NULL,
                raw_transcript TEXT NOT NULL,
                refined_text TEXT NOT NULL,
                app_bundle_id TEXT,
                app_name TEXT,
                app_category TEXT NOT NULL,
                window_title TEXT,
                surrounding_context TEXT,
                backend_name TEXT NOT NULL,
                model_name TEXT NOT NULL,
                duration_seconds REAL NOT NULL,
                word_count INTEGER NOT NULL,
                embedding F32_BLOB(512)
            );
            """)
            let vecLiteral = EmbeddingService.vectorLiteral(EmbeddingService().embed(text: "Legacy message"))
            _ = try conn.execute(
                """
                INSERT INTO dictation_entries (
                    id, created_at, raw_transcript, refined_text, app_bundle_id, app_name,
                    app_category, window_title, surrounding_context, backend_name, model_name,
                    duration_seconds, word_count, embedding
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, vector32(?))
                """,
                [
                    "30000000-0000-0000-0000-000000000099",
                    1_700_000_000.0,
                    "um legacy test",
                    "Legacy test.",
                    "com.tinyspeck.slackmacgap",
                    "Slack",
                    "chat",
                    "#general",
                    "Old thread context",
                    "Ollama",
                    "llama3.2",
                    2.5,
                    2,
                    vecLiteral,
                ]
            )
        }

        let migratedStore = try HistoryStore(databasePath: dbPath)
        let fetched = try migratedStore.fetchRecent(limit: 10, category: nil)
        #expect(fetched.count == 1)
        #expect(fetched.first?.refinedText == "Legacy test.")
        #expect(fetched.first?.surroundingContext == "Old thread context")
    }

    // MARK: - End-to-End Coordinator Pipeline & Feedback Loop

    @Test @MainActor func coordinatorEndToEndFeedbackLoopFeedsFutureRuns() async throws {
        let suiteName = "com.ramble.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettingsStore(defaults: defaults)
        let hotkey = MockHotkeyMonitor()
        let speech = MockSpeechTranscriber(transcriptToReturn: "um hey team let's ship v2 today")
        let slackContext = CapturedAppContext(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            appName: "Slack",
            windowTitle: "#general",
            focusedElementRole: "AXTextArea",
            focusedElementLabel: "Message #general",
            conversationContext: "Bob: Ready for release?\nAlice: Just waiting on sign-off.",
            surroundingText: "Bob: Ready for release?\nAlice: Just waiting on sign-off.",
            inferredTask: "Messaging in Slack · Message #general",
            accessibilityNodeCount: 31,
            category: .chat
        )
        let contextSvc = MockContextService(context: slackContext)
        let inserter = MockTextInserter()
        let refiner = MockTranscriptRefiner(refinedResult: "Hey team, let's ship v2 today!")
        let store = try HistoryStore(databasePath: ":memory:")

        let coordinator = DictationCoordinator(
            settings: settings,
            hotkeyManager: hotkey,
            speechTranscriber: speech,
            contextService: contextSvc,
            textInserter: inserter,
            refinerService: refiner,
            historyStore: store,
            pasteboard: NSPasteboard.withUniqueName()
        )

        coordinator.start()
        #expect(hotkey.isMonitoring)

        // Run #1
        await coordinator.runSimulatedDictation(
            rawText: "um hey team let's ship v2 today",
            context: slackContext
        )

        #expect(coordinator.historyEntries.count == 1)
        let firstEntry = try #require(coordinator.historyEntries.first)
        #expect(firstEntry.inferredTask == "Messaging in Slack · Message #general")
        #expect(firstEntry.conversationContext?.contains("Bob: Ready for release?") == true)
        #expect(!refiner.lastRubrics.isEmpty)
        #expect(refiner.lastFeedbackExamples.isEmpty)

        // User submits plain-text evaluation on Run #1
        let evaluation = RunEvaluation(
            entryID: firstEntry.id,
            rating: .mixed,
            feedbackNotes: "Good: natural tone. Bad: drop exclamation marks in #general announcements.",
            correctedOutput: "Hey team, let's ship v2 today.",
            applyToFutureRuns: true
        )
        coordinator.saveEvaluation(evaluation, for: firstEntry)
        #expect(coordinator.stats.activeFeedbackLessons == 1)
        #expect(coordinator.feedbackExamples.count == 1)

        // Run #2 in Slack should automatically receive the saved feedback lesson!
        refiner.refinedResult = "Hey team, v2 is live now."
        await coordinator.runSimulatedDictation(
            rawText: "um hey team v2 is live now",
            context: slackContext
        )

        #expect(refiner.lastFeedbackExamples.count == 1)
        #expect(refiner.lastFeedbackExamples.first?.feedbackNotes.contains("drop exclamation marks") == true)
        let secondEntry = try #require(coordinator.historyEntries.first)
        #expect(secondEntry.appliedFeedbackCount == 1)

        // Test review filters
        coordinator.selectedReviewFilter = .evaluated
        coordinator.reloadHistory()
        #expect(coordinator.historyEntries.count == 1)
        #expect(coordinator.historyEntries.first?.id == firstEntry.id)

        coordinator.selectedReviewFilter = .all
        coordinator.reloadHistory()
        #expect(coordinator.historyEntries.count == 2)

        // Test promoting feedback note to AppWritingProfile
        coordinator.promoteFeedbackToProfileRule("Avoid exclamation marks in release announcements", for: firstEntry)
        let updatedProfile = try #require(settings.profile(for: slackContext))
        #expect(updatedProfile.styleInstruction.contains("Avoid exclamation marks in release announcements"))
    }

    // MARK: - Views & Floating HUD Smoke Tests

    @Test @MainActor func historyAndRubricsViewsRenderCleanly() throws {
        let suiteName = "com.ramble.ui-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let coordinator = DictationCoordinator(
            settings: AppSettingsStore(defaults: defaults),
            hotkeyManager: MockHotkeyMonitor(),
            speechTranscriber: MockSpeechTranscriber(transcriptToReturn: "test"),
            contextService: MockContextService(context: CapturedAppContext(appName: "Slack", category: .chat)),
            textInserter: MockTextInserter(),
            refinerService: MockTranscriptRefiner(refinedResult: "Test."),
            historyStore: try HistoryStore(databasePath: ":memory:")
        )

        let historyHost = NSHostingView(rootView: HistoryDashboardView(coordinator: coordinator))
        #expect(historyHost.fittingSize.width > 0)

        let rubricsHost = NSHostingView(rootView: RubricsTuningView(coordinator: coordinator))
        #expect(rubricsHost.fittingSize.width > 0)
    }

    @Test @MainActor func hudControllerLifecycleAndShadowConfiguration() throws {
        let hud = FloatingHUDController()
        defer { hud.hide() }

        #expect(hud.isVisible == false)

        hud.update(
            state: .recording(
                audioLevel: 0.5,
                partialTranscript: "",
                targetApp: "QuickTime Player"
            ),
            targetBundleID: "com.apple.QuickTimePlayerX",
            onStop: {},
            onCancel: {}
        )

        #expect(hud.isVisible == true)
        #expect(hud.currentPanelFrame != nil)

        if #available(macOS 26.0, *) {
            #expect(hud.panelHasWindowShadow == false)
        }

        hud.update(
            state: .recording(
                audioLevel: 0.7,
                partialTranscript: "This is a live multiline dictation transcript check",
                targetApp: "QuickTime Player"
            ),
            targetBundleID: "com.apple.QuickTimePlayerX",
            onStop: {},
            onCancel: {}
        )
        let multilineFrame = try #require(hud.currentPanelFrame)
        #expect(multilineFrame.width > 0)
        #expect(multilineFrame.height > 0)

        hud.update(state: .completed(refinedText: "Done"), onStop: {}, onCancel: {})
        let compactFrame = try #require(hud.currentPanelFrame)
        #expect(hud.isVisible == true)
        #expect(compactFrame.width > 0)
        #expect(compactFrame.height > 0)

        hud.update(state: .idle, onStop: {}, onCancel: {})
        #expect(hud.isVisible == false)
    }

    @Test @MainActor func hudControllerPipelineStatesAndExplicitHide() throws {
        let hud = FloatingHUDController()
        defer { hud.hide() }

        let activeStates: [PipelineState] = [
            .transcribing(targetApp: "Slack"),
            .refining(rawTranscript: "um deploy staging build", backendName: "Ollama", targetApp: "Slack"),
            .inserting(refinedText: "Deploy staging build.", targetApp: "Slack"),
            .error("Microphone permission required")
        ]

        for state in activeStates {
            hud.update(state: state, targetBundleID: "com.tinyspeck.slackmacgap", onStop: {}, onCancel: {})
            #expect(hud.isVisible == true)
            let frame = try #require(hud.currentPanelFrame)
            #expect(frame.width > 0)
            #expect(frame.height > 0)
        }

        hud.hide()
        #expect(hud.isVisible == false)
    }

    @Test @MainActor func floatingHUDViewInitializesAndTriggersCallbacks() {
        var stopCount = 0
        var cancelCount = 0

        let defaultBundleView = FloatingHUDView(
            state: .idle,
            onStopClicked: { stopCount += 1 },
            onCancelClicked: { cancelCount += 1 }
        )
        #expect(defaultBundleView.state == .idle)
        #expect(defaultBundleView.targetBundleID == nil)

        let recordingView = FloatingHUDView(
            state: .recording(audioLevel: 0.4, partialTranscript: "Testing HUD", targetApp: "Notes"),
            targetBundleID: "com.apple.Notes",
            onStopClicked: { stopCount += 1 },
            onCancelClicked: { cancelCount += 1 }
        )
        #expect(recordingView.targetBundleID == "com.apple.Notes")
        let recordingHost = NSHostingView(rootView: recordingView)
        #expect(recordingHost.fittingSize.width > 0)

        recordingView.onStopClicked()
        recordingView.onCancelClicked()
        #expect(stopCount == 1)
        #expect(cancelCount == 1)

        let completedView = FloatingHUDView(
            state: .completed(refinedText: "Done"),
            onStopClicked: {},
            onCancelClicked: {}
        )
        let completedHost = NSHostingView(rootView: completedView)
        #expect(completedHost.fittingSize.width > 0)
    }

    // MARK: - Continuous Speech & Pause Resilience

    @Test func speechAccumulatorPreservesUtterancesAcrossSealedOnDevicePauses() {
        var acc = SpeechTranscriptAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        acc.apply(RecognitionUpdate(
            transcript: "Hey team let's ship the release",
            firstSegmentTimestamp: 0.2,
            endSegmentTimestamp: 1.8,
            isUtteranceSealed: false,
            receivedAt: t0
        ))
        // On-device recognizer seals utterance during a 2s pause
        acc.apply(RecognitionUpdate(
            transcript: "Hey team, let's ship the release.",
            firstSegmentTimestamp: 0.2,
            endSegmentTimestamp: 1.8,
            isUtteranceSealed: true,
            receivedAt: t0.addingTimeInterval(1.5)
        ))
        #expect(acc.combinedTranscript == "Hey team, let's ship the release.")

        // User resumes speaking after pause; on-device recognizer resets bestTranscription
        acc.apply(RecognitionUpdate(
            transcript: "I",
            firstSegmentTimestamp: 0.0,
            endSegmentTimestamp: 0.2,
            isUtteranceSealed: false,
            receivedAt: t0.addingTimeInterval(2.6)
        ))
        acc.apply(RecognitionUpdate(
            transcript: "I also updated the migration notes",
            firstSegmentTimestamp: 0.0,
            endSegmentTimestamp: 2.1,
            isUtteranceSealed: true,
            receivedAt: t0.addingTimeInterval(4.5)
        ))
        #expect(acc.combinedTranscript == "Hey team, let's ship the release. I also updated the migration notes")

        // Second pause followed by third utterance and empty final callback
        acc.apply(RecognitionUpdate(
            transcript: "Thanks everyone.",
            firstSegmentTimestamp: 0.0,
            endSegmentTimestamp: 1.0,
            isUtteranceSealed: true,
            isFinal: true,
            receivedAt: t0.addingTimeInterval(7.0)
        ))
        acc.apply(RecognitionUpdate(
            transcript: "",
            isFinal: true,
            receivedAt: t0.addingTimeInterval(7.1)
        ))

        #expect(acc.combinedTranscript == "Hey team, let's ship the release. I also updated the migration notes Thanks everyone.")
    }

    @Test func speechAccumulatorPreservesUtterancesOnTimelineJumpAndUnsealedPauseReset() {
        var timelineAcc = SpeechTranscriptAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        timelineAcc.apply(RecognitionUpdate(
            transcript: "First paragraph before thinking pause",
            firstSegmentTimestamp: 0.3,
            endSegmentTimestamp: 2.4,
            isUtteranceSealed: false,
            receivedAt: t0
        ))
        // Timestamp jumps past previous end timestamp even without sealed flag
        timelineAcc.apply(RecognitionUpdate(
            transcript: "and here is the second part",
            firstSegmentTimestamp: 4.9,
            endSegmentTimestamp: 6.5,
            isUtteranceSealed: false,
            receivedAt: t0.addingTimeInterval(4.6)
        ))
        #expect(timelineAcc.combinedTranscript == "First paragraph before thinking pause and here is the second part")

        // Fallback when both confidence == 0 and segment timestamps reset to 0 after a pause,
        // even when consecutive sentences start with the same word ("I").
        var unsealedAcc = SpeechTranscriptAccumulator()
        unsealedAcc.apply(RecognitionUpdate(
            transcript: "I agree",
            firstSegmentTimestamp: 0.0,
            endSegmentTimestamp: 0.0,
            isUtteranceSealed: false,
            receivedAt: t0
        ))
        unsealedAcc.apply(RecognitionUpdate(
            transcript: "I",
            firstSegmentTimestamp: 0.0,
            endSegmentTimestamp: 0.0,
            isUtteranceSealed: false,
            receivedAt: t0.addingTimeInterval(1.5)
        ))
        unsealedAcc.apply(RecognitionUpdate(
            transcript: "I think we are ready",
            firstSegmentTimestamp: 0.0,
            endSegmentTimestamp: 0.0,
            isUtteranceSealed: false,
            isFinal: true,
            receivedAt: t0.addingTimeInterval(2.4)
        ))
        #expect(unsealedAcc.combinedTranscript == "I agree I think we are ready")
    }

    @Test func speechAccumulatorRevisesHypothesesInPlaceWithoutDuplication() {
        var acc = SpeechTranscriptAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Immediate inverse-text-normalization shrinking word count ("three hundred" -> "300")
        acc.apply(RecognitionUpdate(
            transcript: "three hundred",
            firstSegmentTimestamp: 0.2,
            endSegmentTimestamp: 0.9,
            receivedAt: t0
        ))
        acc.apply(RecognitionUpdate(
            transcript: "300",
            firstSegmentTimestamp: 0.2,
            endSegmentTimestamp: 0.9,
            receivedAt: t0.addingTimeInterval(0.15)
        ))
        #expect(acc.combinedTranscript == "300")

        // Delayed ITN / punctuation revision sharing prefix ("300 twenty five" -> "300 25.")
        acc.apply(RecognitionUpdate(
            transcript: "300 twenty five",
            firstSegmentTimestamp: 0.2,
            endSegmentTimestamp: 1.6,
            receivedAt: t0.addingTimeInterval(0.6)
        ))
        acc.apply(RecognitionUpdate(
            transcript: "300 25.",
            firstSegmentTimestamp: 0.2,
            endSegmentTimestamp: 1.6,
            isFinal: true,
            receivedAt: t0.addingTimeInterval(1.8)
        ))
        #expect(acc.combinedTranscript == "300 25.")

        // Whole-task stitched finalization after an earlier intra-task commit does not duplicate
        var stitchedAcc = SpeechTranscriptAccumulator()
        stitchedAcc.apply(RecognitionUpdate(
            transcript: "Hello world.",
            firstSegmentTimestamp: 0.1,
            endSegmentTimestamp: 1.0,
            isUtteranceSealed: true,
            receivedAt: t0
        ))
        stitchedAcc.apply(RecognitionUpdate(
            transcript: "How are you",
            firstSegmentTimestamp: 2.5,
            endSegmentTimestamp: 3.3,
            isUtteranceSealed: false,
            receivedAt: t0.addingTimeInterval(2.5)
        ))
        stitchedAcc.apply(RecognitionUpdate(
            transcript: "Hello world. How are you?",
            firstSegmentTimestamp: 0.1,
            endSegmentTimestamp: 3.4,
            isUtteranceSealed: true,
            isFinal: true,
            receivedAt: t0.addingTimeInterval(3.6)
        ))
        #expect(stitchedAcc.combinedTranscript == "Hello world. How are you?")
    }

    @Test func speechAccumulatorMaintainsTranscriptAcrossExtendedSessionRollovers() {
        var acc = SpeechTranscriptAccumulator()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Segment 1 (~50s)
        acc.apply(RecognitionUpdate(transcript: "Segment one before rollover.", isFinal: true, receivedAt: t0))
        acc.commitCurrentTask()

        // Segment 2 ends with silence timeout (no speech spoken during long pause)
        acc.commitCurrentTask()
        #expect(acc.combinedTranscript == "Segment one before rollover.")

        // Segment 3 (~50s) with an internal pause reset
        acc.apply(RecognitionUpdate(
            transcript: "Segment three part A.",
            isUtteranceSealed: true,
            receivedAt: t0.addingTimeInterval(65)
        ))
        acc.apply(RecognitionUpdate(
            transcript: "Segment three part B.",
            isUtteranceSealed: true,
            isFinal: true,
            receivedAt: t0.addingTimeInterval(95)
        ))
        acc.commitCurrentTask()

        // Segment 4 active tail
        acc.apply(RecognitionUpdate(
            transcript: "Final closing sentence.",
            isFinal: true,
            receivedAt: t0.addingTimeInterval(120)
        ))

        #expect(
            acc.combinedTranscript ==
            "Segment one before rollover. Segment three part A. Segment three part B. Final closing sentence."
        )
    }

    @Test func audioBufferRouterQueuesClonedFramesDuringRollover() throws {
        let router = SpeechTranscriber.AudioBufferRouter()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let reusableTapBuffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 256))
        reusableTapBuffer.frameLength = 256

        let samples = try #require(reusableTapBuffer.floatChannelData?[0])
        for i in 0..<256 {
            samples[i] = 0.25
        }

        router.beginBufferingForInitialSegment()
        router.append(reusableTapBuffer)

        // Mutate original tap buffer to verify router cloned the underlying audio samples
        for i in 0..<256 {
            samples[i] = 0.0
        }
        #expect(router.pendingBufferCountForTesting == 1)

        let cloned = try #require(SpeechTranscriber.AudioBufferRouter.clonePCMBuffer(reusableTapBuffer))
        #expect(cloned.frameLength == 256)

        let req = SFSpeechAudioBufferRecognitionRequest()
        router.activate(req)
        #expect(router.pendingBufferCountForTesting == 0)

        let outgoing = router.beginRollover()
        #expect(outgoing === req)

        router.append(reusableTapBuffer)
        #expect(router.pendingBufferCountForTesting == 1)

        router.stop()
        #expect(router.pendingBufferCountForTesting == 0)
    }
}

// MARK: - Test Doubles

@MainActor
private final class MockHotkeyMonitor: HotkeyMonitoring {
    var shortcut: HotkeyShortcut = .defaultRightOption
    var mode: HotkeyMode = .pushToTalk
    var isMonitoring: Bool = false
    var lastSyncedActiveState: Bool = false
    var onRecordingStartRequested: (() -> Void)?
    var onRecordingStopRequested: (() -> Void)?
    var onRecordingCancelRequested: (() -> Void)?

    func startMonitoring() { isMonitoring = true }
    func stopMonitoring() { isMonitoring = false }
    func syncRecordingState(isActive: Bool) { lastSyncedActiveState = isActive }
}

@MainActor
private final class MockSpeechTranscriber: SpeechTranscribing {
    var isRecording: Bool = false
    var onPartialTranscript: ((String) -> Void)?
    var onAudioLevel: ((Float) -> Void)?
    let transcriptToReturn: String

    init(transcriptToReturn: String) {
        self.transcriptToReturn = transcriptToReturn
    }

    func requestPermissions() async -> Bool { true }
    func startRecording(localeIdentifier: String) async throws { isRecording = true }
    func stopRecording() async throws -> String {
        isRecording = false
        return transcriptToReturn
    }
    func cancelRecording() { isRecording = false }
}

@MainActor
private final class MockContextService: ContextCapturing {
    var isAccessibilityTrusted: Bool = true
    let context: CapturedAppContext

    init(context: CapturedAppContext) {
        self.context = context
    }

    func promptForAccessibilityPermission() {}
    func captureActiveContext() -> CapturedAppContext { context }
}

@MainActor
private final class MockTextInserter: TextInserting {
    private(set) var insertedTexts: [String] = []

    func insertText(_ text: String, into context: CapturedAppContext) async throws -> Bool {
        insertedTexts.append(text)
        return true
    }
}

nonisolated private final class MockTranscriptRefiner: TranscriptRefining, @unchecked Sendable {
    var refinedResult: String
    private(set) var lastRubrics: [EvaluationRubric] = []
    private(set) var lastFeedbackExamples: [FeedbackExample] = []

    init(refinedResult: String) {
        self.refinedResult = refinedResult
    }

    func refine(
        rawTranscript: String,
        context: CapturedAppContext,
        profile: AppWritingProfile?,
        rubrics: [EvaluationRubric],
        feedbackExamples: [FeedbackExample],
        backend: AIBackendConfig,
        useFallbackCleanupOnFailure: Bool
    ) async throws -> String {
        lastRubrics = rubrics
        lastFeedbackExamples = feedbackExamples
        return refinedResult
    }

    func testConnection(backend: AIBackendConfig) async -> ConnectionTestResult {
        ConnectionTestResult(succeeded: true, latencyMilliseconds: 12, message: "OK", discoveredModels: ["mock-1"])
    }
}
