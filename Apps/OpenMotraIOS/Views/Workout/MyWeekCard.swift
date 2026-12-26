import SwiftUI
import OpenMotraDomain

/// OpenMotra `My Week` card: 7 numbered day circles with weekday labels,
/// warm bronze weekly streak bolt, and circular weekly minutes progress ring.
struct MyWeekCard: View {
    let sessions: [WorkoutSession]
    let weeklyWorkoutTarget: Int

    private enum DayStatus {
        case none
        case internalWorkout
        case externalWorkout
    }

    var body: some View {
        let cal = mondayCalendar
        let today = Date()
        let startOfToday = cal.startOfDay(for: today)
        let weekday = cal.component(.weekday, from: today)
        let offsetToMonday = (weekday + 5) % 7
        let monday = cal.date(byAdding: .day, value: -offsetToMonday, to: startOfToday) ?? startOfToday
        let weekDates = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: monday) }
        let labels = ["MON", "TUE", "WED", "THU", "FRI", "SAT", "SUN"]

        let dayStatuses = buildDayStatuses(weekDates: weekDates, calendar: cal)
        let streakWeeks = PREngine.weeklyStreak(sessions: sessions, now: today, calendar: cal)
        let weekEnd = cal.date(byAdding: .day, value: 7, to: monday) ?? today
        let weekMinutes = Int(
            (sessions
                .filter { $0.startedAt >= monday && $0.startedAt < weekEnd }
                .compactMap(\.completedDurationSeconds)
                .reduce(0, +) / 60.0).rounded()
        )
        let targetMinutes = max(60, weeklyWorkoutTarget * 45)
        let progress = min(1.0, Double(weekMinutes) / Double(targetMinutes))

        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("My Week")
                    .font(.headline.bold())
                    .foregroundStyle(MotraTheme.primaryLabel)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MotraTheme.tertiaryLabel)
            }

            HStack(spacing: 0) {
                ForEach(Array(weekDates.enumerated()), id: \.offset) { idx, date in
                    let dayNum = cal.component(.day, from: date)
                    let isToday = cal.isDate(date, inSameDayAs: today)
                    let status = dayStatuses[date] ?? .none

                    VStack(spacing: 6) {
                        ZStack {
                            Circle()
                                .fill(circleFill(status: status, isToday: isToday))
                                .frame(width: 36, height: 36)
                            if isToday && status == .none {
                                Circle()
                                    .stroke(MotraTheme.primaryLabel.opacity(0.28), lineWidth: 1.5)
                                    .frame(width: 36, height: 36)
                            }
                            Text("\(dayNum)")
                                .font(.subheadline.weight(isToday || status != .none ? .bold : .medium).monospacedDigit())
                                .foregroundStyle(status == .none ? MotraTheme.primaryLabel : (status == .internalWorkout ? MotraTheme.accentInk : .white))
                        }

                        Text(labels[idx])
                            .font(.system(size: 10, weight: isToday ? .bold : .medium))
                            .foregroundStyle(isToday ? MotraTheme.primaryLabel : MotraTheme.secondaryLabel)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            Rectangle()
                .fill(MotraTheme.quaternaryLabel)
                .frame(height: 0.75)

            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(MotraTheme.bronze)
                        .frame(width: 26)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(MotraTheme.formatCount(streakWeeks))
                                .font(.title2.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Text(streakWeeks == 1 ? "Week" : "Weeks")
                                .font(.subheadline)
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                        Text("current streak")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .stroke(MotraTheme.bronzeSoft, lineWidth: 5)
                            .frame(width: 38, height: 38)
                        Circle()
                            .trim(from: 0, to: max(progress, weekMinutes > 0 ? 0.04 : 0))
                            .stroke(MotraTheme.bronze, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 38, height: 38)
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(weekMinutes > 0 ? MotraTheme.bronze : MotraTheme.tertiaryLabel)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text(MotraTheme.formatCount(weekMinutes))
                                .font(.title2.bold().monospacedDigit())
                                .foregroundStyle(MotraTheme.primaryLabel)
                            Text("/ \(MotraTheme.formatCount(targetMinutes))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(MotraTheme.secondaryLabel)
                        }
                        Text("minutes")
                            .font(.caption)
                            .foregroundStyle(MotraTheme.secondaryLabel)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .motraCard(radius: 22)
    }

    private var mondayCalendar: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }

    private func buildDayStatuses(weekDates: [Date], calendar: Calendar) -> [Date: DayStatus] {
        var result: [Date: DayStatus] = [:]
        let validDays = Set(weekDates)
        for session in sessions {
            let day = calendar.startOfDay(for: session.startedAt)
            guard validDays.contains(day) else { continue }
            if !session.isCardioOnly {
                result[day] = .internalWorkout
            } else if result[day] == nil {
                result[day] = .externalWorkout
            }
        }
        return result
    }

    private func circleFill(status: DayStatus, isToday: Bool) -> Color {
        switch status {
        case .internalWorkout: return MotraTheme.calendarInternal
        case .externalWorkout: return MotraTheme.calendarExternal
        case .none: return isToday ? MotraTheme.groupedSecondary : MotraTheme.groupedSecondary.opacity(0.75)
        }
    }
}
