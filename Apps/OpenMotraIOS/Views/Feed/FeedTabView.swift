import SwiftUI
import OpenMotraDomain

/// Dedicated Tab 2 (`Feed`) OpenMotra:
/// Native inline nav bar with clean search & filter toolbar triggers, edge-to-edge monochrome body-map workout cards,
/// and native `NavigationStack` push to `WorkoutDetailContent` (eliminating modal `Done` overlap).
struct FeedTabView: View {
    @Environment(OpenMotraAppState.self) private var appState

    private enum FeedFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case strength = "Strength"
        case cardio = "Cardio"
        var id: String { rawValue }
    }

    private struct MonthGroup: Identifiable {
        let id: String
        let title: String
        let sessions: [WorkoutSession]
    }

    @State private var filter: FeedFilter = .all
    @State private var showSearch = false
    @State private var searchText = ""
    @State private var pushedSession: WorkoutSession?
    @State private var cachedHighestVolID: UUID?

    var body: some View {
        let highestVolSessionID = cachedHighestVolID
        let groups = groupedByMonth(filteredSessions)

        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if showSearch || !searchText.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                            TextField("Search workouts or exercises", text: $searchText)
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.primaryLabel)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(MotraTheme.tertiaryLabel)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(MotraTheme.groupedPrimary, in: Capsule())
                    }

                    if filter != .all {
                        HStack(spacing: 8) {
                            Text(filter.rawValue)
                                .font(.caption.bold())
                                .foregroundStyle(MotraTheme.primaryLabelInverted)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(MotraTheme.primaryBackgroundInverted, in: Capsule())
                            Button("Clear") { filter = .all }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MotraTheme.secondaryLabel)
                            Spacer()
                        }
                    }

                    if groups.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "dumbbell.fill")
                                .font(.title2)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                            Text(appState.sessions.isEmpty ? "No Workouts Yet" : "No Matching Workouts")
                                .font(.headline.bold())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Text(appState.sessions.isEmpty ? "Completed workouts will appear here." : "Try clearing your search or filter.")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                        .motraCard(radius: 22)
                    } else {
                        ForEach(groups) { group in
                            Section {
                                ForEach(group.sessions) { session in
                                    let prBanner: String? = (session.id == highestVolSessionID && !session.isCardioOnly)
                                        ? "PR: Highest volume workout!"
                                        : nil
                                    WorkoutFeedCard(session: session, prBannerText: prBanner) {
                                        pushedSession = session
                                    }
                                }
                            } header: {
                                HStack {
                                    Text(group.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                    Spacer()
                                    Text(group.sessions.count == 1 ? "1 workout" : "\(MotraTheme.formatCount(group.sessions.count)) workouts")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                        .foregroundStyle(MotraTheme.secondaryLabel)
                                }
                                .padding(.horizontal, 4)
                                .padding(.top, 4)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 96)
            }
            .background(MotraTheme.primaryBackground.ignoresSafeArea())
            .navigationTitle("History")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        withAnimation(.spring(duration: 0.22)) {
                            showSearch.toggle()
                            if !showSearch { searchText = "" }
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.body.weight(.medium))
                    }

                    Menu {
                        ForEach(FeedFilter.allCases) { option in
                            Button {
                                filter = option
                            } label: {
                                Label(option.rawValue, systemImage: filter == option ? "checkmark" : "line.3.horizontal.decrease")
                            }
                        }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.body.weight(.medium))
                    }

                    Button {
                        appState.showSettingsSheet = true
                    } label: {
                        Image(systemName: "person.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .navigationDestination(item: $pushedSession) { session in
                WorkoutDetailContent(session: session, isModal: false) {
                    pushedSession = nil
                }
            }
            .task(id: appState.dataRevision) {
                cachedHighestVolID = computeHighestVolumeSessionID()
            }
        }
    }

    private func computeHighestVolumeSessionID() -> UUID? {
        let dbMode = appState.preferences.dumbbellDisplayMode
        return appState.sessions
            .filter { !$0.isCardioOnly }
            .max {
                $0.completedEffectiveVolumeKg(dumbbellMode: dbMode, catalog: appState.catalog)
                    < $1.completedEffectiveVolumeKg(dumbbellMode: dbMode, catalog: appState.catalog)
            }?.id
    }

    private var filteredSessions: [WorkoutSession] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return appState.sessions.filter { s in
            if filter == .strength && s.isCardioOnly { return false }
            if filter == .cardio && !s.isCardioOnly { return false }
            if !query.isEmpty {
                let inTitle = s.title.lowercased().contains(query)
                let inEx = s.exercises.contains { $0.exerciseName.lowercased().contains(query) }
                return inTitle || inEx
            }
            return true
        }
    }

    private func groupedByMonth(_ sessions: [WorkoutSession]) -> [MonthGroup] {
        let cal = Calendar.current
        var orderedKeys: [String] = []
        var titles: [String: String] = [:]
        var buckets: [String: [WorkoutSession]] = [:]

        for s in sessions.sorted(by: { $0.startedAt > $1.startedAt }) {
            let comps = cal.dateComponents([.year, .month], from: s.startedAt)
            let key = "\(comps.year ?? 0)-\(comps.month ?? 0)"
            if buckets[key] == nil {
                orderedKeys.append(key)
                titles[key] = s.startedAt.formatted(.dateTime.month(.wide).year())
            }
            buckets[key, default: []].append(s)
        }

        return orderedKeys.map { key in
            MonthGroup(id: key, title: titles[key] ?? key, sessions: buckets[key] ?? [])
        }
    }
}
