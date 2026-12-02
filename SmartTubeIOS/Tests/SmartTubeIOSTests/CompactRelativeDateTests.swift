import Foundation
import Testing

@testable import SmartTubeIOSCore

// MARK: - CompactRelativeDateTests (#9)
//
// Since late September 2026 YouTube prints video ages in a compact form ("4d ago", "2mo ago",
// "1y ago") instead of "4 days ago". parseRelativeDate only read the long form, so every card
// came out with publishedAt == nil and VideoCardView showed no age badge anywhere. These tests
// cover both forms through the real parsers (TV tileRenderer and WEB videoRenderer).

private func wrap(_ key: String, _ renderer: [String: Any]) -> [String: Any] {
    [
        "contents": [
            "sectionListRenderer": [
                "contents": [
                    ["itemSectionRenderer": ["contents": [[key: renderer]]]]
                ]
            ]
        ]
    ]
}

private func videoRenderer(age: String) -> [String: Any] {
    [
        "videoId": "webvidid",
        "title": ["simpleText": "Test Video"],
        "ownerText": [
            "runs": [
                [
                    "text": "Test Channel",
                    "navigationEndpoint": ["browseEndpoint": ["browseId": "UCtest"]],
                ]
            ]
        ],
        "thumbnail": ["thumbnails": [["url": "https://i.ytimg.com/vi/webvidid/hqdefault.jpg"]]],
        "publishedTimeText": ["simpleText": age],
    ]
}

/// A TV-client tile whose second metadata line reads "<views> • <age>", as on Home/Subscriptions.
private func tileRenderer(secondLine items: [String]) -> [String: Any] {
    [
        "contentType": "TILE_CONTENT_TYPE_VIDEO",
        "onSelectCommand": ["watchEndpoint": ["videoId": "tilevidid"]],
        "metadata": [
            "tileMetadataRenderer": [
                "title": ["simpleText": "Test Video"],
                "lines": [
                    ["lineRenderer": ["items": [["lineItemRenderer": ["text": ["simpleText": "Test Channel"]]]]]],
                    [
                        "lineRenderer": [
                            "items": items.map { ["lineItemRenderer": ["text": ["simpleText": $0]]] }
                        ]
                    ],
                ],
            ]
        ],
    ]
}

private func secondsAgo(_ date: Date?) -> TimeInterval? {
    date.map { Date().timeIntervalSince($0) }
}

@Suite("Compact relative dates (#9)")
struct CompactRelativeDateTests {

    static let day: TimeInterval = 86_400
    static let webCases: [(String, TimeInterval)] = [
        ("4d ago", 4 * day),
        ("4 days ago", 4 * day),
        ("1 day ago", day),
        ("3w ago", 21 * day),
        ("2mo ago", 60 * day),
        ("1y ago", 365 * day),
        ("5h ago", 18_000),
        ("10m ago", 600),
        ("Streamed 2d ago", 2 * day),
        ("Streamed 2 days ago", 2 * day),
    ]

    @Test("videoRenderer reads compact and long ages", arguments: webCases)
    func webAges(age: String, expected: TimeInterval) async throws {
        let api = InnerTubeAPI()
        let group = try await api.parseVideoGroupForTesting(wrap("videoRenderer", videoRenderer(age: age)), title: nil)
        let video = try #require(group.videos.first)
        let elapsed = try #require(secondsAgo(video.publishedAt), "'\(age)' should give a date")
        #expect(abs(elapsed - expected) < 60, "'\(age)' → \(elapsed)s, expected \(expected)s")
    }

    static let tileCases: [String] = ["4d ago", "4 days ago"]

    @Test("TV tile reads a compact age after the view count", arguments: tileCases)
    func tileAge(age: String) async throws {
        let api = InnerTubeAPI()
        let tile = tileRenderer(secondLine: ["1.2M views", "•", age])
        let group = try await api.parseVideoGroupForTesting(wrap("tileRenderer", tile), title: nil)
        let video = try #require(group.videos.first)
        let elapsed = try #require(secondsAgo(video.publishedAt), "'\(age)' should give a date")
        #expect(abs(elapsed - 4 * 86_400) < 60)
        #expect(video.publishedTimeText == age)
    }

    @Test("TV tile reads an age joined into one line with the view count")
    func tileJoinedLine() async throws {
        let api = InnerTubeAPI()
        let tile = tileRenderer(secondLine: ["1.2M views • 2mo ago"])
        let group = try await api.parseVideoGroupForTesting(wrap("tileRenderer", tile), title: nil)
        let video = try #require(group.videos.first)
        let elapsed = try #require(secondsAgo(video.publishedAt))
        #expect(abs(elapsed - 2 * 30 * 86_400) < 60)
    }

    static let notAgeCases: [String] = ["1.2M views", "12K views", "Members only", "4K", "2 views", "LIVE"]

    @Test("text that is not an age gives no date", arguments: notAgeCases)
    func notAnAge(text: String) async throws {
        let api = InnerTubeAPI()
        let group = try await api.parseVideoGroupForTesting(wrap("videoRenderer", videoRenderer(age: text)), title: nil)
        let video = try #require(group.videos.first)
        #expect(video.publishedAt == nil, "'\(text)' must not be read as an age")
    }

    static let unitCases: [(String, String)] = [
        ("d", "day"), ("days", "day"), ("day", "day"), ("m", "minute"), ("mo", "month"),
        ("months", "month"), ("w", "week"), ("wk", "week"), ("h", "hour"), ("hr", "hour"),
        ("y", "year"), ("yr", "year"), ("s", "second"), ("min", "minute"),
    ]

    @Test("unit words map to long units", arguments: unitCases)
    func units(word: String, unit: String) {
        #expect(InnerTubeAPI.relativeDateUnit(word) == unit)
    }

    static let unknownUnitCases: [String] = ["views", "k", "x", "dayz", ""]

    @Test("unknown unit words are rejected", arguments: unknownUnitCases)
    func unknownUnits(word: String) {
        #expect(InnerTubeAPI.relativeDateUnit(word) == nil)
    }
}
