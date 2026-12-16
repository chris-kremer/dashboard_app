import Foundation

/// A small, credential-free projection shared with the paired Watch. The
/// complication process only needs this value, never the main app database.
struct WatchDay: Codable, Equatable {
    struct Item: Identifiable, Codable, Equatable {
        let id: String
        let key: String
        let title: String
        let category: String
        let estimate: Int?
        let started: Date?
        let stopped: Date?
        let reading: Bool
        let planned: String?
        var running: Bool { started != nil && stopped == nil }
        var paused: Bool { started != nil && stopped != nil }
    }
    struct Block: Identifiable, Codable, Equatable {
        let id: UUID
        let start: Int
        let end: Int
        let title: String
        let key: String?
        let done: Bool
        var time: String { String(format: "%02d:%02d", start / 60, start % 60) }
    }
    let timestamp: Date
    let day: String
    let demo: Bool
    let score: Int
    let points: [Int]
    let coverage: Int
    let productive: Int
    let hours: [Int]
    let finished: Int
    let open: Int
    let sleepMinutes: Int?
    let drinks: Int
    let meals: Int
    let choices: [String]
    var items: [Item]
    var blocks: [Block]

    var focus: Item? { items.first(where: \.running) ?? items.first }
    func isToday(_ now: Date) -> Bool { Calendar.current.isDate(timestamp, inSameDayAs: now) }
    func currentBlock(at now: Date) -> Block? {
        let minute = Calendar.current.component(.hour, from: now) * 60 + Calendar.current.component(.minute, from: now)
        return blocks.first { !$0.done && $0.end > minute }
    }
    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
    static var group: UserDefaults? { UserDefaults(suiteName: "group.com.chriskremer.tracker") }
    static func cached(at now: Date = Date()) -> Self? {
        guard let data = group?.data(forKey: "watch.day.v1"),
              let day = try? JSONDecoder().decode(Self.self, from: data), day.isToday(now) else { return nil }
        return day
    }
    func cache() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        Self.group?.set(data, forKey: "watch.day.v1")
    }
    static func example(now: Date) -> Self {
        Self(timestamp: now, day: "", demo: true, score: 76, points: [29, 14, 18, 15], coverage: 83,
             productive: 145, hours: [0,0,0,0,0,0,0,0,10,40,20,0,0,45,20,10,0,0,0,0,0,0,0,0], finished: 5, open: 3, sleepMinutes: 474, drinks: 1, meals: 2, choices: [],
             items: [Item(id: "sample", key: "sample", title: "Design review", category: "Work", estimate: 30,
                          started: now.addingTimeInterval(-763), stopped: nil, reading: false, planned: nil),
                     Item(id: "walk", key: "walk", title: "Evening walk", category: "Sports", estimate: 25,
                          started: nil, stopped: nil, reading: false, planned: "Planned · 19:30"),
                     Item(id: "book", key: "book", title: "Read a chapter", category: "Life", estimate: 15,
                          started: nil, stopped: nil, reading: true, planned: nil)], blocks: [])
    }
}

struct WatchRequest: Codable {
    enum Action: String, Codable { case refresh, start, pause, complete, task, coffee, meal, personal, free }
    var action: Action
    var date: String
    var demo: Bool
    var item: WatchDay.Item?
    var text = ""
    var category = ""
    var minutes = 15
}
struct WatchReply: Codable {
    var day: WatchDay?
    var error: String?
    var saved = false
}
