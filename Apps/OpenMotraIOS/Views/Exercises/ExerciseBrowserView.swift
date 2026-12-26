import SwiftUI
import OpenMotraDomain

/// Exercise Library & Browser (Tab 4 `Library` or pushed from `Trends` search).
struct ExerciseBrowserView: View {
    @Environment(OpenMotraAppState.self) private var appState
    var isRootTab: Bool = false

    private enum TypeFilter: String, Identifiable {
        case autoDetected = "Auto-Detected Exercises"
        case saved = "Saved Exercises"
        var id: String { rawValue }
    }

    @State private var query = ""
    @State private var selectedMuscle: MuscleGroup?
    @State private var selectedEquipment: EquipmentType?
    @State private var selectedType: TypeFilter?
    @State private var inspectingExercise: ExerciseDefinition?
    @State private var showCustomExercise = false

    private let muscleGrid = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || selectedMuscle != nil
            || selectedEquipment != nil
            || selectedType != nil
    }

    private var filteredExercises: [ExerciseDefinition] {
        appState.catalog.search(query: query, equipment: selectedEquipment).filter { ex in
            if let m = selectedMuscle, !ex.primaryMuscles.contains(m) { return false }
            if let t = selectedType {
                switch t {
                case .autoDetected: if !ex.supportsAutoDetect { return false }
                case .saved: if !appState.bookmarkedExerciseIDs.contains(ex.id) { return false }
                }
            }
            return true
        }
    }

    var body: some View {
        let _ = appState.dataRevision
        if isRootTab {
            NavigationStack {
                browserContent
            }
        } else {
            browserContent
        }
    }

    private var browserContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
 // Top Search Pill
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.secondaryLabel)
                    TextField("Search \(appState.catalog.allExercises.count) exercises", text: $query)
                        .font(.subheadline)
                        .foregroundStyle(MotraTheme.primaryLabel)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.tertiaryLabel)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(MotraTheme.groupedPrimary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MotraTheme.cardHairline, lineWidth: 0.75)
                )

 // Fast Muscle & Equipment Filter Chips
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterPill("All Muscles", active: selectedMuscle == nil) { selectedMuscle = nil }
                        ForEach(MuscleGroup.allCases) { m in
                            filterPill(m.displayName, active: selectedMuscle == m) {
                                selectedMuscle = (selectedMuscle == m) ? nil : m
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        filterPill("All Equipment", active: selectedEquipment == nil) { selectedEquipment = nil }
                        ForEach(EquipmentType.allCases) { eq in
                            filterPill(eq.displayName, active: selectedEquipment == eq) {
                                selectedEquipment = (selectedEquipment == eq) ? nil : eq
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)

                if isFiltering {
                    activeFilterChips
                    resultsList
                } else {
                    browseMusclesSection
                    browseByTypeSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 96)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle(isRootTab ? "Library" : "Search")
        .navigationBarTitleDisplayMode(isRootTab ? .large : .inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showCustomExercise = true
                } label: {
                    Image(systemName: "plus")
                        .font(.body.weight(.semibold))
                }
                if isRootTab {
                    Button {
                        appState.showSettingsSheet = true
                    } label: {
                        Image(systemName: "person.circle.fill")
                            .font(.title3)
                    }
                }
            }
        }
        .sheet(item: $inspectingExercise) { ex in
            ExerciseDetailSheet(exercise: ex)
                .environment(appState)
        }
        .sheet(isPresented: $showCustomExercise) {
            CustomExerciseCreatorSheet()
                .environment(appState)
        }
    }

    private func filterPill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(active ? MotraTheme.accentInk : MotraTheme.secondaryLabel)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(active ? MotraTheme.accent : MotraTheme.groupedSecondary, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var activeFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let m = selectedMuscle {
                    dismissibleChip(m.displayName) { selectedMuscle = nil }
                }
                if let eq = selectedEquipment {
                    dismissibleChip(eq.displayName) { selectedEquipment = nil }
                }
                if let t = selectedType {
                    dismissibleChip(t.rawValue) { selectedType = nil }
                }
                if selectedMuscle != nil || selectedEquipment != nil || selectedType != nil {
                    Button("Clear All") {
                        selectedMuscle = nil
                        selectedEquipment = nil
                        selectedType = nil
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MotraTheme.secondaryLabel)
                }
            }
        }
    }

    private func dismissibleChip(_ title: String, onRemove: @escaping () -> Void) -> some View {
        Button(action: onRemove) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.caption.bold())
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
            }
            .foregroundStyle(MotraTheme.primaryLabelInverted)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
        }
        .buttonStyle(.plain)
    }

 // MARK: - Browse Muscles 2-Col Visual Grid
    private var browseMusclesSection: some View {
        let featured: [MuscleGroup] = [
            .chest, .lats, .upperBack, .frontDelts,
            .sideDelts, .rearDelts, .biceps, .triceps,
            .quads, .hamstrings, .glutes, .core,
            .calves, .forearms
        ]

        return VStack(alignment: .leading, spacing: 12) {
            Text("Browse Muscles")
                .font(.title3.bold())
                .foregroundStyle(MotraTheme.primaryLabel)

            LazyVGrid(columns: muscleGrid, spacing: 12) {
                ForEach(featured) { muscle in
                    let isFront = isFrontMuscle(muscle)
                    let count = appState.catalog.allExercises.filter { $0.primaryMuscles.contains(muscle) }.count
                    Button {
                        selectedMuscle = muscle
                    } label: {
                        ZStack(alignment: .bottomLeading) {
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(MotraTheme.groupedPrimary)
                                .frame(height: 132)

                            HStack {
                                Spacer()
                                AnatomicalFigureCanvas(
                                    isFront: isFront,
                                    mode: .highlight(primary: [muscle], secondary: [])
                                )
                                .aspectRatio(AnatomicalBodyGeometry.aspectRatio, contentMode: .fit)
                                .frame(height: 112)
                                .padding(.trailing, 14)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(muscle.displayName)
                                    .font(.headline.bold())
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Text("\(count) exercises")
                                    .font(.caption2)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                            }
                            .padding(14)
                        }
                        .motraCard(radius: 18)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

 // MARK: - Browse by Type
    private var browseByTypeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Browse by Type")
                .font(.title3.bold())
                .foregroundStyle(MotraTheme.primaryLabel)

 // Auto-Detected feature card
            Button {
                selectedType = .autoDetected
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(MotraTheme.motraBlueSoft)
                            .frame(width: 50, height: 50)
                        MotraWaveIcon(color: MotraTheme.motraBlue, height: 22)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Auto-Detected Exercises")
                            .font(.headline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text("Supported with Apple Watch motion tracking")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MotraTheme.tertiaryLabel)
                }
                .padding(16)
                .motraCard(radius: 20)
            }
            .buttonStyle(.plain)

 // Saved Exercises card
            Button {
                selectedType = .saved
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(MotraTheme.bronzeSoft)
                            .frame(width: 50, height: 50)
                        Image(systemName: "star.fill")
                            .font(.title3)
                            .foregroundStyle(MotraTheme.bronze)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Saved Exercises")
                            .font(.headline.bold())
                            .foregroundStyle(MotraTheme.primaryLabel)
                        Text("\(appState.bookmarkedExerciseIDs.count) bookmarked")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MotraTheme.tertiaryLabel)
                }
                .padding(16)
                .motraCard(radius: 20)
            }
            .buttonStyle(.plain)

 // Equipment quick chips
            VStack(alignment: .leading, spacing: 10) {
                Text("Equipment")
                    .font(.subheadline.bold())
                    .foregroundStyle(MotraTheme.secondaryLabel)
                    .padding(.top, 4)

                LazyVGrid(columns: muscleGrid, spacing: 10) {
                    ForEach(EquipmentType.allCases) { eq in
                        Button {
                            selectedEquipment = eq
                        } label: {
                            HStack {
                                Text(eq.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(MotraTheme.tertiaryLabel)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                            .motraCard(radius: 16)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

 // MARK: - Search Results List
    private var resultsList: some View {
        let items = filteredExercises
        let prs = Dictionary(
            uniqueKeysWithValues: appState.allExercisePRs.map { ($0.exerciseID, $0) }
        )

        return LazyVStack(spacing: 0) {
            if items.isEmpty {
                Text("No matching exercises")
                    .font(.subheadline)
                    .foregroundStyle(MotraTheme.secondaryLabel)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
            } else {
                ForEach(Array(items.enumerated()), id: \.element.id) { idx, ex in
                    if idx > 0 {
                        Rectangle()
                            .fill(MotraTheme.quaternaryLabel)
                            .frame(height: 0.5)
                            .padding(.leading, 72)
                    }
                    Button {
                        inspectingExercise = ex
                    } label: {
                        HStack(spacing: 12) {
                            ExerciseThumbnail(exercise: ex, size: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(ex.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MotraTheme.primaryLabel)
                                    .lineLimit(1)
                                Text("\(ex.primaryMuscles.map(\.displayName).joined(separator: " | ")) • \(ex.equipment.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(MotraTheme.secondaryLabel)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let pr = prs[ex.id] {
                                Text(appState.preferredUnit.formatted(pr.best1RMKg))
                                    .font(.caption.bold().monospacedDigit())
                                    .foregroundStyle(MotraTheme.bronze)
                            }
                            if ex.supportsAutoDetect {
                                MotraWaveIcon(color: MotraTheme.motraBlue, height: 11)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .motraCard(radius: 20)
    }

    private func isFrontMuscle(_ muscle: MuscleGroup) -> Bool {
        switch muscle {
        case .chest, .frontDelts, .sideDelts, .biceps, .forearms, .core, .quads:
            return true
        case .lats, .upperBack, .rearDelts, .triceps, .glutes, .hamstrings, .calves:
            return false
        }
    }
}
