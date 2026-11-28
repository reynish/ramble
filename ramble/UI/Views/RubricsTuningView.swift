import AppKit
import Foundation
import SwiftUI

public struct RubricsTuningView: View {
    @Bindable public var coordinator: DictationCoordinator

    @State private var selectedRubricID: UUID?
    @State private var showAddRubricSheet: Bool = false
    @State private var showResetConfirmation: Bool = false

    public init(coordinator: DictationCoordinator) {
        self.coordinator = coordinator
    }

    private var globalRubrics: [EvaluationRubric] {
        coordinator.settings.evaluationRubrics.filter {
            $0.targetCategory == nil && ($0.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    private var scopedRubrics: [EvaluationRubric] {
        coordinator.settings.evaluationRubrics.filter {
            $0.targetCategory != nil || !($0.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    private var selectedRubricIndex: Int? {
        guard let id = selectedRubricID else {
            return coordinator.settings.evaluationRubrics.indices.first
        }
        return coordinator.settings.evaluationRubrics.firstIndex(where: { $0.id == id })
            ?? coordinator.settings.evaluationRubrics.indices.first
    }

    public var body: some View {
        HSplitView {
            rubricsListPane
                .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let index = selectedRubricIndex {
                        rubricEditorCard(index: index)
                    }
                    learnedFeedbackMemoryCard
                }
                .padding(20)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 680, minHeight: 460)
        .onAppear {
            if selectedRubricID == nil {
                selectedRubricID = coordinator.settings.evaluationRubrics.first?.id
            }
        }
        .sheet(isPresented: $showAddRubricSheet) {
            AddRubricSheet { newRubric in
                coordinator.settings.upsertRubric(newRubric)
                selectedRubricID = newRubric.id
            }
        }
        .confirmationDialog(
            "Reset Evaluation Rubrics to Defaults?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Rubrics", role: .destructive) {
                coordinator.settings.resetDefaultRubrics()
                selectedRubricID = coordinator.settings.evaluationRubrics.first?.id
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores the built-in quality rubrics and removes custom rubrics. Saved run evaluations are preserved.")
        }
    }

    // MARK: - Left Rubrics List

    private var rubricsListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Evaluation Rubrics")
                    .font(.headline)
                Spacer()
                Button {
                    showAddRubricSheet = true
                } label: {
                    Label("Add Rubric", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            List(selection: $selectedRubricID) {
                Section("Global Rubrics (All Apps)") {
                    ForEach(globalRubrics) { rubric in
                        rubricRow(rubric)
                            .tag(rubric.id)
                    }
                }

                Section("Category & App-Specific Rubrics") {
                    if scopedRubrics.isEmpty {
                        Text("No category or app-scoped rubrics yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(scopedRubrics) { rubric in
                            rubricRow(rubric)
                                .tag(rubric.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)

            Divider()

            HStack {
                Text("\(coordinator.settings.evaluationRubrics.filter(\.isEnabled).count) active")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Reset Defaults") {
                    showResetConfirmation = true
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func rubricRow(_ rubric: EvaluationRubric) -> some View {
        HStack(spacing: 8) {
            Image(systemName: rubric.isEnabled ? "checkmark.seal.fill" : "seal")
                .foregroundStyle(rubric.isEnabled ? .blue : .secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(rubric.name)
                    .font(.callout)
                    .foregroundStyle(rubric.isEnabled ? .primary : .secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(rubric.scopeLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text("· P\(rubric.weight)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            if !rubric.isEnabled {
                Text("Off")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - Right Rubric Editor

    private func rubricEditorCard(index: Int) -> some View {
        let rubric = coordinator.settings.evaluationRubrics[index]
        let binding = Binding(
            get: {
                guard coordinator.settings.evaluationRubrics.indices.contains(index) else {
                    return rubric
                }
                return coordinator.settings.evaluationRubrics[index]
            },
            set: { updated in
                guard coordinator.settings.evaluationRubrics.indices.contains(index) else { return }
                coordinator.settings.evaluationRubrics[index] = updated
            }
        )

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(rubric.name.isEmpty ? "Untitled Rubric" : rubric.name)
                        .font(.title3.weight(.semibold))
                    Text("Scope: \(rubric.scopeLabel) · Injected into AI cleanup prompts and shown in per-run evaluations")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("Enabled", isOn: binding.isEnabled)
                    .toggleStyle(.switch)

                Button(role: .destructive) {
                    let id = rubric.id
                    coordinator.settings.deleteRubric(id: id)
                    selectedRubricID = coordinator.settings.evaluationRubrics.first?.id
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(coordinator.settings.evaluationRubrics.count <= 1)
                .help("Delete rubric")
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Rubric Name")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)
                    TextField("e.g. Casual Chat Brevity", text: binding.name)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Category Scope")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)
                    Picker("Category Scope", selection: binding.targetCategory) {
                        Text("All App Categories").tag(AppCategory?.none)
                        Divider()
                        ForEach(AppCategory.allCases) { category in
                            Label(category.displayName, systemImage: category.symbolName)
                                .tag(Optional(category))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240, alignment: .leading)
                }

                GridRow {
                    Text("Bundle Filter")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)
                    TextField(
                        "Optional bundle ID (e.g. com.tinyspeck.slackmacgap)",
                        text: Binding(
                            get: { binding.wrappedValue.bundleIdentifier ?? "" },
                            set: { newVal in
                                let trimmed = newVal.trimmingCharacters(in: .whitespacesAndNewlines)
                                binding.wrappedValue.bundleIdentifier = trimmed.isEmpty ? nil : trimmed
                            }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                }

                GridRow {
                    Text("Priority Weight")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 120, alignment: .leading)
                    Picker("Priority Weight", selection: binding.weight) {
                        ForEach(1...5, id: \.self) { level in
                            Text("\(level) / 5").tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Evaluation Criteria (instruction enforced during refinement & reviewed on runs)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextEditor(text: binding.criteria)
                    .font(.callout)
                    .frame(height: 88)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Learned Feedback Memory Card

    private var learnedFeedbackMemoryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Label("Learned Feedback Memory (\(coordinator.feedbackExamples.count))", systemImage: "brain.head.profile")
                        .font(.subheadline.weight(.semibold))
                    Text("Plain-text evaluations and corrections saved from History runs. Ramble retrieves matching lessons automatically using 512-dim vector similarity + app affinity.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if coordinator.feedbackExamples.isEmpty {
                Text("No run feedback recorded yet. Open History & Search, pick any dictation run, and write plain-text feedback about what worked or needed improvement.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            } else {
                VStack(spacing: 8) {
                    ForEach(coordinator.feedbackExamples) { example in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: example.rating.symbolName)
                                .foregroundStyle(
                                    example.rating == .good
                                        ? .green
                                        : (example.rating == .mixed ? .orange : .red)
                                )
                                .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text(example.appName ?? example.appCategory.displayName)
                                        .font(.caption.weight(.semibold))
                                    if let task = example.inferredTask, !task.isEmpty {
                                        Text("· \(task)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(example.createdAt, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }

                                if !example.feedbackNotes.isEmpty {
                                    Text(example.feedbackNotes)
                                        .font(.callout)
                                        .textSelection(.enabled)
                                }

                                if let corrected = example.correctedOutput, !corrected.isEmpty {
                                    Text("Preferred output: \"\(corrected)\"")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.green)
                                        .lineLimit(2)
                                }

                                if !example.failedRubrics.isEmpty {
                                    Text("Flagged rubrics: \(example.failedRubrics.joined(separator: ", "))")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }

                            Button(role: .destructive) {
                                coordinator.deleteEvaluation(for: example.entryID)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .help("Remove feedback lesson")
                        }
                        .padding(10)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(.quaternary, lineWidth: 1)
                        )
                    }
                }
            }
        }
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct AddRubricSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onCreate: (EvaluationRubric) -> Void

    @State private var name: String = ""
    @State private var criteria: String = ""
    @State private var targetCategory: AppCategory? = nil
    @State private var bundleIdentifier: String = ""
    @State private var weight: Int = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("New Evaluation Rubric")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button("Cancel") { dismiss() }
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("e.g. Preserve Bullet Lists", text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                GridRow {
                    Text("Category Scope")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("Category Scope", selection: $targetCategory) {
                        Text("All App Categories").tag(AppCategory?.none)
                        Divider()
                        ForEach(AppCategory.allCases) { category in
                            Label(category.displayName, systemImage: category.symbolName)
                                .tag(Optional(category))
                        }
                    }
                    .labelsHidden()
                }

                GridRow {
                    Text("Bundle ID (Optional)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("e.g. com.tinyspeck.slackmacgap", text: $bundleIdentifier)
                        .textFieldStyle(.roundedBorder)
                        .font(.callout.monospaced())
                }

                GridRow {
                    Text("Priority Weight")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("Weight", selection: $weight) {
                        ForEach(1...5, id: \.self) { level in
                            Text("\(level) / 5").tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Criteria")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextEditor(text: $criteria)
                    .font(.callout)
                    .frame(height: 90)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.quaternary, lineWidth: 1)
                    )
            }

            HStack {
                Spacer()
                Button("Add Rubric") {
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanCriteria = criteria.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanBundle = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                    let rubric = EvaluationRubric(
                        name: cleanName,
                        criteria: cleanCriteria,
                        targetCategory: targetCategory,
                        bundleIdentifier: cleanBundle.isEmpty ? nil : cleanBundle,
                        weight: weight,
                        isEnabled: true
                    )
                    onCreate(rubric)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || criteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
