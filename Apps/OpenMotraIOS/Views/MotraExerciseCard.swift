import SwiftUI
import OpenMotraDomain

/// OpenMotra Active Workout Exercise Card:
/// Borderless `groupedPrimary` card (`22pt`), boxed tappable cells (`groupedSecondary`),
/// orange `WU` warmup badge, soft-blue full-row highlight on next active set,
/// pastel-green rounded-square checkmarks, Berry Smart Weight pill, and `+ Add Set` + Trends button.
struct MotraExerciseCard: View {
    @Environment(OpenMotraAppState.self) private var appState
    let exerciseLog: WorkoutExerciseLog
    let isExpanded: Bool
    let hasNextExercise: Bool
    let isLinkedWithPrevious: Bool
    let onToggleExpand: () -> Void
    let onOpenPlateCalc: (Double) -> Void
    let onOpenTrends: (ExerciseDefinition) -> Void
    var onShowUndo: ((String, @escaping () -> Void) -> Void)? = nil

    private enum SecondaryColumnMode: String, CaseIterable {
        case prev = "Prev"
        case rest = "Rest"
        case effort = "Effort"
    }

    @State private var showSwapSheet = false
    @State private var showNotesField = false
    @State private var noteDraft = ""
    @State private var columnMode: SecondaryColumnMode = .prev
    @State private var inlineEditingSet: WorkoutSetLog?

    var body: some View {
        let def = appState.catalog.exercise(id: exerciseLog.exerciseID)
        let smart = def.map {
            AdaptiveWorkoutPlanner.suggestSmartWeight(
                for: $0,
                history: appState.sessions,
                gym: appState.activeGym,
                progressionStyle: appState.preferences.progressionStyle,
                enabled: appState.preferences.smartWeightsEnabled
            )
        }
        let completedCount = exerciseLog.sets.filter(\.isCompleted).count
        let firstIncomplete = exerciseLog.sets.first(where: { !$0.isCompleted })
        let showSmartPill: Bool = {
            guard appState.preferences.smartWeightsEnabled,
                  let incSet = firstIncomplete,
                  let rec = smart,
                  rec.previousBest1RMKg != nil else { return false }
            return rec.recommendedWeightKg > 0 && abs(rec.recommendedWeightKg - incSet.weightKg) >= 0.4
        }()

        VStack(alignment: .leading, spacing: 0) {
            if isLinkedWithPrevious {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                    Text("Superset")
                }
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(MotraTheme.berry)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(MotraTheme.berrySoft, in: Capsule())
                .padding(.horizontal, 14)
                .padding(.top, 10)
            }

 // Header Row (expand button and ellipsis Menu are siblings, never nested!)
            HStack(spacing: 8) {
                Button(action: onToggleExpand) {
                    HStack(spacing: 12) {
                        ExerciseThumbnail(exercise: def, size: 48)
                        VStack(alignment: .leading, spacing: isExpanded ? 0 : 6) {
                            Text(exerciseLog.exerciseName)
                                .font(.subheadline.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .lineLimit(1)
                            if !isExpanded {
                                SetProgressPills(completedCount: completedCount, totalCount: exerciseLog.sets.count)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Menu {
                    if let def {
                        Button {
                            onOpenTrends(def)
                        } label: {
                            Label("Trends", systemImage: "chart.bar.fill")
                        }
                    }
                    if def?.equipment == .barbell || def?.equipment == .trapBar || def?.equipment == .smithMachine {
                        Button {
                            onOpenPlateCalc(exerciseLog.sets.last?.weightKg ?? 60)
                        } label: {
                            Label("Plate Calculator", systemImage: "circle.grid.2x1.fill")
                        }
                    }
                    if hasNextExercise {
                        Button {
                            appState.toggleSupersetWithNext(exerciseID: exerciseLog.exerciseID)
                        } label: {
                            Label("Superset", systemImage: "link")
                        }
                    }
                    Button {
                        appState.insertWarmupSets(for: exerciseLog.exerciseID)
                    } label: {
                        Label("Add Warm-Up", systemImage: "flame.fill")
                    }
                    if def != nil {
                        Button {
                            showSwapSheet = true
                        } label: {
                            Label("Swap Exercise", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    Button {
                        noteDraft = exerciseLog.notes ?? ""
                        if !isExpanded {
                            onToggleExpand()
                            showNotesField = true
                        } else {
                            showNotesField.toggle()
                        }
                    } label: {
                        Label("Note", systemImage: "note.text")
                    }
                    Button(role: .destructive) {
                        appState.removeExerciseFromActiveWorkout(exerciseID: exerciseLog.exerciseID)
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
            }
            .padding(14)

            if isExpanded {
                if showNotesField || !(exerciseLog.notes ?? "").isEmpty {
                    TextField("Add note...", text: $noteDraft)
                        .font(.caption)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                        .onAppear { noteDraft = exerciseLog.notes ?? "" }
                        .onChange(of: noteDraft) { _, val in
                            appState.updateExerciseNotes(exerciseID: exerciseLog.exerciseID, notes: val)
                        }
                }

 // 5-Column Header: Set | Prev/Rest/Effort ⌄ | Reps | kg/lb | ✓
                HStack(spacing: 6) {
                    Text("Set")
                        .frame(width: 40, alignment: .center)
                    Button {
                        let all = SecondaryColumnMode.allCases
                        let nextIdx = ((all.firstIndex(of: columnMode) ?? 0) + 1) % all.count
                        columnMode = all[nextIdx]
                    } label: {
                        HStack(spacing: 3) {
                            Text(columnMode.rawValue)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(MotraTheme.groupedSecondary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .center)

                    Text("Reps")
                        .frame(width: 64, alignment: .center)
                    Text(appState.preferredUnit.label)
                        .frame(width: 68, alignment: .center)
                    Image(systemName: "checkmark")
                        .font(.caption2.bold())
                        .frame(width: 44, alignment: .center)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(MotraTheme.secondaryLabel)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

 // Set rows with ergonomic 44pt cells & accent active-row highlight
                VStack(spacing: 6) {
                    ForEach(exerciseLog.sets) { set in
                        let isActiveNext = (firstIncomplete?.id == set.id)
                        setRow(set: set, def: def, isActiveNext: isActiveNext)
                    }
                }

                if showSmartPill, let incSet = firstIncomplete, let rec = smart {
                    HStack {
                        Spacer()
                        Button {
                            let prevWeights = Dictionary(uniqueKeysWithValues: exerciseLog.sets.map { ($0.id, $0.weightKg) })
                            let exID = exerciseLog.exerciseID
                            appState.applySmartWeight(exerciseID: exID, weightKg: rec.recommendedWeightKg)
                            onShowUndo?("Applied \(appState.preferredUnit.formatted(rec.recommendedWeightKg))") {
                                for (sid, oldKg) in prevWeights {
                                    appState.updateSet(exerciseID: exID, setID: sid, weightKg: oldKg)
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10, weight: .bold))
                                Text("\(appState.preferredUnit.formatted(incSet.weightKg)) → \(appState.preferredUnit.formatted(rec.recommendedWeightKg))")
                                    .font(.caption.bold().monospacedDigit())
                            }
                            .foregroundStyle(MotraTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(MotraTheme.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(MotraTheme.accent.opacity(0.35), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                }

 // Bottom row: full capsule `+ Add Set` + circular Trends icon
                HStack(spacing: 10) {
                    Button {
                        appState.addEmptySet(to: exerciseLog.exerciseID)
                    } label: {
                        Label("Add Set", systemImage: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MotraTheme.primaryLabel)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(MotraTheme.groupedSecondary, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if let def {
                        Button {
                            onOpenTrends(def)
                        } label: {
                            Image(systemName: "chart.bar.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                                .frame(width: 44, height: 44)
                                .background(MotraTheme.groupedSecondary, in: Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
            }
        }
        .motraCard(radius: 22)
        .sheet(isPresented: $showSwapSheet) {
            if let def {
                SwapExerciseSheet(current: def)
                    .environment(appState)
            }
        }
    }

    private func setRow(set: WorkoutSetLog, def: ExerciseDefinition?, isActiveNext: Bool) -> some View {
        let repLabel: String = {
            if let dur = set.durationSeconds, dur > 0 && set.reps == 0 {
                return "\(Int(dur))s"
            }
            return "\(set.reps)"
        }()
        let rawWeight = appState.preferredUnit.formattedGroupedValue(set.weightKg)
        let isDB = def?.equipment == .dumbbell && appState.preferences.dumbbellDisplayMode == .perHand && set.weightKg > 0
        let weightLabel = isDB ? "\(rawWeight)×2" : rawWeight
        let secondaryLabel: String = {
            switch columnMode {
            case .prev:
                return appState.previousSetSummary(exerciseID: exerciseLog.exerciseID, setIndex: set.setIndex)
            case .rest:
                return MotraTheme.formatRestClock(set.restSeconds)
            case .effort:
                return set.rpe.map { "\(Int($0.rounded()))" } ?? "-"
            }
        }()

        return HStack(spacing: 6) {
 // Set type / index cell
            Button {
                let all = SetType.allCases
                let next = all[((all.firstIndex(of: set.setType) ?? 0) + 1) % all.count]
                appState.updateSet(exerciseID: exerciseLog.exerciseID, setID: set.id, setType: next)
            } label: {
                HStack(spacing: 2) {
                    Text(set.setType == .working ? "\(set.setIndex)" : set.setType.shortLabel)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(setBadgeColor(for: set.setType))
                    if set.detectedAutomatically {
                        MotraWaveIcon(color: MotraTheme.motraBlue, height: 9)
                    }
                }
                .frame(width: 40, height: 44)
                .background(cellFill(isActiveNext: isActiveNext), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

 // Prev / Rest / Effort cell
            Button {
                inlineEditingSet = set
            } label: {
                Text(secondaryLabel)
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(columnMode == .prev ? MotraTheme.secondaryLabel : MotraTheme.primaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(cellFill(isActiveNext: isActiveNext), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

 // Reps cell
            Button {
                inlineEditingSet = set
            } label: {
                Text(repLabel)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .frame(width: 64, height: 44)
                    .background(cellFill(isActiveNext: isActiveNext), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

 // Weight cell
            Button {
                inlineEditingSet = set
            } label: {
                Text(weightLabel)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: 68, height: 44)
                    .background(cellFill(isActiveNext: isActiveNext), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

 // Ergonomic 44x44 checkmark button with Undo toast on completion
            Button {
                let wasCompleted = set.isCompleted
                let exID = exerciseLog.exerciseID
                let sid = set.id
                appState.toggleSetCompleted(exerciseID: exID, setID: sid)
                if !wasCompleted {
                    let msg = "Logged \(appState.preferredUnit.formatted(set.weightKg)) × \(set.reps)"
                    onShowUndo?(msg) {
                        appState.toggleSetCompleted(exerciseID: exID, setID: sid)
                    }
                }
            } label: {
                Image(systemName: "checkmark")
                    .font(.subheadline.bold())
                    .foregroundStyle(set.isCompleted ? Color(red: 0.03, green: 0.08, blue: 0.05) : MotraTheme.tertiaryLabel)
                    .frame(width: 44, height: 44)
                    .background(
                        set.isCompleted ? MotraTheme.green : cellFill(isActiveNext: isActiveNext),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(set.isCompleted ? MotraTheme.greenSoft : (isActiveNext ? MotraTheme.activeRowBlue : Color.clear))
        .popover(isPresented: Binding(
            get: { inlineEditingSet?.id == set.id },
            set: { if !$0 { inlineEditingSet = nil } }
        )) {
            InlineSetEditorPopover(
                exerciseID: exerciseLog.exerciseID,
                equipment: def?.equipment,
                set: set
            ) {
                inlineEditingSet = nil
            }
            .environment(appState)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func cellFill(isActiveNext: Bool) -> Color {
        isActiveNext ? MotraTheme.groupedPrimary : MotraTheme.groupedSecondary
    }

    private func setBadgeColor(for type: SetType) -> Color {
        switch type {
        case .warmup: return MotraTheme.restOrange
        case .dropset: return MotraTheme.berry
        case .failure: return MotraTheme.heartRed
        case .working: return MotraTheme.primaryLabel
        }
    }
}

private struct InlineSetEditorPopover: View {
    @Environment(OpenMotraAppState.self) private var appState
    let exerciseID: String
    let equipment: EquipmentType?
    let set: WorkoutSetLog
    let onClose: () -> Void

    @State private var weightText = ""
    @State private var repsText = ""
    @State private var restSeconds: Int = 90
    @State private var rpe: Int? = nil

    var body: some View {
        let unit = appState.preferredUnit

        VStack(spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(unit.label.uppercased()).font(.system(size: 10, weight: .bold)).foregroundStyle(MotraTheme.secondaryLabel)
                    TextField("0", text: $weightText)
                        .keyboardType(.decimalPad)
                        .font(.headline.bold().monospacedDigit())
                        .padding(8)
                        .frame(width: 90)
                        .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("REPS").font(.system(size: 10, weight: .bold)).foregroundStyle(MotraTheme.secondaryLabel)
                    TextField("10", text: $repsText)
                        .keyboardType(.numberPad)
                        .font(.headline.bold().monospacedDigit())
                        .padding(8)
                        .frame(width: 72)
                        .background(MotraTheme.groupedSecondary, in: RoundedRectangle(cornerRadius: 10))
                }
            }

            HStack(spacing: 8) {
                Button("−") {
                    let cur = unit.toKilograms(WeightUnit.parseInput(weightText) ?? 0)
                    let next = unit.stepWeightKg(from: cur, deltaSteps: -1, equipment: equipment)
                    weightText = unit.formattedValue(next)
                }
                .buttonStyle(.bordered)
                Button("+") {
                    let cur = unit.toKilograms(WeightUnit.parseInput(weightText) ?? 0)
                    let next = unit.stepWeightKg(from: cur, deltaSteps: 1, equipment: equipment)
                    weightText = unit.formattedValue(next)
                }
                .buttonStyle(.bordered)
                Spacer()
                HStack(spacing: 4) {
                    Text(rpe.map { "RPE \($0)" } ?? "RPE -")
                        .font(.caption.bold().monospacedDigit())
                    Button("−") { rpe = max(1, (rpe ?? 8) - 1) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("+") { rpe = min(10, (rpe ?? 7) + 1) }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    if rpe != nil {
                        Button("Clear") { rpe = nil }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                }
            }

            HStack(spacing: 8) {
                Text("Rest \(MotraTheme.formatRestClock(TimeInterval(restSeconds)))")
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(MotraTheme.secondaryLabel)
                Spacer()
                Button("−15s") { restSeconds = max(0, restSeconds - 15) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("+15s") { restSeconds = min(600, restSeconds + 15) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }

            HStack {
                Button("Delete", role: .destructive) {
                    onClose()
                    appState.deleteSet(exerciseID: exerciseID, setID: set.id)
                }
                .font(.caption.bold())
                Spacer()
                Button {
                    let parsedWeight = WeightUnit.parseInput(weightText) ?? unit.fromKilograms(set.weightKg)
                    let parsedReps = Int(repsText) ?? set.reps
                    let isTimedOnly = (set.durationSeconds ?? 0) > 0 && set.reps == 0 && parsedReps == 0
                    appState.updateSet(
                        exerciseID: exerciseID,
                        setID: set.id,
                        weightKg: unit.toKilograms(parsedWeight),
                        reps: isTimedOnly ? 0 : max(1, parsedReps),
                        restSeconds: TimeInterval(restSeconds),
                        rpe: rpe.map(Double.init),
                        clearRPE: rpe == nil
                    )
                    onClose()
                } label: {
                    Text("Save")
                        .font(.caption.bold())
                        .foregroundStyle(MotraTheme.primaryLabelInverted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 288)
        .onAppear {
            weightText = unit.formattedValue(set.weightKg)
            repsText = "\(set.reps)"
            restSeconds = Int((set.restSeconds ?? TimeInterval(appState.preferredRestSeconds(for: exerciseID))).rounded())
            rpe = set.rpe.map { Int($0.rounded()) }
        }
    }
}
