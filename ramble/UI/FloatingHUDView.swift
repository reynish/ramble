import AppKit
import SwiftUI

/// Non-activating floating pill HUD displaying live dictation pipeline states.
public struct FloatingHUDView: View {
    public let state: PipelineState
    public let targetBundleID: String?
    public let onStopClicked: () -> Void
    public let onCancelClicked: () -> Void

    @Namespace private var glassNamespace

    public init(
        state: PipelineState,
        targetBundleID: String? = nil,
        onStopClicked: @escaping () -> Void,
        onCancelClicked: @escaping () -> Void
    ) {
        self.state = state
        self.targetBundleID = targetBundleID
        self.onStopClicked = onStopClicked
        self.onCancelClicked = onCancelClicked
    }

    public var body: some View {
        Group {
            if state != .idle {
                hudContainer
            } else {
                EmptyView()
            }
        }
        .environment(\.appearsActive, true)
    }

    // MARK: - Container

    @ViewBuilder
    private var hudContainer: some View {
        let cornerRadius: CGFloat = isMultilineState ? 20 : 26
        let pillShape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 10) {
                sizedPillContent
                    .glassEffect(.regular, in: pillShape)
                    .glassEffectID("ramble-hud-pill", in: glassNamespace)
            }
            .padding(24)
            .animation(.spring(response: 0.24, dampingFraction: 0.86), value: statePhaseKey)
        } else {
            sizedPillContent
                .background {
                    pillShape.fill(.regularMaterial)
                }
                .overlay {
                    pillShape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                }
                .padding(0)
                .animation(.spring(response: 0.24, dampingFraction: 0.86), value: statePhaseKey)
        }
    }

    @ViewBuilder
    private var sizedPillContent: some View {
        if case .completed = state {
            stateContent
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .fixedSize()
        } else if isMultilineState {
            stateContent
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(width: 360, alignment: .leading)
                .frame(minHeight: 46)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            stateContent
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .frame(minWidth: 280, maxWidth: 380, minHeight: 46)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch state {
        case .idle:
            EmptyView()

        case .recording(let audioLevel, let partialTranscript, let targetApp):
            recordingView(
                audioLevel: audioLevel,
                partialTranscript: trimmed(partialTranscript),
                targetApp: targetApp
            )

        case .transcribing(let targetApp):
            transcribingView(targetApp: targetApp)

        case .refining(let rawTranscript, let backendName, let targetApp):
            refiningView(
                rawTranscript: trimmed(rawTranscript),
                backendName: backendName,
                targetApp: targetApp
            )

        case .inserting(_, let targetApp):
            insertingView(targetApp: targetApp)

        case .completed:
            completedView

        case .error(let message):
            errorView(message: trimmed(message))
        }
    }

    // MARK: - State Views

    private func recordingView(
        audioLevel: Float,
        partialTranscript: String,
        targetApp: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                PulsingRecordingDot()
                WaveformBarsView(audioLevel: audioLevel)

                if let appName = formattedAppName(targetApp) {
                    AppTargetLabel(appName: appName, bundleID: targetBundleID)
                } else {
                    Text("Listening…")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    HUDCircleButton(
                        kind: .cancel,
                        helpText: "Cancel dictation (Esc)",
                        accessibilityLabel: "Cancel dictation",
                        action: onCancelClicked
                    )

                    HUDCircleButton(
                        kind: .confirm,
                        helpText: "Stop and insert dictation",
                        accessibilityLabel: "Stop dictation",
                        action: onStopClicked
                    )
                }
            }

            if !partialTranscript.isEmpty {
                Text(partialTranscript)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func transcribingView(targetApp: String?) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)

            Text("Transcribing…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let appName = formattedAppName(targetApp) {
                AppTargetLabel(appName: appName, bundleID: targetBundleID)
            }

            Spacer(minLength: 8)

            HUDCircleButton(
                kind: .cancel,
                helpText: "Cancel dictation",
                accessibilityLabel: "Cancel dictation",
                action: onCancelClicked
            )
        }
    }

    private func refiningView(
        rawTranscript: String,
        backendName: String,
        targetApp: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tint)
                    .symbolEffect(.pulse.wholeSymbol)

                Text(refiningTitle(backendName: backendName))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let appName = formattedAppName(targetApp) {
                    AppTargetLabel(appName: appName, bundleID: targetBundleID)
                }

                Spacer(minLength: 8)

                HUDCircleButton(
                    kind: .cancel,
                    helpText: "Cancel dictation",
                    accessibilityLabel: "Cancel dictation",
                    action: onCancelClicked
                )
            }

            if !rawTranscript.isEmpty {
                Text(rawTranscript)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func insertingView(targetApp: String?) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)

            Text("Inserting…")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if let appName = formattedAppName(targetApp) {
                AppTargetLabel(appName: appName, bundleID: targetBundleID)
            }

            Spacer(minLength: 0)
        }
    }

    private var completedView: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.green)

            Text("Inserted")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    private func errorView(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.orange)

            Text(message.isEmpty ? "Dictation failed." : message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)

            HUDCircleButton(
                kind: .cancel,
                helpText: "Dismiss error",
                accessibilityLabel: "Dismiss error",
                action: onCancelClicked
            )
        }
    }

    // MARK: - Helpers

    private var isMultilineState: Bool {
        switch state {
        case .recording(_, let partialTranscript, _):
            return !trimmed(partialTranscript).isEmpty
        case .refining(let rawTranscript, _, _):
            return !trimmed(rawTranscript).isEmpty
        case .error(let message):
            let clean = trimmed(message)
            return clean.contains("\n") || clean.count > 36
        case .idle, .transcribing, .inserting, .completed:
            return false
        }
    }

    private var statePhaseKey: Int {
        switch state {
        case .idle: return 0
        case .recording: return 1
        case .transcribing: return 2
        case .refining: return 3
        case .inserting: return 4
        case .completed: return 5
        case .error: return 6
        }
    }

    private func refiningTitle(backendName: String) -> String {
        let shortName = trimmed(backendName)
        return shortName.isEmpty ? "Refining…" : "Refining with \(shortName)…"
    }

    private func formattedAppName(_ app: String?) -> String? {
        guard let app else { return nil }
        let clean = trimmed(app)
        return clean.isEmpty ? nil : clean
    }

    private func trimmed(_ text: String) -> String {
        guard let first = text.firstIndex(where: { !$0.isWhitespace && !$0.isNewline }),
              let last = text.lastIndex(where: { !$0.isWhitespace && !$0.isNewline }) else {
            return ""
        }
        return String(text[first...last])
    }
}

// MARK: - Target App Chip

private struct AppTargetLabel: View {
    let appName: String
    let bundleID: String?

    var body: some View {
        HStack(spacing: 5) {
            if let icon = Self.resolveAppIcon(bundleID: bundleID, appName: appName) {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 15, height: 15)
            } else {
                Image(systemName: "arrow.up.forward.app.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            Text(appName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(.quaternary)
        )
    }

    private static func resolveAppIcon(bundleID: String?, appName: String) -> NSImage? {
        if let bundleID, !bundleID.isEmpty {
            if let runningIcon = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.icon {
                return runningIcon
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return NSWorkspace.shared.icon(forFile: appURL.path)
            }
        }

        return NSWorkspace.shared.runningApplications
            .first(where: { $0.localizedName == appName })?
            .icon
    }
}

// MARK: - Circular Action Button

private struct HUDCircleButton: View {
    enum Kind {
        case cancel
        case confirm
    }

    let kind: Kind
    let helpText: String
    let accessibilityLabel: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                switch kind {
                case .cancel:
                    Circle()
                        .fill(isHovered ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary))
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)

                case .confirm:
                    Circle()
                        .fill(Color.accentColor.opacity(isHovered ? 0.88 : 1.0))
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 24, height: 24)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Pulsing Recording Indicator

private struct PulsingRecordingDot: View {
    @State private var isPulsing = false

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.red.opacity(0.30))
                .frame(width: 10, height: 10)
                .scaleEffect(isPulsing ? 1.85 : 1.0)
                .opacity(isPulsing ? 0.0 : 0.75)
                .animation(
                    .easeOut(duration: 0.95).repeatForever(autoreverses: false),
                    value: isPulsing
                )

            Circle()
                .fill(Color.red)
                .frame(width: 8, height: 8)
                .scaleEffect(isPulsing ? 1.08 : 0.92)
                .animation(
                    .easeInOut(duration: 0.7).repeatForever(autoreverses: true),
                    value: isPulsing
                )
        }
        .frame(width: 14, height: 14)
        .onAppear {
            isPulsing = true
        }
        .onDisappear {
            isPulsing = false
        }
    }
}

// MARK: - 12-Bar Audio Waveform

private struct WaveformBarsView: View {
    let audioLevel: Float

    private static let barWeights: [Double] = [
        0.34, 0.50, 0.72, 0.90, 1.00, 0.82,
        0.96, 0.86, 0.74, 0.58, 0.44, 0.32,
    ]

    var body: some View {
        PhaseAnimator([0, 1, 2, 3]) { phase in
            HStack(spacing: 2.5) {
                ForEach(0..<Self.barWeights.count, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(barColor(for: index))
                        .frame(width: 2.5, height: barHeight(for: index, phase: phase))
                }
            }
            .frame(height: 18)
        } animation: { _ in
            .easeInOut(duration: 0.16)
        }
        .animation(.easeOut(duration: 0.08), value: audioLevel)
    }

    private func barHeight(for index: Int, phase: Int) -> Double {
        let clamped = Double(min(max(audioLevel, 0), 1))
        let perceptual = clamped > 0.01 ? clamped.squareRoot() : 0.0

        let waveOffset: Double
        if (index + phase).isMultiple(of: 2) {
            waveOffset = 0.10
        } else if (index + phase).isMultiple(of: 3) {
            waveOffset = -0.06
        } else {
            waveOffset = 0.02
        }

        let weighted = max(0.0, Self.barWeights[index] * (perceptual + waveOffset * max(0.2, perceptual)))
        let minHeight = 3.5
        let maxHeight = 18.0
        return min(maxHeight, minHeight + weighted * (maxHeight - minHeight))
    }

    private func barColor(for index: Int) -> Color {
        let clamped = Double(min(max(audioLevel, 0), 1))
        let centerDistance = abs(Double(index) - 5.5) / 5.5
        let baseOpacity = 0.58 + (1.0 - centerDistance) * 0.27
        let activeOpacity = min(0.95, baseOpacity + clamped * 0.25)
        return Color.primary.opacity(activeOpacity)
    }
}
