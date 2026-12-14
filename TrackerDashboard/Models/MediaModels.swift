import Foundation

struct MediaStatus: Codable, Equatable {
    let ok: Bool
    let youtube: MediaSourceStatus
    let x: MediaSourceStatus
}

struct MediaSourceStatus: Codable, Equatable {
    let exists: Bool
    let path: String?
    let sizeBytes: Int?
    let modifiedAt: Double?
    let exportedAt: Date?
    let recordCount: Int?
    let recommendationRecordCount: Int?
    let exportedRecommendationRecordCount: Int?
    let watchPageMetaRecordCount: Int?
    let exportedWatchPageMetaRecordCount: Int?
    let interactionCount: Int?
    let firstEventAt: Date?
    let latestEventAt: Date?
}

struct MediaEventsResponse: Codable, Equatable {
    let events: [MediaEvent]
}

struct MediaSessionsResponse: Codable, Equatable {
    let sessions: [CloudMediaSession]
}

struct NudgeHistoryResponse: Codable, Equatable {
    let records: [NudgeHistoryEntry]
    let summary: NudgeHistorySummary
}

struct NudgeHistoryEntry: Codable, Identifiable, Equatable {
    let id: String
    let source: MediaSource
    let sentAt: Date
    let sessionStartedAt: Date
    let sessionMinutes: Int
    let dailyFreeTimeMinutes: Int
    let title: String
    let body: String
    let generator: String
    let angle: String
    let escalation: String
    let context: NudgeHistoryContext
    let outcome: String
    let closedAt: Date?
    let secondsToClose: Int?

    var date: String {
        Date.trackerDateFormatter.string(from: sentAt)
    }
}

struct NudgeHistoryContext: Codable, Equatable {
    let contentTitle: String?
    let contentAuthor: String?
    let actualWake: String?
    let minutesSinceWake: Int?
    let completedTaskCount: Int
    let suggestedTasks: [String]
}

struct NudgeHistorySummary: Codable, Equatable {
    let total: Int
    let evaluated: Int
    let strong: Int
    let moderate: Int
    let late: Int
    let ignored: Int
    let successRate: Double
    let aiCount: Int
    let angles: [NudgeAngleSummary]
}

struct NudgeAngleSummary: Codable, Identifiable, Equatable {
    let angle: String
    let successes: Int
    let failures: Int
    let successRate: Double

    var id: String { angle }
}

struct CloudMediaSession: Codable, Identifiable, Equatable {
    let id: String
    let source: MediaSource
    let startedAt: Date
    let endedAt: Date
    let durationSeconds: Int
    let active: Bool

    var date: String {
        Date.trackerDateFormatter.string(from: startedAt)
    }
}

struct MediaEvent: Codable, Identifiable, Equatable {
    let source: MediaSource
    let type: String
    let timestamp: Date
    let title: String
    let author: String
    let url: String
    let attentionSeconds: Int
    let metadata: MediaEventMetadata

    var id: String {
        "\(source.rawValue):\(metadata.sourceID):\(timestamp.timeIntervalSince1970)"
    }

    var date: String {
        Date.trackerDateFormatter.string(from: timestamp)
    }
}

enum MediaSource: String, Codable, Equatable {
    case youtube
    case x
}

struct MediaEventMetadata: Codable, Equatable {
    let videoId: String?
    let tweetId: String?
    let authorName: String?
    let tab: String?
    let mediaType: String?
    let completed: Bool?
    let maxPositionSeconds: Int?
    let metrics: [String: String]?

    var sourceID: String {
        videoId ?? tweetId ?? "unknown"
    }
}

struct MediaSnapshot: Codable, Equatable {
    var status: MediaStatus?
    var events: [MediaEvent]
    var sessions: [CloudMediaSession]?
    var fetchedAt: Date

    static var empty: MediaSnapshot {
        MediaSnapshot(status: nil, events: [], sessions: [], fetchedAt: .distantPast)
    }
}

struct MediaUsageSummary: Equatable {
    let youtubeMinutes: Int
    let xMinutes: Int
    let totalMinutes: Int
    let youtubeSessions: Int
    let xSessions: Int
    let longestSessionMinutes: Int

    var sessionCount: Int {
        youtubeSessions + xSessions
    }
}

struct MediaDailyUsage: Identifiable, Equatable {
    let date: String
    let youtubeMinutes: Int
    let xMinutes: Int
    let totalMinutes: Int

    var id: String { date }
}

extension MediaSnapshot {
    func trackedFreeTimeTimelineEntries(on date: String) -> [FreeTimeEntry] {
        if sessions != nil {
            return (sessions ?? []).filter { $0.date == date }.map { session in
                FreeTimeEntry(
                    id: "media-\(session.id)",
                    date: date,
                    label: session.source == .youtube ? "YouTube" : "X feed",
                    durationMinutes: max(1, Int(ceil(Double(session.durationSeconds) / 60))),
                    time: nil,
                    start: Date.trackerTimeFormatter.string(from: session.startedAt),
                    end: Date.trackerTimeFormatter.string(from: session.endedAt)
                )
            }
            .sorted { ($0.start ?? "", $0.label) < ($1.start ?? "", $1.label) }
        }
        return Dictionary(grouping: events.filter { $0.date == date }, by: \.source)
            .flatMap { source, events in
                usageSessions(for: events).map { session in
                    FreeTimeEntry(
                        id: "media-\(source.rawValue)-\(Int(session.start.timeIntervalSince1970))",
                        date: date,
                        label: source == .youtube ? "YouTube" : "X feed",
                        durationMinutes: max(1, Int(ceil(Double(session.attentionSeconds) / 60))),
                        time: nil,
                        start: Date.trackerTimeFormatter.string(from: session.start),
                        end: Date.trackerTimeFormatter.string(from: session.end)
                    )
                }
            }
            .sorted { ($0.start ?? "", $0.label) < ($1.start ?? "", $1.label) }
    }

    func usageSessions(for events: [MediaEvent]) -> [MediaTimelineUsageSession] {
        let maximumIdleGap: TimeInterval = 5 * 60
        var sessions: [MediaTimelineUsageSession] = []

        for event in events.sorted(by: { $0.timestamp < $1.timestamp }) {
            let attentionSeconds = max(event.attentionSeconds, estimatedAttentionSeconds(for: event))
            guard attentionSeconds > 0 else { continue }
            let eventEnd = event.timestamp.addingTimeInterval(TimeInterval(attentionSeconds))

            if var current = sessions.last,
               event.timestamp.timeIntervalSince(current.end) <= maximumIdleGap {
                current.end = max(current.end, eventEnd)
                current.attentionSeconds += attentionSeconds
                sessions[sessions.count - 1] = current
            } else {
                sessions.append(MediaTimelineUsageSession(
                    start: event.timestamp,
                    end: eventEnd,
                    attentionSeconds: attentionSeconds
                ))
            }
        }
        return sessions
    }

    private func estimatedAttentionSeconds(for event: MediaEvent) -> Int {
        switch event.source {
        case .youtube:
            return 0
        case .x:
            return 10
        }
    }

}

struct MediaTimelineUsageSession {
    let start: Date
    var end: Date
    var attentionSeconds: Int
}

extension MediaSnapshot {
    func trackedFreeTimeEntries(on date: String) -> [FreeTimeEntry] {
        if let sessions {
            let grouped = Dictionary(grouping: sessions.filter { $0.date == date }, by: \.source)
            return grouped.compactMap { source, sessions in
                let seconds = uniqueUsageSeconds(sessions)
                guard seconds > 0 else { return nil }
                return FreeTimeEntry(
                    id: "media-\(source.rawValue)-\(date)",
                    date: date,
                    label: source == .youtube ? "YouTube" : "X feed",
                    durationMinutes: Int((Double(seconds) / 60).rounded()),
                    time: nil,
                    start: sessions.map(\.startedAt).min().map(Date.trackerTimeFormatter.string(from:)),
                    end: nil
                )
            }
            .sorted { $0.label < $1.label }
        }
        let grouped = Dictionary(grouping: events.filter { $0.date == date }, by: \.source)
        return grouped.compactMap { source, events in
            let totalSeconds = uniqueUsageSeconds(events: events)
            guard totalSeconds > 0 else { return nil }
            return FreeTimeEntry(
                id: "media-\(source.rawValue)-\(date)",
                date: date,
                label: source == .youtube ? "YouTube" : "X feed",
                durationMinutes: Int((Double(totalSeconds) / 60).rounded()),
                time: nil,
                start: events.map(\.timestamp).min().map(Date.trackerTimeFormatter.string(from:)),
                end: nil
            )
        }
        .sorted { $0.label < $1.label }
    }

    func uniqueUsageSeconds(_ sessions: [CloudMediaSession]) -> Int {
        uniqueUsageSeconds(sessions.map { ($0.startedAt, $0.endedAt) })
    }

    func uniqueUsageSeconds(events: [MediaEvent]) -> Int {
        let intervals = Dictionary(grouping: events, by: \.source)
            .values
            .flatMap { usageSessions(for: $0) }
            .map { ($0.start, $0.end) }
        return uniqueUsageSeconds(intervals)
    }

    private func uniqueUsageSeconds(_ intervals: [(start: Date, end: Date)]) -> Int {
        let sorted = intervals
            .filter { $0.end > $0.start }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }

        var merged: [(start: Date, end: Date)] = []
        for interval in sorted {
            guard let previous = merged.last, interval.start <= previous.end else {
                merged.append(interval)
                continue
            }
            merged[merged.count - 1].end = max(previous.end, interval.end)
        }

        return merged.reduce(0) { total, interval in
            total + max(0, Int(interval.end.timeIntervalSince(interval.start)))
        }
    }
}
