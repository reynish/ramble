import AppKit
import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class RambleAppRuntime {
    let coordinator: DictationCoordinator
    let hudController: FloatingHUDController

    init() {
        let settings = AppSettingsStore()
        let hotkeyManager = HotkeyManager(
            shortcut: settings.hotkeyShortcut,
            mode: settings.hotkeyMode
        )
        let speechTranscriber = SpeechTranscriber()
        let contextService = ActiveAppContextService()
        let textInserter = TextInsertionService()
        let refinerService = TranscriptRefinerService()

        let historyStore: HistoryStore
        if let diskStore = try? HistoryStore(tursoConfig: settings.tursoSyncConfig) {
            historyStore = diskStore
        } else {
            historyStore = try! HistoryStore(databasePath: ":memory:")
        }

        let hudController = FloatingHUDController()
        let coordinator = DictationCoordinator(
            settings: settings,
            hotkeyManager: hotkeyManager,
            speechTranscriber: speechTranscriber,
            contextService: contextService,
            textInserter: textInserter,
            refinerService: refinerService,
            historyStore: historyStore
        )

        self.hudController = hudController
        self.coordinator = coordinator

        coordinator.onPipelineStateChanged = { [weak coordinator, weak hudController] state in
            hudController?.update(
                state: state,
                targetBundleID: coordinator?.lastCapturedContext.bundleIdentifier,
                onStop: { coordinator?.triggerStopAndProcess() },
                onCancel: { coordinator?.triggerCancelRecording() }
            )
        }

        // Skip global event monitor startup while unit tests host the app binary.
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningTests {
            coordinator.start()
        }
    }

    var menuBarOverrideSymbolName: String? {
        switch coordinator.pipelineState {
        case .recording:
            return "waveform.circle.fill"
        case .transcribing, .refining, .inserting:
            return "sparkles"
        case .error:
            return "exclamationmark.triangle.fill"
        case .idle, .completed:
            return nil
        }
    }
}

@main
struct RambleApp: App {
    @State private var runtime = RambleAppRuntime()

    var body: some Scene {
        Window("Ramble", id: "main") {
            ContentView(coordinator: runtime.coordinator)
        }
        .defaultSize(width: 980, height: 660)

        MenuBarExtra {
            MenuBarContentView(coordinator: runtime.coordinator)
        } label: {
            if let symbolName = runtime.menuBarOverrideSymbolName {
                Label("Ramble", systemImage: symbolName)
            } else {
                Label("Ramble", image: "MenuBarIcon")
            }
        }
        .menuBarExtraStyle(.window)
    }
}
