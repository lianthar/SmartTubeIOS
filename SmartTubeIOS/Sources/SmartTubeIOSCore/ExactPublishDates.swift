import Foundation
import OSLog

private let datesLog = Logger(subsystem: appSubsystem, category: "ExactPublishDates")

// MARK: - ExactPublishDates
//
// Optional exact upload dates from the official YouTube Data API v3 (`videos.list`).
//
// InnerTube only gives a rounded relative age ("4d ago", "2 years ago"), from which
// `parseRelativeDate` works out an approximate `publishedAt`. When the user enters their own
// Data API key in Settings, feeds are passed through `apply(to:)`, which looks up the exact
// `snippet.publishedAt` for up to 50 videos per request (1 quota unit each request, so a
// personal key's 10,000 daily units cover thousands of feed loads) and replaces the
// approximate date. Without a key this does nothing and makes no requests.
//
// Exact dates never change, so they are cached for the life of the process. A key that is
// rejected or out of quota pauses lookups for an hour rather than retrying on every feed.

public actor ExactPublishDates {

    public static let shared = ExactPublishDates()

    /// Outcome of the last lookup, shown in Settings.
    public enum Status: Sendable, Equatable {
        case off
        case ready
        case working(lastBatch: Int)
        case failed(String)
    }

    public typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    static let endpoint = "https://www.googleapis.com/youtube/v3/videos"
    static let batchSize = 50
    static let pauseAfterFailure: TimeInterval = 3_600
    static let cacheLimit = 5_000

    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private var apiKey = ""
    private var cache: [String: Date] = [:]
    private var pausedUntil: Date?
    public private(set) var status: Status = .off

    public init(
        fetch: Fetch? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        if let fetch {
            self.fetch = fetch
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 6
            config.timeoutIntervalForResource = 10
            let session = URLSession(configuration: config)
            self.fetch = { request in try await session.data(for: request) }
        }
        self.now = now
    }

    /// Sets the user's key. An empty key turns lookups off.
    public func setAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != apiKey else { return }
        apiKey = trimmed
        pausedUntil = nil
        status = trimmed.isEmpty ? .off : .ready
    }

    public var isEnabled: Bool { !apiKey.isEmpty }

    /// Replaces approximate dates in `group` with exact ones where the API knows them.
    /// Never throws: on any failure the group is returned with its approximate dates.
    public func apply(to group: VideoGroup) async -> VideoGroup {
        await apply(to: [group])[0]
    }

    public func apply(to groups: [VideoGroup]) async -> [VideoGroup] {
        guard isEnabled, !groups.isEmpty else { return groups }
        let wanted = groups.flatMap(\.videos).filter(Self.wantsExactDate).map(\.id)
        await lookUp(Array(Set(wanted)))
        return groups.map { group in
            var group = group
            group.videos = group.videos.map(withCachedDate)
            return group
        }
    }

    /// Checks the key against one well-known video, for the Settings "Check key" button.
    public func checkKey() async -> Status {
        guard isEnabled else { return .off }
        pausedUntil = nil
        let probe = "jNQXAC9IVRw"  // "Me at the zoo", the first YouTube video
        cache[probe] = nil
        await lookUp([probe])
        return status
    }

    // MARK: - Internals

    static func wantsExactDate(_ video: Video) -> Bool {
        !video.isLive && !video.isUpcoming && !video.id.isEmpty
    }

    private func withCachedDate(_ video: Video) -> Video {
        guard Self.wantsExactDate(video), let exact = cache[video.id] else { return video }
        var video = video
        video.publishedAt = exact
        // The card prefers the raw relative text for older videos; clearing it lets the
        // card show the exact date instead.
        video.publishedTimeText = nil
        return video
    }

    private func lookUp(_ ids: [String]) async {
        if let pausedUntil, now() < pausedUntil { return }
        let missing = ids.filter { cache[$0] == nil }
        guard !missing.isEmpty else { return }
        for start in stride(from: 0, to: missing.count, by: Self.batchSize) {
            let batch = Array(missing[start..<min(start + Self.batchSize, missing.count)])
            guard await lookUpBatch(batch) else { return }
        }
    }

    /// Returns false when lookups should stop (key rejected, quota, network down).
    private func lookUpBatch(_ ids: [String]) async -> Bool {
        guard let request = Self.request(ids: ids, key: apiKey) else { return false }
        do {
            let (data, response) = try await fetch(request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                fail(Self.errorMessage(status: code, body: data))
                return false
            }
            let dates = Self.parseDates(data)
            if cache.count + dates.count > Self.cacheLimit { cache.removeAll() }
            cache.merge(dates) { _, new in new }
            status = .working(lastBatch: dates.count)
            datesLog.notice("exact dates: \(dates.count, privacy: .public) of \(ids.count, privacy: .public)")
            return true
        } catch {
            fail("YouTube's API could not be reached (\(error.localizedDescription)).")
            return false
        }
    }

    private func fail(_ message: String) {
        status = .failed(message)
        pausedUntil = now().addingTimeInterval(Self.pauseAfterFailure)
        datesLog.error("exact dates paused for an hour: \(message, privacy: .public)")
    }

    static func request(ids: [String], key: String) -> URLRequest? {
        guard var components = URLComponents(string: endpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "fields", value: "items(id,snippet(publishedAt))"),
            URLQueryItem(name: "id", value: ids.joined(separator: ",")),
            URLQueryItem(name: "maxResults", value: String(batchSize)),
            URLQueryItem(name: "key", value: key),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        // Keys restricted to an iOS app are checked against this header.
        if let bundleID = Bundle.main.bundleIdentifier {
            request.setValue(bundleID, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        }
        return request
    }

    static func parseDates(_ data: Data) -> [String: Date] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let items = json["items"] as? [[String: Any]]
        else { return [:] }
        let formatter = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var dates: [String: Date] = [:]
        for item in items {
            guard let id = item["id"] as? String,
                let text = (item["snippet"] as? [String: Any])?["publishedAt"] as? String,
                let date = formatter.date(from: text) ?? fractional.date(from: text)
            else { continue }
            dates[id] = date
        }
        return dates
    }

    static func errorMessage(status: Int, body: Data) -> String {
        let error = (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["error"] as? [String: Any]
        let reason = ((error?["errors"] as? [[String: Any]])?.first?["reason"] as? String) ?? ""
        let message = error?["message"] as? String
        if (message ?? "").localizedCaseInsensitiveContains("API key not valid") || reason == "keyInvalid" {
            return "Google rejected the key. Check it was copied in full."
        }
        switch reason {
        case "quotaExceeded", "dailyLimitExceeded":
            return "The key's daily quota is used up; exact dates resume when it resets."
        case "accessNotConfigured", "SERVICE_DISABLED":
            return "YouTube Data API v3 is not enabled for this key's Google Cloud project."
        case "forbidden", "ipRefererBlocked", "API_KEY_IOS_APP_BLOCKED":
            return "The key's restrictions don't allow this app."
        default:
            return "YouTube's API refused the request (HTTP \(status))" + (message.map { ": \($0)" } ?? ".")
        }
    }
}
