import Foundation
import Testing

@testable import SmartTubeIOSCore

// MARK: - ExactPublishDatesTests (#9)
//
// The optional YouTube Data API key swaps approximate dates ("4d ago") for exact ones.
// All requests go through an injected fake; nothing here reaches the network.

private actor FakeYouTubeAPI {
    var requests: [URLRequest] = []
    var status = 200
    var body: (_ ids: [String]) -> Data = { ids in
        let items = ids.map { #"{"id":"\#($0)","snippet":{"publishedAt":"2024-03-05T06:07:08Z"}}"# }
        return Data(#"{"items":[\#(items.joined(separator: ","))]}"#.utf8)
    }

    func respond(_ request: URLRequest) -> (Data, URLResponse) {
        requests.append(request)
        let ids =
            URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "id" }?.value?.split(separator: ",").map(String.init) ?? []
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body(ids), response)
    }

    func fail(status: Int, json: String) {
        self.status = status
        body = { _ in Data(json.utf8) }
    }
}

private func video(_ id: String, live: Bool = false) -> Video {
    var v = Video(id: id, title: id, channelTitle: "Channel")
    v.publishedAt = Date(timeIntervalSinceNow: -4 * 86_400)
    v.publishedTimeText = "4d ago"
    v.isLive = live
    return v
}

private func lookup(_ api: FakeYouTubeAPI) -> ExactPublishDates {
    ExactPublishDates(fetch: { request in await api.respond(request) })
}

private let exact = ISO8601DateFormatter().date(from: "2024-03-05T06:07:08Z")!

@Suite("Exact upload dates from the YouTube Data API (#9)")
struct ExactPublishDatesTests {

    @Test("without a key nothing is requested and dates are unchanged")
    func noKey() async {
        let api = FakeYouTubeAPI()
        let dates = lookup(api)
        let group = VideoGroup(title: "Home", videos: [video("a")])
        let result = await dates.apply(to: group)
        #expect(result.videos[0].publishedTimeText == "4d ago")
        #expect(await api.requests.isEmpty)
    }

    @Test("with a key, exact dates replace approximate ones and the relative text is cleared")
    func exactDates() async throws {
        let api = FakeYouTubeAPI()
        let dates = lookup(api)
        await dates.setAPIKey("  KEY123  ")
        let result = await dates.apply(to: VideoGroup(title: "Home", videos: [video("a"), video("b")]))
        #expect(result.videos.map(\.publishedAt) == [exact, exact])
        #expect(result.videos.allSatisfy { $0.publishedTimeText == nil })
        let request = try #require(await api.requests.first)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.first { $0.name == "key" }?.value == "KEY123")
        #expect(query.first { $0.name == "part" }?.value == "snippet")
    }

    @Test("dates are cached: a second load makes no request")
    func cached() async {
        let api = FakeYouTubeAPI()
        let dates = lookup(api)
        await dates.setAPIKey("KEY")
        let group = VideoGroup(title: "Home", videos: [video("a")])
        _ = await dates.apply(to: group)
        let again = await dates.apply(to: group)
        #expect(again.videos[0].publishedAt == exact)
        #expect(await api.requests.count == 1)
    }

    @Test("ids are sent 50 per request, across several groups")
    func batches() async {
        let api = FakeYouTubeAPI()
        let dates = lookup(api)
        await dates.setAPIKey("KEY")
        let rows = [
            VideoGroup(title: "A", videos: (0..<70).map { video("a\($0)") }),
            VideoGroup(title: "B", videos: (0..<10).map { video("b\($0)") }),
        ]
        let result = await dates.apply(to: rows)
        #expect(await api.requests.count == 2)
        #expect(result.flatMap(\.videos).allSatisfy { $0.publishedAt == exact })
    }

    @Test("live videos are not looked up")
    func liveSkipped() async {
        let api = FakeYouTubeAPI()
        let dates = lookup(api)
        await dates.setAPIKey("KEY")
        let result = await dates.apply(to: VideoGroup(title: "Live", videos: [video("live", live: true)]))
        #expect(result.videos[0].publishedTimeText == "4d ago")
        #expect(await api.requests.isEmpty)
    }

    @Test("a quota error keeps approximate dates and pauses lookups")
    func quota() async {
        let api = FakeYouTubeAPI()
        await api.fail(
            status: 403, json: #"{"error":{"code":403,"message":"quota","errors":[{"reason":"quotaExceeded"}]}}"#)
        let dates = lookup(api)
        await dates.setAPIKey("KEY")
        let group = VideoGroup(title: "Home", videos: [video("a")])
        let first = await dates.apply(to: group)
        _ = await dates.apply(to: group)
        #expect(first.videos[0].publishedTimeText == "4d ago")
        #expect(await api.requests.count == 1, "paused after the failure")
        guard case .failed(let message) = await dates.status else {
            Issue.record("expected a failed status")
            return
        }
        #expect(message.contains("quota"))
    }

    @Test("an invalid key is reported plainly")
    func invalidKey() async {
        let api = FakeYouTubeAPI()
        await api.fail(
            status: 400,
            json: #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","errors":[{"reason":"badRequest"}]}}"#
        )
        let dates = lookup(api)
        await dates.setAPIKey("WRONG")
        let status = await dates.checkKey()
        #expect(status == .failed("Google rejected the key. Check it was copied in full."))
    }

    @Test("changing the key lifts a pause")
    func newKeyResumes() async {
        let api = FakeYouTubeAPI()
        await api.fail(status: 400, json: #"{"error":{"code":400,"message":"API key not valid."}}"#)
        let dates = lookup(api)
        await dates.setAPIKey("WRONG")
        _ = await dates.apply(to: VideoGroup(title: "Home", videos: [video("a")]))
        await api.fail(status: 200, json: #"{"items":[{"id":"a","snippet":{"publishedAt":"2024-03-05T06:07:08Z"}}]}"#)
        await dates.setAPIKey("RIGHT")
        let result = await dates.apply(to: VideoGroup(title: "Home", videos: [video("a")]))
        #expect(result.videos[0].publishedAt == exact)
    }

    @Test("parses publishedAt with and without fractional seconds")
    func parsing() {
        let json = #"{"items":[{"id":"a","snippet":{"publishedAt":"2024-03-05T06:07:08Z"}},{"id":"b","snippet":{"publishedAt":"2024-03-05T06:07:08.000Z"}},{"id":"c"}]}"#
        let dates = ExactPublishDates.parseDates(Data(json.utf8))
        #expect(dates["a"] == exact)
        #expect(dates["b"] == exact)
        #expect(dates["c"] == nil)
    }
}
