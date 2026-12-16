import Foundation

struct NudgeSettingsRequest: Codable {
    let enabled: Bool
    let initialDelayMinutes: Int
    let repeatIntervalMinutes: Int
}

struct NudgeDeviceRequest: Codable {
    let token: String
    let environment: String
}

struct LiveActivityDeviceRequest: Codable {
    let token: String
    let environment: String
}

#if os(iOS)
struct MorningLiveActivityRequest: Codable {
    let date: String
    let greeting: String
    let staleAt: Date
    let suggestions: [TaskLiveActivityAttributes.Suggestion]
}
#endif

struct NudgeCommandRequest: Codable {
    let command: String
    let minutes: Int?
}

struct NudgeAPIResponse: Codable {
    let ok: Bool
}

struct CreateTaskRequest: Codable, Equatable {
    var date: String
    var task: String
    var category: String
    var comment: String?
    var priority: Int?
    var estimateMinutes: Int?
    var start: String? = nil
    var stop: String? = nil
    var status: TaskStatus? = nil
    var source: String? = nil
    var sourceId: String? = nil
    var importedAt: String? = nil
    var taskId: String? = nil
}

enum GapActivity: String, CaseIterable {
    case task = "Task"
    case privateTime = "Private time"
    case freeTime = "Free time"

    static let timeOnlySource = "gap-time"

    func request(date: String, start: String, stop: String, name: String, category: String,
                 comment: String, priority: Int, estimateMinutes: Int) -> CreateTaskRequest? {
        let title = self == .task ? name.trimmingCharacters(in: .whitespacesAndNewlines) : rawValue
        guard !title.isEmpty, let from = TrackerTime.minute(start), let to = TrackerTime.minute(stop),
              from < to else { return nil }
        let savedCategory: String = switch self {
        case .task: category.trimmingCharacters(in: .whitespacesAndNewlines)
        case .privateTime: "Life"
        case .freeTime: "Free time"
        }
        let note = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        return CreateTaskRequest(date: date, task: title, category: savedCategory,
            comment: note.isEmpty ? nil : note, priority: self == .task ? priority : nil,
            estimateMinutes: self == .task ? estimateMinutes : nil, start: start, stop: stop,
            status: .logged, source: self == .task ? "ios-gap-fill" : Self.timeOnlySource,
            importedAt: ISO8601DateFormatter().string(from: Date()))
    }
}

struct TaskPatchRequest: Codable, Equatable {
    var priority: Int?
    var estimateMinutes: Int?
    var comment: String?
    var delay: String?
    var start: String?
    var stop: String?
    var status: TaskStatus?
    var clearsStop = false
    var finishBook: Bool?
    var readingMinutesLeft: Int?

    enum CodingKeys: String, CodingKey {
        case priority
        case estimateMinutes
        case comment
        case delay
        case start
        case stop
        case status
        case finishBook
        case readingMinutesLeft
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(priority, forKey: .priority)
        try container.encodeIfPresent(estimateMinutes, forKey: .estimateMinutes)
        try container.encodeIfPresent(comment, forKey: .comment)
        try container.encodeIfPresent(delay, forKey: .delay)
        try container.encodeIfPresent(start, forKey: .start)
        if clearsStop {
            try container.encodeNil(forKey: .stop)
        } else {
            try container.encodeIfPresent(stop, forKey: .stop)
        }
        try container.encodeIfPresent(status, forKey: .status)
        try container.encodeIfPresent(finishBook, forKey: .finishBook)
        try container.encodeIfPresent(readingMinutesLeft, forKey: .readingMinutesLeft)
    }
}

enum ReadingTimeInput {
    static func total(hours: String, minutes: String) -> Int? {
        guard !hours.isEmpty || !minutes.isEmpty,
              hours.allSatisfy(\.isNumber), minutes.allSatisfy(\.isNumber),
              let h = Int(hours.isEmpty ? "0" : hours), let m = Int(minutes.isEmpty ? "0" : minutes),
              m < 60, h <= (Int.max - m) / 60 else { return nil }
        return h * 60 + m
    }
}

struct SleepScoreUpdate: Codable {
    let date: String
    let appleSleepScore: Int?
    let onlyIfMissing: Bool

    enum CodingKeys: String, CodingKey { case date, appleSleepScore, onlyIfMissing }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(date, forKey: .date)
        // Explicit null clears the shared score. A missing field is invalid.
        try container.encode(appleSleepScore, forKey: .appleSleepScore)
        try container.encode(onlyIfMissing, forKey: .onlyIfMissing)
    }
}

struct WorkAheadRequest: Codable {
    let task: String
    let taskId: String?
    let date: String
    let today: String
    let start: String

    init(_ row: ScheduleItem, at now: Date) {
        task = row.task
        taskId = row.taskId
        date = row.date
        today = Date.trackerDateFormatter.string(from: now)
        start = Date.trackerTimeFormatter.string(from: now)
    }
}

struct CompleteTaskRequest: Codable, Equatable {
    var source: String
    var stop: String?
}

struct CaffeineRequest: Codable, Equatable {
    var date: String
    var label: String
    var time: String
}

struct FoodRequest: Codable, Equatable {
    var date: String
    var time: String
    var mealContext: String
    var item: String
    var amount: String?
    var location: String?
    var notes: String?
    var confidence: String?
}

struct SleepRequest: Codable, Equatable {
    var date: String
    var sleepHours: Double?
    var alarmTime: String?
    var oversleptHours: Double?
    var sleepStart: String?
    var plannedWake: String?
    var actualWake: String?
}
