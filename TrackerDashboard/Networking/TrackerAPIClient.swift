import Foundation

actor TrackerAPIClient {
    static let shared = TrackerAPIClient()

    private let session: URLSession
    private let settings: AppSettings
    private let testStore: LocalTestStore
    private let testDataOverride: Bool?
    private let tokenOverride: String?
    private let baseURLOverride: String?
    private let allowsKeychainInteraction: Bool
    private var usesTestData: Bool { testDataOverride ?? settings.usesLocalTestData }

    init(session: URLSession = .shared, settings: AppSettings = .shared,
         testStore: LocalTestStore = .shared, usesTestData: Bool? = nil,
         tokenOverride: String? = nil, baseURLOverride: String? = nil,
         allowsKeychainInteraction: Bool = true) {
        self.session = session
        self.settings = settings
        self.testStore = testStore
        self.testDataOverride = usesTestData
        self.tokenOverride = tokenOverride
        self.baseURLOverride = baseURLOverride
        self.allowsKeychainInteraction = allowsKeychainInteraction
    }

    func fetchSnapshot(date: String = Date.trackerDateFormatter.string(from: Date()), timeout: TimeInterval? = nil) async throws -> TrackerSnapshot {
        var components = URLComponents(url: try baseURL().appendingPathComponent("snapshot"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "date", value: date)]
        guard let url = components?.url else { throw APIError.invalidURL }
        var request = URLRequest(url: url)
        if let timeout { request.timeoutInterval = timeout }
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return try await send(request, responseType: TrackerSnapshot.self)
    }

    func fetchDayPlans(from day: String, backend: String, todayOnly: Bool = false) async throws -> [PlanRecord] {
        struct Index: Decodable { let plans: [PlanRecord] }
        guard !usesTestData, settings.apiBaseURL == backend else { throw CancellationError() }
        var components = URLComponents(url: try baseURL().appendingPathComponent("plans"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: todayOnly ? "date" : "from", value: day)]
        guard let url = components?.url else { throw APIError.invalidURL }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: todayOnly ? 4 : 10)
        let result = try await send(request, responseType: Index.self)
        guard result.plans.allSatisfy({ $0.valid && (todayOnly ? $0.date == day : $0.date >= day) }) else {
            throw APIError.invalidResponse
        }
        return result.plans
    }

#if !os(watchOS)
    func uploadPlan(_ record: PlanRecord, backend: String) async throws -> PlanRecord {
        guard !usesTestData, settings.apiBaseURL == backend else { throw CancellationError() }
        return try await sendJSON(record, method: "PUT", path: "plans/" + record.date, responseType: PlanRecord.self)
    }

    func registerPlanDevice(token: String, environment: String, alerts: Bool, backend: String) async throws -> Bool {
        struct Device: Encodable { let token, environment: String; let alerts: Bool }
        struct Registration: Decodable { let enabled: Bool }
        guard !usesTestData, settings.apiBaseURL == backend else { throw CancellationError() }
        let device = Device(token: token, environment: environment, alerts: alerts)
        return try await sendJSON(device, method: "PUT", path: "plans/device", responseType: Registration.self).enabled
    }
#endif

    func createTask(_ request: CreateTaskRequest) async throws -> ScheduleItem {
        try await sendJSON(request, method: "POST", path: "tasks", responseType: ScheduleItem.self)
    }

    func fetchProjects() async throws -> ProjectCatalog {
        try await send(URLRequest(url: try baseURL().appendingPathComponent("projects")), responseType: ProjectCatalog.self)
    }

    func saveProjects(_ catalog: ProjectCatalog) async throws -> ProjectCatalog {
        var metadata = catalog
        metadata.schedule = []
        return try await sendJSON(metadata, method: "PUT", path: "projects", responseType: ProjectCatalog.self)
    }

    func linkProjectTasks(_ request: ProjectLinkRequest) async throws -> ProjectCatalog {
        try await sendJSON(request, method: "POST", path: "projects/link", responseType: ProjectCatalog.self)
    }

    func resolveProjectTask(_ request: ProjectResolutionRequest) async throws -> ProjectCatalog {
        try await sendJSON(request, method: "POST", path: "projects/resolve", responseType: ProjectCatalog.self)
    }

    func updateTask(rowNumber: Int, patch: TaskPatchRequest) async throws -> ScheduleItem {
        try await sendJSON(patch, method: "PATCH", path: "tasks/\(rowNumber)", responseType: ScheduleItem.self)
    }

    func moveTask(rowNumber: Int, request: MoveRequest) async throws -> MoveReceipt {
        try await sendJSON(request, method: "POST", path: "tasks/\(rowNumber)/move", responseType: MoveReceipt.self)
    }

    func resumeWatchTask(_ row: ScheduleItem, at now: Date) async throws -> ScheduleItem {
        let input = WorkAheadRequest(row, at: now)
        let result = try await sendJSON(input, method: "POST", path: "tasks/\(row.rowNumber)/resume",
                                        responseType: ScheduleItem.self)
        guard result.date == input.today, result.status == .inProgress, result.start != nil, result.stop == nil,
              result.rowNumber != row.rowNumber, row.taskId == nil || row.taskId == result.taskId else {
            throw APIError.invalidResponse
        }
        return result
    }

    func workAhead(_ row: ScheduleItem, at now: Date) async throws -> ScheduleItem {
        let input = WorkAheadRequest(row, at: now)
        let result = try await sendJSON(input, method: "POST", path: "tasks/\(row.rowNumber)/work-ahead",
                                        responseType: ScheduleItem.self)
        guard result.date == input.today, result.status == .inProgress, result.start != nil, result.stop == nil,
              result.originalScheduleDate == (row.originalScheduleDate ?? row.date),
              result.taskId != nil, row.taskId == nil || result.taskId == row.taskId else { throw APIError.invalidResponse }
        return result
    }

    func completeTask(rowNumber: Int, source: String, stop: String? = nil) async throws -> ScheduleItem {
        try await sendJSON(CompleteTaskRequest(source: source, stop: stop), method: "POST", path: "tasks/\(rowNumber)/complete", responseType: ScheduleItem.self)
    }

    func logCaffeine(_ request: CaffeineRequest) async throws -> CaffeineEntry {
        try await sendJSON(request, method: "POST", path: "caffeine", responseType: CaffeineEntry.self)
    }

    func logFood(_ request: FoodRequest) async throws -> FoodEntry {
        try await sendJSON(request, method: "POST", path: "food", responseType: FoodEntry.self)
    }

    func upsertSleep(_ request: SleepRequest) async throws -> SleepEntry {
        try await sendJSON(request, method: "POST", path: "sleep", responseType: SleepEntry.self)
    }

    func fetchHealthSleep(date: String) async throws -> HealthSleepEntry? {
        struct Record: Decodable { let sleep: HealthSleepEntry? }
        var components = URLComponents(url: try baseURL().appendingPathComponent("health/sleep"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "date", value: date)]
        guard let url = components?.url else { throw APIError.invalidURL }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        let record = try await send(request, responseType: Record.self)
        guard record.sleep == nil || record.sleep?.date == date else { throw APIError.invalidResponse }
        return record.sleep
    }

    func saveSleepScore(_ update: SleepScoreUpdate) async throws -> Int? {
        struct Saved: Decodable { let date: String; let appleSleepScore: Int? }
        let saved = try await sendJSON(update, method: "PATCH", path: "health/sleep", responseType: Saved.self)
        guard saved.date == update.date, saved.appleSleepScore.map({ (0...100).contains($0) }) ?? true,
              update.onlyIfMissing || saved.appleSleepScore == update.appleSleepScore else { throw APIError.invalidResponse }
        return saved.appleSleepScore
    }

    func syncHealthSleep(_ sleep: HealthSleepEntry) async throws -> HealthSleepEntry {
        try await sendJSON(sleep, method: "PUT", path: "health/sleep", responseType: HealthSleepEntry.self)
    }

    func updateNudgeSettings(_ request: NudgeSettingsRequest) async throws {
        _ = try await sendJSON(request, method: "PUT", path: "nudge/settings", responseType: NudgeAPIResponse.self)
    }

    func registerNudgeDevice(_ request: NudgeDeviceRequest) async throws {
        _ = try await sendJSON(request, method: "POST", path: "nudge/devices", responseType: NudgeAPIResponse.self)
    }

    func registerLiveActivityDevice(_ request: LiveActivityDeviceRequest) async throws {
        _ = try await sendJSON(request, method: "POST", path: "nudge/live-activity-devices", responseType: NudgeAPIResponse.self)
    }

#if os(iOS)
    func startMorningLiveActivity(_ request: MorningLiveActivityRequest) async throws {
        _ = try await sendJSON(request, method: "POST", path: "nudge/morning-live-activity", responseType: NudgeAPIResponse.self)
    }
#endif

    func sendNudgeCommand(_ request: NudgeCommandRequest) async throws {
        _ = try await sendJSON(request, method: "POST", path: "nudge/command", responseType: NudgeAPIResponse.self)
    }

    func sendTestNudge() async throws {
        _ = try await sendJSON(NudgeCommandRequest(command: "test", minutes: nil), method: "POST", path: "nudge/test", responseType: NudgeAPIResponse.self)
    }

    func fetchMediaSessions() async throws -> MediaSessionsResponse {
        try await send(URLRequest(url: try baseURL().appendingPathComponent("media/sessions")), responseType: MediaSessionsResponse.self)
    }

    func fetchNudgeHistory(limit: Int = 100) async throws -> NudgeHistoryResponse {
        var components = URLComponents(url: try baseURL().appendingPathComponent("nudge/history"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        guard let url = components?.url else { throw APIError.invalidURL }
        return try await send(URLRequest(url: url), responseType: NudgeHistoryResponse.self)
    }

    private func sendJSON<Request: Encodable, Response: Decodable>(
        _ body: Request,
        method: String,
        path: String,
        responseType: Response.Type
    ) async throws -> Response {
        var request = URLRequest(url: try baseURL().appendingPathComponent(path))
        if path.hasPrefix("plans/") || path == "sleep" || path == "health/sleep" { request.timeoutInterval = 12 }
        request.httpMethod = method
        request.httpBody = try TrackerJSON.encoder.encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request, responseType: responseType)
    }

    private func send<Response: Decodable>(_ request: URLRequest, responseType: Response.Type) async throws -> Response {
        // This guard covers every endpoint, including APNs registration. Never
        // fall back to the network when an isolated test operation fails.
        if usesTestData {
            return try TrackerJSON.decoder.decode(Response.self, from: testStore.respond(to: request))
        }
        var request = request
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = (tokenOverride ?? (allowsKeychainInteraction ? settings.apiToken
            : (KeychainStore.shared.token(allowInteraction: false) ?? "")))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !allowsKeychainInteraction && token.isEmpty {
            throw APIError.httpStatus(401, "Open Pumpkin Planner to reconnect this widget.")
        }
        if !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard 200..<300 ~= httpResponse.statusCode else {
            let message = String(data: data, encoding: .utf8)
            throw APIError.httpStatus(httpResponse.statusCode, message)
        }
        return try TrackerJSON.decoder.decode(Response.self, from: data)
    }

    private func baseURL() throws -> URL {
        if usesTestData { return URL(string: "https://local-test.invalid")! }
        guard let url = URL(string: (baseURLOverride ?? settings.apiBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased()) else {
            throw APIError.invalidURL
        }
        return url
    }
}

enum APIError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpStatus(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "The API base URL is invalid."
        case .invalidResponse:
            "The server returned an invalid response."
        case .httpStatus(let status, let message):
            "API request failed with HTTP \(status)\(message.map { ": \($0)" } ?? "")."
        }
    }
}
