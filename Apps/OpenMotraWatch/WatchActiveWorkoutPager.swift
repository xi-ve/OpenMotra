import SwiftUI
import WatchKit
import OpenMotraDomain

/// OpenMotra 3-Page Active Workout Pager (lands on center Tab 1 of 3):
/// - Tab 0 (Left): Controls (2x2 Apple-Workout grid: End, Pause/Resume, Hold-to-Discard, Settings)
/// - Tab 1 (Center): Primary View toggling IN-PLACE between Exercises/Detecting (+ Inline Amber Rest Timer,
/// Logged: Set X, Next: Set X/Y) & Live Metrics/HR Zone + Total Weight
/// - Tab 2 (Right): Full-bleed emerald `.containerBackground` Rest Time Histogram
struct WatchActiveWorkoutPager: View {
    @Environment(WatchMotionWorkoutManager.self) private var manager
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Binding var selectedPage: Int
    let initialShowMetrics: Bool

    @State private var showMetricsView: Bool = false
    @State private var showAddExerciseSheet = false
    @State private var showAutoDetectSheet = false
    @State private var showSettingsSheet = false
    @State private var editingExerciseLog: WorkoutExerciseLog?

 // Press-and-hold Discard safety progress (2.5s hold)
    @State private var isHoldingDiscard = false
    @State private var discardHoldProgress: CGFloat = 0
    @State private var discardHoldTask: Task<Void, Never>?

    init(selectedPage: Binding<Int>, initialShowMetrics: Bool = false) {
        self._selectedPage = selectedPage
        self.initialShowMetrics = initialShowMetrics
        self._showMetricsView = State(initialValue: initialShowMetrics)
    }

    var body: some View {
        TabView(selection: $selectedPage) {
            controlsPage.tag(0)
            primaryWorkoutPage.tag(1)
            WatchRestHistogramView().tag(2)
        }
        .onChange(of: initialShowMetrics) { _, val in
            showMetricsView = val
        }
        .sheet(isPresented: $showAddExerciseSheet) {
            WatchAddExerciseSheet()
                .environment(manager)
        }
        .sheet(isPresented: $showAutoDetectSheet) {
            WatchAutoDetectionModeSheet()
                .environment(manager)
        }
        .sheet(isPresented: $showSettingsSheet) {
            WatchInWorkoutSettingsSheet(showWaterLock: true)
                .environment(manager)
        }
        .sheet(isPresented: Binding(
            get: { manager.showAddEffortSheet },
            set: { manager.showAddEffortSheet = $0 }
        )) {
            WatchAddEffortSheet()
                .environment(manager)
        }
        .sheet(item: Binding(
            get: { manager.pendingDetection },
            set: { manager.pendingDetection = $0 }
        )) { detection in
            WatchConfirmSetSheet(detection: detection)
                .environment(manager)
        }
        .sheet(item: $editingExerciseLog) { ex in
            WatchExerciseSetsSheet(exerciseID: ex.exerciseID, exerciseName: ex.exerciseName)
                .environment(manager)
        }
        .onDisappear { cancelDiscardHold() }
        .onChange(of: selectedPage) { _, _ in cancelDiscardHold() }
        .onChange(of: manager.pendingDetection != nil) { _, hasDet in
            if hasDet {
                cancelDiscardHold()
                showAddExerciseSheet = false
                showAutoDetectSheet = false
                showSettingsSheet = false
                editingExerciseLog = nil
            }
        }
        .onChange(of: manager.showAddEffortSheet) { _, showing in
            if showing { cancelDiscardHold() }
        }
        .onChange(of: isLuminanceReduced) { _, reduced in
            if reduced { cancelDiscardHold() }
        }
    }

 // MARK: - Tab 0 (Left): Motra 2x2 Workout Controls Grid
    private var controlsPage: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    controlTile(
                        icon: "xmark",
                        title: "End",
                        tint: WatchMotraPalette.red
                    ) {
                        manager.requestFinishWorkout()
                    }

                    controlTile(
                        icon: manager.isPaused ? "play.fill" : "pause.fill",
                        title: manager.isPaused ? "Resume" : "Pause",
                        tint: WatchMotraPalette.amber
                    ) {
                        manager.togglePause()
                    }
                }

                HStack(spacing: 10) {
                    discardHoldTile

                    controlTile(
                        icon: "gearshape.fill",
                        title: "Settings",
                        tint: Color.white.opacity(0.24),
                        iconColor: .white
                    ) {
                        showSettingsSheet = true
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func controlTile(
        icon: String,
        title: String,
        tint: Color,
        iconColor: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(tint.opacity(0.24))
                        .frame(height: 54)
                    Image(systemName: icon)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(iconColor ?? tint)
                }
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }

 /// Safety press-and-hold Discard tile with animated circular progress ring & drag-bound cancellation.
    private var discardHoldTile: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(WatchMotraPalette.red.opacity(isHoldingDiscard ? 0.42 : 0.18))
                    .frame(height: 54)
                Circle()
                    .trim(from: 0, to: discardHoldProgress)
                    .stroke(WatchMotraPalette.red, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 34, height: 34)
                Image(systemName: "trash.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(WatchMotraPalette.red)
            }
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onLongPressGesture(minimumDuration: 2.5, maximumDistance: 20, pressing: { pressing in
                if pressing {
                    startDiscardHold()
                } else {
                    cancelDiscardHold()
                }
            }, perform: {})
            Text(isHoldingDiscard ? "Holding..." : "Discard")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHoldingDiscard ? WatchMotraPalette.red : .white.opacity(0.90))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private func startDiscardHold() {
        isHoldingDiscard = true
        discardHoldProgress = 0
        WKInterfaceDevice.current().play(.click)
        discardHoldTask?.cancel()
        discardHoldTask = Task { @MainActor in
            let steps = 25
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if Task.isCancelled || !isHoldingDiscard { return }
                discardHoldProgress = CGFloat(i) / CGFloat(steps)
            }
            isHoldingDiscard = false
            discardHoldProgress = 0
            manager.endWorkout(save: false)
        }
    }

    private func cancelDiscardHold() {
        isHoldingDiscard = false
        discardHoldTask?.cancel()
        discardHoldTask = nil
        discardHoldProgress = 0
    }

 // MARK: - Tab 1 (Center / Default): In-Place Exercises/Detecting <-> Metrics/HR Toggle
    private var primaryWorkoutPage: some View {
        NavigationStack {
            Group {
                if showMetricsView {
                    metricsAndHRSubView
                } else {
                    exercisesAndDetectingSubView
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showMetricsView.toggle()
                        }
                        WKInterfaceDevice.current().play(.click)
                    } label: {
                        ZStack {
                            Circle()
                                .fill(WatchMotraPalette.darkControlCircle)
                                .frame(width: 34, height: 34)
                            if showMetricsView {
                                WatchStackedCardsGlyph()
                            } else {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAutoDetectSheet = true
                    } label: {
                        WatchAutoDetectBadgeGlyph(mode: manager.autoDetectionMode)
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle(!showMetricsView && manager.restTimerRemaining > 0 ? formatShortRest(manager.restTimerRemaining) : "")
        }
    }

    private var exercisesAndDetectingSubView: some View {
        let activeID = manager.activeExerciseID
        let doneSets = manager.completedSetsCount(for: activeID)
        let targetSets = manager.targetSetsCount(for: activeID)
        let isResting = manager.restTimerRemaining > 0
        let lastLogged = manager.lastLoggedSetSummary
        let otherExercises = manager.loggedExercises.filter { $0.exerciseID != activeID }

        return ScrollView {
            VStack(spacing: 8) {
                if isResting {
 // Inline AMBER Rest Timer Card
                    inlineAmberRestTimerCard

 // `✓ Logged: Set N` Card right beside Rest Timer
                    if let logged = lastLogged {
                        loggedSetCard(exerciseID: logged.exerciseID, exerciseName: logged.exerciseName, set: logged.set)
                    }

 // `→ Next: Set X/Y` Card
                    if let exID = activeID, let name = manager.activeExerciseDisplayName {
                        nextSetCard(exerciseID: exID, exerciseName: name, doneSets: doneSets, targetSets: targetSets)
                    }
                } else {
 // Detecting Hero Card
                    detectingHeroCard(activeID: activeID, doneSets: doneSets, targetSets: targetSets)
                }

 // Other Logged & Upcoming Exercise Cards
                if !otherExercises.isEmpty {
                    ForEach(otherExercises) { ex in
                        let exDoneSets = ex.sets.filter(\.isCompleted)
                        let exDone = exDoneSets.count
                        let exTarget = max(exDone, manager.targetSetsCount(for: ex.exerciseID))
                        let lastSet = exDoneSets.last
                        Button {
                            editingExerciseLog = ex
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(ex.exerciseName)
                                        .font(.system(size: 14.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.7))
                                        .frame(width: 22, height: 22)
                                        .background(Color.white.opacity(0.10), in: Circle())
                                }

                                if let lastSet {
                                    let wt = formatWatchWeight(lastSet.weightKg, exerciseID: ex.exerciseID)
                                    Text("\(lastSet.reps) × \(wt)")
                                        .font(.system(size: 12.5, weight: .regular).monospacedDigit())
                                        .foregroundStyle(WatchMotraPalette.subtleInk)
                                }

                                HStack(spacing: 4) {
                                    ForEach(0..<min(6, exTarget), id: \.self) { i in
                                        Capsule()
                                            .fill(i < exDone ? WatchMotraPalette.green : Color.white.opacity(0.20))
                                            .frame(width: 14, height: 3.5)
                                    }
                                }
                                .padding(.top, 1)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                WatchMotraPalette.darkSurface,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

 // Single full-width dark charcoal pill
                Button {
                    showAddExerciseSheet = true
                } label: {
                    Text("Add Exercise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(WatchMotraPalette.darkSurface, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 10)
        }
    }

    private func detectingHeroCard(activeID: String?, doneSets: Int, targetSets: Int) -> some View {
        Button {
            openExerciseEditor(exerciseID: activeID)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    WatchMotraWave(color: statusWaveColor, height: 15)
                    Text(statusHeaderText)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(statusHeaderColor)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                if case .activeSet(let reps, _, _) = manager.livePhase {
                    if let name = manager.activeExerciseDisplayName {
                        Text(name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text("\(reps)")
                            .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                        Text(reps == 1 ? "Rep" : "Reps")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(WatchMotraPalette.lilacText)
                        if let exID = activeID {
                            Text("• \(formatWatchWeight(manager.suggestedWeightKg(for: exID), exerciseID: exID))")
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                } else if let name = manager.activeExerciseDisplayName {
                    Text(name)
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    let wt = formatWatchWeight(manager.suggestedWeightKg(for: activeID ?? ""), exerciseID: activeID)
                    let sugReps = manager.suggestedReps(for: activeID ?? "")
                    Text("\(sugReps) × \(wt)")
                        .font(.system(size: 14.5, weight: .regular).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.76))
                } else {
                    Text(manager.workoutTitle)
                        .font(.system(size: 16.5, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text("Start your set")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(.white.opacity(0.68))
                }

                if doneSets > 0 {
                    HStack(spacing: 4) {
                        ForEach(0..<min(6, max(targetSets, doneSets)), id: \.self) { idx in
                            Capsule()
                                .fill(idx < doneSets ? WatchMotraPalette.green : Color.white.opacity(0.24))
                                .frame(width: 15, height: 3.5)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 13)
            .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
            .background(
                WatchMotraPalette.plumCardGradient,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

 /// Inline amber Rest Timer card with countdown progress bar, `+30s`, and `Skip` controls.
    private var inlineAmberRestTimerCard: some View {
        let target = max(15, manager.lastRestTargetSeconds)
        let rem = max(0, manager.restTimerRemaining)
        let remainingFrac = max(0.04, min(1.0, Double(rem) / Double(target)))

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Rest Timer")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(WatchMotraPalette.amber)
                Spacer()
                Button {
                    manager.stopRestTimer(recordHistory: true, pushToPhone: true)
                    WKInterfaceDevice.current().play(.click)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.88))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(alignment: .firstTextBaseline) {
                Text(formatShortRest(rem))
                    .font(.system(size: 31, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(WatchMotraPalette.amber)
                Spacer()
                Text(formatShortRest(target))
                    .font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(WatchMotraPalette.subtleInk)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(WatchMotraPalette.amberTrack)
                    Capsule()
                        .fill(WatchMotraPalette.amber)
                        .frame(width: max(10, geo.size.width * CGFloat(remainingFrac)))
                }
            }
            .frame(height: 8)

            HStack(spacing: 6) {
                Button {
                    manager.adjustRestTimer(by: 30)
                    WKInterfaceDevice.current().play(.click)
                } label: {
                    Text("+30s")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    manager.stopRestTimer(recordHistory: true, pushToPhone: true)
                    WKInterfaceDevice.current().play(.click)
                } label: {
                    Text("Skip")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(WatchMotraPalette.accentInk)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .background(WatchMotraPalette.amber, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            WatchMotraPalette.amberCardGradient,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
    }

 /// `✓ Logged: Set N` card with `...` menu trigger.
    private func loggedSetCard(exerciseID: String, exerciseName: String, set: WorkoutSetLog) -> some View {
        Button {
            openExerciseEditor(exerciseID: exerciseID)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(WatchMotraPalette.green)
                    Text("Logged: Set \(set.setIndex)")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(WatchMotraPalette.green)
                    Spacer()
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.12), in: Circle())
                }

                Text(exerciseName)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text("\(set.reps) × \(formatWatchWeight(set.weightKg, exerciseID: exerciseID))")
                    .font(.system(size: 14.5, weight: .regular).monospacedDigit())
                    .foregroundStyle(WatchMotraPalette.subtleInk)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WatchMotraPalette.darkSurface,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

 /// `→ Next: Set X/Y` card.
    private func nextSetCard(exerciseID: String, exerciseName: String, doneSets: Int, targetSets: Int) -> some View {
        let nextSetNum = doneSets + 1
        let denom = max(nextSetNum, targetSets)

        return Button {
            openExerciseEditor(exerciseID: exerciseID)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(WatchMotraPalette.subtleInk)
                    Text("Next: Set \(nextSetNum)/\(denom)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(WatchMotraPalette.subtleInk)
                    Spacer()
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.12), in: Circle())
                }

                Text(exerciseName)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                let wt = formatWatchWeight(manager.suggestedWeightKg(for: exerciseID), exerciseID: exerciseID)
                let reps = manager.suggestedReps(for: exerciseID)
                Text("\(reps) × \(wt)")
                    .font(.system(size: 14, weight: .regular).monospacedDigit())
                    .foregroundStyle(WatchMotraPalette.subtleInk)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                WatchMotraPalette.darkSurface,
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func openExerciseEditor(exerciseID: String?) {
        if let exID = exerciseID,
           let exLog = manager.loggedExercises.first(where: { $0.exerciseID == exID }) {
            editingExerciseLog = exLog
        } else if let exID = exerciseID {
            let name = manager.catalog.exercise(id: exID)?.name ?? exID
            editingExerciseLog = WorkoutExerciseLog(exerciseID: exID, exerciseName: name, sets: [])
        } else {
            showAddExerciseSheet = true
        }
    }

    private var statusHeaderText: String {
        if manager.isPaused { return "Paused" }
        if manager.autoDetectionMode == .manual { return "Manual" }
        return "Detecting..."
    }

    private var statusWaveColor: Color {
        if manager.isPaused { return WatchMotraPalette.amber }
        if manager.autoDetectionMode == .manual { return WatchMotraPalette.subtleInk }
        return WatchMotraPalette.lilacText
    }

    private var statusHeaderColor: Color {
        if manager.isPaused { return WatchMotraPalette.amber }
        if manager.autoDetectionMode == .manual { return WatchMotraPalette.subtleInk }
        return WatchMotraPalette.lilacText
    }

 // MARK: - Metrics & HR Zone Sub-View
    private var metricsAndHRSubView: some View {
        let zone = manager.currentHRZone
        let tickInterval: TimeInterval = (isLuminanceReduced || manager.isPaused) ? 1.0 : 0.05
        let sessionVolKg = manager.totalSessionVolumeKg

        return ScrollView {
            VStack(alignment: .leading, spacing: 2) {
 // Live Interval / Lap Stopwatch (`0:19.56`)
                TimelineView(.periodic(from: .now, by: tickInterval)) { context in
                    let totalElapsed = manager.elapsedSeconds(at: context.date)
                    let lapElapsed: TimeInterval = {
                        if let lastCompleted = manager.loggedExercises
                            .flatMap(\.sets)
                            .filter(\.isCompleted)
                            .map(\.completedAt)
                            .max() {
                            return manager.lapElapsedSeconds(since: lastCompleted, at: context.date)
                        }
                        return totalElapsed
                    }()
                    Text(isLuminanceReduced ? HeartRateZones.formatClock(lapElapsed) : formatStopwatch(lapElapsed))
                        .font(.system(size: 29, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(manager.isPaused ? WatchMotraPalette.amber : .white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                }

 // Heart Rate (`124 ♥`)
                HStack(spacing: 5) {
                    Text(manager.liveHeartRateBPM > 0 ? "\(Int(manager.liveHeartRateBPM))" : "--")
                        .font(.system(size: 27, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(WatchMotraPalette.red)
                }

 // 5-Segment HR Zone Bar with Neon-Lime Zone 3 pill & crisp white upward indicator triangle
                HStack(spacing: 3) {
                    ForEach(1...5, id: \.self) { z in
                        if z == zone {
                            HStack(spacing: 3) {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("ZONE \(z)")
                                    .font(.system(size: 11, weight: .heavy))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(z == 3 ? .black : .white)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .background(
                                WatchMotraPalette.zoneActiveColors[z - 1],
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(alignment: .bottomLeading) {
                                GeometryReader { geo in
                                    ZoneIndicatorTriangle()
                                        .fill(Color.white)
                                        .frame(width: 9, height: 6)
                                        .offset(
                                            x: max(4, min(geo.size.width - 13, geo.size.width * manager.activeZoneFraction - 4.5)),
                                            y: geo.size.height - 2.5
                                        )
                                }
                            }
                        } else {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(WatchMotraPalette.zoneInactiveColors[z - 1])
                                .frame(minWidth: 16, maxWidth: .infinity)
                                .frame(height: 26)
                        }
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 5)

 // Active Calories (`254 ACTIVE CAL`)
                HStack(alignment: .center, spacing: 6) {
                    Text(manager.activeCalories > 0 ? "\(Int(manager.activeCalories.rounded()))" : "--")
                        .font(.system(size: 26, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("ACTIVE")
                        Text("CAL")
                    }
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(WatchMotraPalette.subtleInk)
                    .fixedSize(horizontal: true, vertical: true)
                }

 // Total Time (`1:45:29 TOTAL TIME`)
                HStack(alignment: .center, spacing: 6) {
                    Text(HeartRateZones.formatClock(manager.elapsedSeconds))
                        .font(.system(size: 26, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("TOTAL")
                        Text("TIME")
                    }
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(WatchMotraPalette.subtleInk)
                    .fixedSize(horizontal: true, vertical: true)
                }

 // Scroll-down live Total Weight readout (cleanly below the fold so primary screen stays crisp)
                HStack(alignment: .center, spacing: 6) {
                    Text(manager.weightUnit.formattedLoad(sessionVolKg, isPerHandDumbbell: false))
                        .font(.system(size: 22, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(WatchMotraPalette.bronze)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("TOTAL")
                        Text("WEIGHT")
                    }
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(WatchMotraPalette.subtleInk)
                    .fixedSize(horizontal: true, vertical: true)
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
    }

    private func formatShortRest(_ seconds: Int) -> String {
        let s = max(0, seconds)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private func formatStopwatch(_ secs: TimeInterval) -> String {
        let safe = max(0, secs)
        if safe >= 3600 {
            return HeartRateZones.formatClock(safe)
        }
        let m = Int(safe) / 60
        let s = Int(safe) % 60
        let cs = Int((safe.truncatingRemainder(dividingBy: 1)) * 100)
        return String(format: "%d:%02d.%02d", m, s, cs)
    }

    private func formatWatchWeight(_ kg: Double, exerciseID: String?) -> String {
        let isDB = exerciseID
            .flatMap { manager.catalog.exercise(id: $0) }?
            .isPerHandDumbbell(mode: manager.preferences.dumbbellDisplayMode) ?? false
        return manager.weightUnit.formattedLoad(kg, isPerHandDumbbell: isDB)
    }
}
