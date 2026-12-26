import SwiftUI
import OpenKineticCore
import OpenMotraDomain

/// OpenMotra Active Workout screen:
/// Clean glass `...` (left) + centered `MM:SS` timer + glass checkered flag `🏁` (right),
/// boxed set cards, and `.safeAreaInset(edge: .bottom)` holding the centered `✦ Suggest` + `+` dock
/// and bottom-pinned orange Rest Timer bar (zero overlap, zero layout jump).
struct ActiveWorkoutView: View {
    @Environment(OpenMotraAppState.self) private var appState

    @State private var showAddExerciseSheet = false
    @State private var showFinishAlert = false
    @State private var showDiscardAlert = false
    @State private var showSuggestCard = false
    @State private var suggestOffset = 0
    @State private var plateCalcTargetKg: Double?
    @State private var trendsExercise: ExerciseDefinition?
    @State private var undoMessage: String?
    @State private var undoAction: (() -> Void)?
    @State private var undoDismissTask: Task<Void, Never>?
    #if DEBUG
    @State private var showSimulateSheet = false
    #endif

    @State private var confirmExerciseID: String = "machine_chest_press"
    @State private var confirmWeightKg: Double = 70.0
    @State private var confirmReps: Int = 8

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar

                if let detection = appState.pendingDetection {
                    ActiveDetectedSetBanner(
                        detection: detection,
                        confirmExerciseID: $confirmExerciseID,
                        confirmWeightKg: $confirmWeightKg,
                        confirmReps: $confirmReps,
                        onSelectExercise: selectConfirmedExercise
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                ScrollView {
                    VStack(spacing: 12) {
                        if let workout = appState.activeWorkout {
                            if workout.exercises.isEmpty {
                                emptyListeningCard
                            } else {
                                ForEach(Array(workout.exercises.enumerated()), id: \.element.id) { idx, exLog in
                                    let hasNext = idx + 1 < workout.exercises.count
                                    let linkedWithPrev = idx > 0 && exLog.supersetGroupID != nil && workout.exercises[idx - 1].supersetGroupID == exLog.supersetGroupID
                                    MotraExerciseCard(
                                        exerciseLog: exLog,
                                        isExpanded: appState.expandedExerciseID == exLog.exerciseID || workout.exercises.count == 1,
                                        hasNextExercise: hasNext,
                                        isLinkedWithPrevious: linkedWithPrev,
                                        onToggleExpand: {
                                            withAnimation(.spring(duration: 0.25)) {
                                                appState.expandedExerciseID = (appState.expandedExerciseID == exLog.exerciseID) ? nil : exLog.exerciseID
                                            }
                                        },
                                        onOpenPlateCalc: { plateCalcTargetKg = $0 },
                                        onOpenTrends: { def in trendsExercise = def },
                                        onShowUndo: { msg, undo in
                                            presentUndoToast(message: msg, undo: undo)
                                        }
                                    )
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 20)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 8) {
                        if let msg = undoMessage {
                            HStack(spacing: 10) {
                                Text(msg)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabelInverted)
                                    .lineLimit(1)
                                Spacer()
                                if let undoAction {
                                    Button("Undo") {
                                        undoAction()
                                        clearUndoToast()
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(MotraTheme.accentInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(MotraTheme.primaryBackgroundInverted, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .padding(.horizontal, 16)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        ActiveWorkoutBottomDock(
                            showSuggestCard: $showSuggestCard,
                            suggestOffset: $suggestOffset,
                            onAddExercise: { showAddExerciseSheet = true }
                        )
                    }
                }
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationBarHidden(true)
            .onChange(of: appState.pendingDetection, initial: true) { _, newVal in
                if let det = newVal {
                    selectConfirmedExercise(det.primaryExerciseID ?? "machine_chest_press")
                    confirmReps = det.repCount
                }
            }
            .sheet(isPresented: $showAddExerciseSheet) {
                ExercisePickerSheet { defs in
                    for def in defs {
                        appState.addExerciseToActiveWorkout(def)
                    }
                }
                .environment(appState)
            }
            #if DEBUG
            .sheet(isPresented: $showSimulateSheet) {
                SimulateWearableSetSheet()
                    .environment(appState)
            }
            #endif
            .sheet(item: $trendsExercise) { def in
                ExerciseTrendsSheet(exercise: def)
                    .environment(appState)
            }
            .sheet(isPresented: Binding(
                get: { plateCalcTargetKg != nil },
                set: { if !$0 { plateCalcTargetKg = nil } }
            )) {
                PlateCalculatorSheet(
                    targetWeightKg: plateCalcTargetKg ?? 60.0,
                    barWeightKg: appState.activeGym.barbellWeightKg
                )
                .environment(appState)
                .presentationDetents([.height(520), .large])
            }
            .alert("Finish Workout?", isPresented: $showFinishAlert) {
                Button("Finish") {
                    Task { await appState.requestFinishActiveWorkout() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Unchecked sets won't be saved.")
            }
            .alert("Discard Workout?", isPresented: $showDiscardAlert) {
                Button("Discard", role: .destructive) {
                    Task { await appState.finishActiveWorkout(save: false) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

 // MARK: - Top Bar (`...` left, centered `MM:SS` + Watch badge, explicit `Finish` pill right)
    private var topBar: some View {
        HStack {
            Menu {
                Button {
                    appState.minimizeActiveWorkout()
                } label: {
                    Label("Minimize Workout", systemImage: "chevron.down")
                }
                Button {
                    plateCalcTargetKg = 60.0
                } label: {
                    Label("Plate Calculator", systemImage: "circle.grid.2x1.fill")
                }
                #if DEBUG
                Button {
                    showSimulateSheet = true
                } label: {
                    Label("Simulate Set", systemImage: "waveform.path.ecg")
                }
                #endif
                Divider()
                Button(role: .destructive) {
                    showDiscardAlert = true
                } label: {
                    Label("Discard Workout", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(MotraTheme.primaryLabel)
                    .frame(width: 40, height: 40)
                    .motraGlassSurface(in: Circle())
            }

            Spacer()

            Button {
                handleFinishTap()
            } label: {
                Text("Finish")
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.accentInk)
                    .padding(.horizontal, 16)
                    .frame(height: 38)
                    .background(MotraTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .overlay {
            Button {
                appState.minimizeActiveWorkout()
            } label: {
                VStack(spacing: 3) {
                    Capsule()
                        .fill(MotraTheme.tertiaryLabel)
                        .frame(width: 34, height: 4)
                    ActiveWorkoutClockLabel()
                    if appState.watchSync.linkState.isConnected {
                        HStack(spacing: 4) {
                            MotraWaveIcon(color: MotraTheme.motraBlue, height: 9)
                            Text("Watch")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(MotraTheme.motraBlue)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.height > 30 {
                        appState.minimizeActiveWorkout()
                    }
                }
        )
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func presentUndoToast(message: String, undo: @escaping () -> Void) {
        undoDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            undoMessage = message
            undoAction = undo
        }
        undoDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            clearUndoToast()
        }
    }

    private func clearUndoToast() {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        withAnimation(.easeIn(duration: 0.16)) {
            undoMessage = nil
            undoAction = nil
        }
    }

    private func handleFinishTap() {
        let allSets = (appState.activeWorkout?.exercises ?? []).flatMap(\.sets)
        let completedCount = allSets.filter(\.isCompleted).count
        let incompleteCount = allSets.count - completedCount
        if completedCount == 0 {
            showDiscardAlert = true
        } else if incompleteCount > 0 {
            showFinishAlert = true
        } else {
            Task { await appState.requestFinishActiveWorkout() }
        }
    }

    private var emptyListeningCard: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(MotraTheme.motraBlueSoft)
                    .frame(width: 60, height: 60)
                MotraWaveIcon(color: MotraTheme.motraBlue, height: 24)
            }
            Text("Detecting...")
                .font(.headline.bold())
                .foregroundStyle(MotraTheme.primaryLabel)
        }
        .padding(32)
        .frame(maxWidth: .infinity)
        .motraCard(radius: 22)
    }

    private func selectConfirmedExercise(_ exerciseID: String) {
        confirmExerciseID = exerciseID
        if let def = appState.catalog.exercise(id: exerciseID) {
            let rec = AdaptiveWorkoutPlanner.suggestSmartWeight(
                for: def,
                history: appState.sessions,
                gym: appState.activeGym,
                progressionStyle: appState.preferences.progressionStyle,
                enabled: appState.preferences.smartWeightsEnabled
            )
            confirmWeightKg = rec.recommendedWeightKg
        }
    }
}

/// Isolated 1-Hz clock child view so `ActiveWorkoutView.body` does not re-evaluate every second.
private struct ActiveWorkoutClockLabel: View {
    @Environment(OpenMotraAppState.self) private var appState

    var body: some View {
        Text(MotraTheme.formatClockSmart(appState.activeWorkoutElapsedSeconds))
            .font(.headline.weight(.semibold).monospacedDigit())
            .foregroundStyle(appState.isActiveWorkoutPaused ? MotraTheme.restOrange : MotraTheme.primaryLabel)
    }
}
