import SwiftUI
import WatchKit
import OpenKineticCore
import OpenMotraDomain

private let defaultFallbackExerciseID = "machine_chest_press"

private struct WatchPrimaryDoubleTapModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(watchOS 11.0, *) {
            content.handGestureShortcut(.primaryAction)
        } else {
            content
        }
    }
}

private enum WatchCrownFocus {
    case reps
    case weight
}

/// Shared Digital Crown + stepper load editor for OpenMotra Watch.
/// Uses delta-based Crown stepping so clamping `reps` to `1...100` never creates a dead zone.
private struct WatchSetLoadEditor<Header: View, Footer: View>: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    let exerciseDef: ExerciseDefinition?
    @Binding var reps: Int
    @Binding var weightKg: Double
    @ViewBuilder let header: () -> Header
    @ViewBuilder let footer: () -> Footer

    @State private var crownFocus: WatchCrownFocus = .reps
    @State private var crownStep: Double = 0

    var body: some View {
        let isDBPerHand = exerciseDef?.isPerHandDumbbell(mode: manager.preferences.dumbbellDisplayMode) ?? false
        let unitLabel = manager.weightUnit.unitSuffix(isPerHandDumbbell: isDBPerHand)

        ScrollView {
            VStack(spacing: 8) {
                header()

                WatchCrownStepperRow(
                    valueText: "\(reps)",
                    unitLabel: "REPS",
                    isFocused: crownFocus == .reps,
                    onFocus: { crownFocus = .reps },
                    onMinus: { reps = max(1, reps - 1) },
                    onPlus: { reps = min(100, reps + 1) }
                )

                WatchCrownStepperRow(
                    valueText: manager.weightUnit.formattedGroupedValue(weightKg),
                    unitLabel: unitLabel,
                    isFocused: crownFocus == .weight,
                    onFocus: { crownFocus = .weight },
                    onMinus: {
                        weightKg = manager.weightUnit.stepWeightKg(from: weightKg, deltaSteps: -1, equipment: exerciseDef?.equipment)
                    },
                    onPlus: {
                        weightKg = manager.weightUnit.stepWeightKg(from: weightKg, deltaSteps: 1, equipment: exerciseDef?.equipment)
                    }
                )

                footer()
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
            .focusable(true)
            .digitalCrownRotation(
                Binding(
                    get: { crownStep },
                    set: { newVal in
                        let delta = Int(newVal.rounded()) - Int(crownStep.rounded())
                        crownStep = newVal
                        guard delta != 0 else { return }
                        if crownFocus == .reps {
                            reps = max(1, min(100, reps + delta))
                        } else {
                            weightKg = manager.weightUnit.stepWeightKg(
                                from: weightKg,
                                deltaSteps: Double(delta),
                                equipment: exerciseDef?.equipment
                            )
                        }
                    }
                ),
                from: -500,
                through: 500,
                by: 1,
                sensitivity: .medium,
                isContinuous: false,
                isHapticFeedbackEnabled: true
            )
        }
    }
}

/// OpenMotra Watch Set Confirmation Sheet:
/// - Glanceable Full-Bleed Emerald `Logged: Set N` banner with top-left pencil to edit
/// - Tapping pencil opens `✓ Set N` editor with `< Exercise >` quick-swap chevrons,
/// `...` menu, Digital Crown stepper rows, and Double-Tap confirm
struct WatchConfirmSetSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    let detection: CompletedSetDetection

    @State private var isEditingDetails: Bool = false
    @State private var confirmExerciseID: String = defaultFallbackExerciseID
    @State private var predictionIndex: Int = 0
    @State private var confirmReps: Int = 8
    @State private var weightKg: Double = 60.0
    @State private var setType: SetType = .working
    @State private var showSwapSheet = false
    @State private var swapSearchText = ""

    private var candidateIDs: [String] {
        let ids = detection.topPredictions.map(\.exerciseID)
        return ids.isEmpty ? [confirmExerciseID] : ids
    }

    var body: some View {
        let selectedDef = manager.catalog.exercise(id: confirmExerciseID)
        let setNum = manager.completedSetsCount(for: confirmExerciseID) + 1
        let isDBPerHand = selectedDef?.isPerHandDumbbell(mode: manager.preferences.dumbbellDisplayMode) ?? false

        NavigationStack {
            Group {
                if isEditingDetails {
                    editorContent(selectedDef: selectedDef, setNum: setNum)
                } else {
                    emeraldLoggedBanner(selectedDef: selectedDef, setNum: setNum, isDBPerHand: isDBPerHand)
                }
            }
            .interactiveDismissDisabled(true)
            .onAppear {
                let exID = detection.primaryExerciseID ?? defaultFallbackExerciseID
                confirmExerciseID = exID
                predictionIndex = 0
                confirmReps = max(1, min(100, detection.repCount))
                weightKg = manager.suggestedWeightKg(for: exID)
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("--preview-confirm-edit") {
                    isEditingDetails = true
                }
                #endif
            }
            .sheet(isPresented: $showSwapSheet) {
                NavigationStack {
                    List {
                        if detection.topPredictions.count > 1 && swapSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Section("Suggestions") {
                                ForEach(Array(detection.topPredictions.prefix(3))) { pred in
                                    let name = manager.catalog.exercise(id: pred.exerciseID)?.name ?? pred.exerciseID
                                    Button(name) {
                                        confirmExerciseID = pred.exerciseID
                                        weightKg = manager.suggestedWeightKg(for: pred.exerciseID)
                                        showSwapSheet = false
                                    }
                                    .font(.caption)
                                }
                            }
                        }
                        Section("All") {
                            ForEach(manager.catalog.search(query: swapSearchText).prefix(60)) { ex in
                                Button(ex.name) {
                                    confirmExerciseID = ex.id
                                    weightKg = manager.suggestedWeightKg(for: ex.id)
                                    showSwapSheet = false
                                }
                                .font(.caption)
                            }
                        }
                    }
                    .searchable(text: $swapSearchText)
                    .navigationTitle("Swap")
                }
            }
        }
    }

 /// Full-Bleed Emerald `Logged: Set N` banner.
    private func emeraldLoggedBanner(
        selectedDef: ExerciseDefinition?,
        setNum: Int,
        isDBPerHand: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(WatchMotraPalette.green)
                Text("Logged: Set \(setNum)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(WatchMotraPalette.green)
            }
            .padding(.top, 2)

            Text("\(confirmReps) \(confirmReps == 1 ? "Rep" : "Reps")")
                .font(.system(size: 31, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(manager.weightUnit.formattedLoad(weightKg, isPerHandDumbbell: isDBPerHand))
                .font(.system(size: 31, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(WatchMotraPalette.green)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(selectedDef?.name ?? confirmExerciseID)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(2)
                .padding(.top, 2)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button {
                    manager.pendingDetection = nil
                    WKInterfaceDevice.current().play(.click)
                    dismiss()
                } label: {
                    Text("Ignore")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(Color.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    manager.confirmDetectedSet(
                        exerciseID: confirmExerciseID,
                        weightKg: weightKg,
                        reps: confirmReps,
                        setType: setType
                    )
                } label: {
                    Text("Done")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(WatchMotraPalette.accentInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(WatchMotraPalette.green, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .modifier(WatchPrimaryDoubleTapModifier())
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isEditingDetails = true
                    }
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .tint(Color.white.opacity(0.18))
            }
        }
        .containerBackground(WatchMotraPalette.emeraldGradient, for: .navigation)
    }

 /// Set Editor with `< Exercise >` quick-swap & `...` menu.
    private func editorContent(selectedDef: ExerciseDefinition?, setNum: Int) -> some View {
        WatchSetLoadEditor(
            exerciseDef: selectedDef,
            reps: $confirmReps,
            weightKg: $weightKg
        ) {
            HStack(spacing: 4) {
                if candidateIDs.count > 1 {
                    Button {
                        predictionIndex = (predictionIndex - 1 + candidateIDs.count) % candidateIDs.count
                        confirmExerciseID = candidateIDs[predictionIndex]
                        weightKg = manager.suggestedWeightKg(for: confirmExerciseID)
                        WKInterfaceDevice.current().play(.click)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(WatchMotraPalette.subtleInk)
                            .frame(width: 26, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    showSwapSheet = true
                } label: {
                    Text(selectedDef?.name ?? confirmExerciseID)
                        .font(.system(size: 17.5, weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.80)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if candidateIDs.count > 1 {
                    Button {
                        predictionIndex = (predictionIndex + 1) % candidateIDs.count
                        confirmExerciseID = candidateIDs[predictionIndex]
                        weightKg = manager.suggestedWeightKg(for: confirmExerciseID)
                        WKInterfaceDevice.current().play(.click)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(WatchMotraPalette.subtleInk)
                            .frame(width: 26, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.bottom, 2)
        } footer: {
            Button {
                manager.confirmDetectedSet(
                    exerciseID: confirmExerciseID,
                    weightKg: weightKg,
                    reps: confirmReps,
                    setType: setType
                )
            } label: {
                Text("Confirm")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(WatchMotraPalette.accentInk)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(WatchMotraPalette.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .modifier(WatchPrimaryDoubleTapModifier())
            .padding(.top, 2)
        }
        .navigationTitle("✓ Set \(setNum)")
        .navigationBarTitleDisplayMode(.inline)
        .containerBackground(Color.black, for: .navigation)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    manager.pendingDetection = nil
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .tint(WatchMotraPalette.darkControlCircle)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSwapSheet = true
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
                .tint(WatchMotraPalette.darkControlCircle)
            }
        }
    }
}

private struct WatchCrownStepperRow: View {
    let valueText: String
    let unitLabel: String
    let isFocused: Bool
    let onFocus: () -> Void
    let onMinus: () -> Void
    let onPlus: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onMinus) {
                Image(systemName: "minus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(WatchMotraPalette.darkControlCircle, in: Circle())
            }
            .buttonStyle(.plain)

            Button(action: onFocus) {
                VStack(spacing: 1) {
                    Text(valueText)
                        .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(unitLabel)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isFocused ? WatchMotraPalette.lilacText : WatchMotraPalette.subtleInk)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(WatchMotraPalette.darkSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(isFocused ? WatchMotraPalette.purple : .clear, lineWidth: 1.5)
                )
            }
            .buttonStyle(.plain)

            Button(action: onPlus) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(WatchMotraPalette.darkControlCircle, in: Circle())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - Auto-Detection Mode Sheet (3 Modes matching Real Motra)

struct WatchAutoDetectionModeSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(AutoDetectionMode.allCases) { mode in
                    Button {
                        manager.setAutoDetectionMode(mode)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.displayName)
                                    .font(.caption.bold())
                                Text(mode.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if manager.autoDetectionMode == mode {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(WatchMotraPalette.purple)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Auto-Detect")
        }
    }
}

// MARK: - In-Workout / Launcher Watch Settings Sheet

struct WatchInWorkoutSettingsSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    let showWaterLock: Bool

    var body: some View {
        NavigationStack {
            List {
                Section("Detection") {
                    ForEach(AutoDetectionMode.allCases) { mode in
                        Button {
                            manager.setAutoDetectionMode(mode)
                        } label: {
                            HStack {
                                Text(mode.displayName).font(.caption2.bold())
                                Spacer()
                                if manager.autoDetectionMode == mode {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(WatchMotraPalette.purple)
                                }
                            }
                        }
                    }
                }

                Section("Workout") {
                    Toggle("Rest Haptics", isOn: Binding(
                        get: { manager.preferences.restSoundAndHaptics },
                        set: { manager.updateRestHapticsEnabled($0) }
                    ))
                    .font(.caption2)

                    if showWaterLock {
                        Button {
                            WKInterfaceDevice.current().enableWaterLock()
                            dismiss()
                        } label: {
                            Label("Water Lock", systemImage: "drop.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(.cyan)
                        }
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}

// MARK: - Add Exercise Sheet

struct WatchAddExerciseSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private let popularIDs = [
        "machine_tricep_press", "preacher_curl", "cable_v_handle_seated_row",
        "machine_chest_press", "lat_pulldown", "dumbbell_bicep_curl",
        "barbell_bench_press", "barbell_back_squat"
    ]

    private var matchingExercises: [ExerciseDefinition] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            let pop = popularIDs.compactMap { manager.catalog.exercise(id: $0) }
            return pop.isEmpty ? Array(manager.catalog.allExercises.prefix(20)) : pop
        }
        return Array(manager.catalog.search(query: q).prefix(40))
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Exercises") {
                    ForEach(matchingExercises) { ex in
                        Button {
                            manager.addOrLockExercise(ex)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ex.name).font(.caption.bold())
                                Text(ex.primaryMuscles.map(\.displayName).joined(separator: ", "))
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle("Add Exercise")
        }
    }
}

// MARK: - Exercise Sets Sheet & Digital Crown Set Editor

struct WatchExerciseSetsSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    let exerciseID: String
    let exerciseName: String
    @State private var editingSet: WorkoutSetLog?

    var body: some View {
        let allSets = manager.loggedExercises.first(where: { $0.exerciseID == exerciseID })?.sets ?? []
        let doneSets = allSets.filter(\.isCompleted)
        let def = manager.catalog.exercise(id: exerciseID)
        let isDBPerHand = def?.isPerHandDumbbell(mode: manager.preferences.dumbbellDisplayMode) ?? false

        NavigationStack {
            List {
                if doneSets.isEmpty {
                    Text("No completed sets yet").font(.caption2).foregroundStyle(.secondary)
                } else {
                    ForEach(doneSets) { set in
                        Button {
                            editingSet = set
                        } label: {
                            HStack {
                                Text("Set \(set.setIndex)").font(.caption2)
                                if set.setType != .working {
                                    Text(set.setType.shortLabel)
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(WatchMotraPalette.amber)
                                }
                                Spacer()
                                Text("\(manager.weightUnit.formattedLoad(set.weightKg, isPerHandDumbbell: isDBPerHand)) × \(set.reps)")
                                    .font(.caption2.bold().monospacedDigit())
                            }
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) {
                                manager.deleteLoggedSet(exerciseID: exerciseID, setID: set.id)
                            }
                        }
                    }
                }
                Button("Add Set") {
                    manager.logQuickManualSet(
                        exerciseID: exerciseID,
                        weightKg: manager.suggestedWeightKg(for: exerciseID),
                        reps: manager.suggestedReps(for: exerciseID)
                    )
                }
                .foregroundStyle(WatchMotraPalette.purple)
            }
            .navigationTitle(exerciseName)
            .sheet(item: $editingSet) { set in
                WatchEditSetSheet(exerciseID: exerciseID, set: set)
                    .environment(manager)
            }
        }
    }
}

private struct WatchEditSetSheet: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.dismiss) private var dismiss
    let exerciseID: String
    let set: WorkoutSetLog

    @State private var reps: Int = 10
    @State private var weightKg: Double = 60
    @State private var setType: SetType = .working

    var body: some View {
        let def = manager.catalog.exercise(id: exerciseID)

        NavigationStack {
            WatchSetLoadEditor(
                exerciseDef: def,
                reps: $reps,
                weightKg: $weightKg
            ) {
                EmptyView()
            } footer: {
                HStack(spacing: 4) {
                    ForEach([SetType.warmup, SetType.working, SetType.dropset, SetType.failure], id: \.self) { t in
                        Button {
                            setType = t
                        } label: {
                            Text(t.shortLabel)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(setType == t ? WatchMotraPalette.accentInk : .white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(setType == t ? WatchMotraPalette.accent : Color.white.opacity(0.12), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button("Save") {
                    manager.updateLoggedSet(exerciseID: exerciseID, setID: set.id, weightKg: weightKg, reps: reps, setType: setType)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(WatchMotraPalette.purple)
            }
            .navigationTitle("Set \(set.setIndex)")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .interactiveDismissDisabled(true)
            .onAppear {
                reps = max(1, min(100, set.reps))
                weightKg = set.weightKg
                setType = set.setType
            }
        }
    }
}
