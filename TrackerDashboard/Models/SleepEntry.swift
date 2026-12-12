import Foundation

struct SleepEntry: Codable, Equatable {
    let date: String
    let sleepHours: Double?
    let alarmTime: String?
    let oversleptHours: Double?
    let sleepStart: String?
    let plannedWake: String?
    let actualWake: String?
}

extension SleepRequest {
    /// The record belongs to the wake date. Anchor the alarm to the closest
    /// occurrence to wake-up so an early rise never becomes a 23-hour delay.
    static func night(endingOn day: Date, bedtime: Date, alarm: Date, wake: Date,
                      calendar: Calendar = .current) -> SleepRequest? {
        func clock(_ value: Date) -> Date? {
            calendar.date(bySettingHour: calendar.component(.hour, from: value),
                          minute: calendar.component(.minute, from: value), second: 0, of: day)
        }
        guard var start = clock(bedtime), let end = clock(wake), let target = clock(alarm),
              start != end else { return nil }
        if start > end {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  let previous = calendar.date(bySettingHour: calendar.component(.hour, from: bedtime),
                    minute: calendar.component(.minute, from: bedtime), second: 0, of: yesterday) else { return nil }
            start = previous
        }
        let alarmDate = (-1...1).compactMap { calendar.date(byAdding: .day, value: $0, to: target) }
            .min { abs($0.timeIntervalSince(end)) < abs($1.timeIntervalSince(end)) } ?? target
        let formatter = Date.trackerTimeFormatter
        let alarmTime = formatter.string(from: target)
        return SleepRequest(date: Date.trackerDateFormatter.string(from: day),
            sleepHours: end.timeIntervalSince(start) / 3600, alarmTime: alarmTime,
            oversleptHours: max(0, end.timeIntervalSince(alarmDate)) / 3600,
            sleepStart: formatter.string(from: start), plannedWake: alarmTime, actualWake: formatter.string(from: end))
    }
}
