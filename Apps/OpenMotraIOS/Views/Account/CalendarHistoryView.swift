import SwiftUI
import OpenMotraDomain

/// Pushable Calendar workout history view (`Workout -> Calendar` & `Account -> Dashboard -> Calendar`).
struct CalendarHistoryView: View {
    @Environment(OpenMotraAppState.self) private var appState
    @State private var displayedMonth = Date()
    @State private var didInitializeMonth = false
    @State private var pushedSession: WorkoutSession?
    @State private var multiDaySessions: [WorkoutSession] = []
    @State private var showMultiDayPicker = false

    var body: some View {
        let cal = Calendar.current
        let monthSessions = appState.sessions
            .filter { cal.isDate($0.startedAt, equalTo: displayedMonth, toGranularity: .month) }
            .sorted { $0.startedAt > $1.startedAt }

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                MonthCalendarCard(
                    displayedMonth: $displayedMonth,
                    sessions: appState.sessions
                ) { daySessions in
                    if daySessions.count == 1, let only = daySessions.first {
                        pushedSession = only
                    } else if daySessions.count > 1 {
                        multiDaySessions = daySessions
                        showMultiDayPicker = true
                    }
                }

 // Subtle legend matching MotraWorkoutTab semantic markers
                HStack(spacing: 16) {
                    legendItem(color: MotraTheme.calendarInternal, label: "Strength")
                    legendItem(color: MotraTheme.calendarExternal, label: "Cardio / External")
                    Spacer()
                }
                .padding(.horizontal, 4)

                if !monthSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(displayedMonth.formatted(.dateTime.month(.wide).year()))
                                .font(.subheadline.bold())
                                .foregroundStyle(MotraTheme.secondaryLabel)
                            Spacer()
                            Text(monthSessions.count == 1 ? "1 workout" : "\(MotraTheme.formatCount(monthSessions.count)) workouts")
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                        .padding(.horizontal, 4)

                        LazyVStack(spacing: 12) {
                            ForEach(monthSessions) { session in
                                WorkoutFeedCard(session: session, compact: true) {
                                    pushedSession = session
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 96)
        }
        .background(MotraTheme.primaryBackground.ignoresSafeArea())
        .navigationTitle("Calendar")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $pushedSession) { session in
            WorkoutDetailContent(session: session, isModal: false) {
                pushedSession = nil
            }
        }
        .confirmationDialog("Select Workout", isPresented: $showMultiDayPicker, titleVisibility: .visible) {
            ForEach(multiDaySessions) { session in
                Button("\(session.title) (\(session.startedAt.formatted(date: .omitted, time: .shortened)))") {
                    pushedSession = session
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onAppear {
            guard !didInitializeMonth else { return }
            didInitializeMonth = true
            if let latest = appState.sessions.first?.startedAt {
                displayedMonth = latest
            }
        }
    }

    private func legendItem(color: Color, label: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .font(.caption)
                .foregroundStyle(MotraTheme.secondaryLabel)
        }
    }
}

/// Monday-anchored month calendar card with OpenMotra Internal (blue) & External (purple) markers.
struct MonthCalendarCard: View {
    @Binding var displayedMonth: Date
    let sessions: [WorkoutSession]
    let onSelectDaySessions: ([WorkoutSession]) -> Void

    private let weekdayHeaders = ["M", "T", "W", "T", "F", "S", "S"]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let cal = Calendar.current
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: displayedMonth)) ?? displayedMonth
        let dayRange = cal.range(of: .day, in: .month, for: monthStart) ?? 1..<31
        let rawWeekday = cal.component(.weekday, from: monthStart)
        let firstWeekday = (rawWeekday + 5) % 7
        let monthTitle = monthStart.formatted(.dateTime.month(.wide).year())

        let sessionsByDay: [Int: [WorkoutSession]] = Dictionary(grouping: sessions.filter {
            cal.isDate($0.startedAt, equalTo: monthStart, toGranularity: .month)
        }) { cal.component(.day, from: $0.startedAt) }

        VStack(spacing: 12) {
            HStack {
                Text(monthTitle)
                    .font(.headline.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                Button {
                    displayedMonth = cal.date(byAdding: .month, value: -1, to: displayedMonth) ?? displayedMonth
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.caption.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .frame(width: 30, height: 30)
                        .background(MotraTheme.groupedSecondary, in: Circle())
                }
                .buttonStyle(.plain)

                Button {
                    displayedMonth = cal.date(byAdding: .month, value: 1, to: displayedMonth) ?? displayedMonth
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(MotraTheme.primaryLabel)
                        .frame(width: 30, height: 30)
                        .background(MotraTheme.groupedSecondary, in: Circle())
                }
                .buttonStyle(.plain)
            }

            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(weekdayHeaders.enumerated()).map { ("h-\($0.offset)", $0.element) }, id: \.0) { _, h in
                    Text(h)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MotraTheme.secondaryLabel)
                }

                ForEach((0..<firstWeekday).map { "p-\($0)" }, id: \.self) { _ in
                    Color.clear.frame(height: 34)
                }

                ForEach(dayRange.map { ("d-\($0)", $0) }, id: \.0) { _, day in
                    let daySessions = sessionsByDay[day] ?? []
                    let hasStrength = daySessions.contains { !$0.isCardioOnly }
                    let hasAny = !daySessions.isEmpty
                    let markerColor = hasStrength ? MotraTheme.calendarInternal : MotraTheme.calendarExternal

                    Button {
                        if !daySessions.isEmpty {
                            onSelectDaySessions(daySessions)
                        }
                    } label: {
                        ZStack {
                            if hasAny {
                                Circle()
                                    .fill(markerColor)
                                    .frame(width: 32, height: 32)
                            }
                            Text("\(day)")
                                .font(.caption.weight(hasAny ? .bold : .medium).monospacedDigit())
                                .foregroundStyle(hasAny ? .white : MotraTheme.primaryLabel.opacity(0.75))
                            if daySessions.count > 1 {
                                Circle()
                                    .fill(Color.white.opacity(0.9))
                                    .frame(width: 4, height: 4)
                                    .offset(y: 11)
                            }
                        }
                        .frame(height: 34)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasAny)
                }
            }
        }
        .padding(16)
        .motraCard(radius: 22)
    }
}
