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

    @Test(
        "videoRenderer reads compact and long ages",
        arguments: [
            ("4d ago", 4 * 86_400.0),
            ("4 days ago", 4 * 86_400.0),
            ("1 day ago", 86_400.0),
            ("3w ago", 3 * 604_800.0),
            ("2mo ago", 2 * 30 * 86_400.0),
            ("1y ago", 365 * 86_400.0),
            ("5h ago", 5 * 3_600.0),
            ("10m ago", 10 * 60.0),
            ("Streamed 2d ago", 2 * 86_400.0),
            ("Streamed 2 days ago", 2 * 86_400.0),
        ])
    func webAges(age: String, expected: TimeInterval) async throws {
        let api = InnerTubeAPI()
        let group = try await api.parseVideoGroupForTesting(wrap("videoRenderer", videoRenderer(age: age)), title: nil)
        let video = try #require(group.videos.first)
        let elapsed = try #require(secondsAgo(video.publishedAt), "'\(age)' should give a date")
        #expect(abs(elapsed - expected) < 60, "'\(age)' → \(elapsed)s, expected \(expected)s")
    }

    @Test("TV tile reads a compact age after the view count", arguments: ["4d ago", "4 days ago"])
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

    @Test(
        "text that is not an age gives no date",
        arguments: ["1.2M views", "12K views", "Members only", "4K", "2 views", "LIVE"])
    func notAnAge(text: String) async throws {
        let api = InnerTubeAPI()
        let group = try await api.parseVideoGroupForTesting(wrap("videoRenderer", videoRenderer(age: text)), title: nil)
        let video = try #require(group.videos.first)
        #expect(video.publishedAt == nil, "'\(text)' must not be read as an age")
    }

    @Test(
        "unit words map to long units",
        arguments: [
            ("d", "day"), ("days", "day"), ("day", "day"), ("m", "minute"), ("mo", "month"),
            ("months", "month"), ("w", "week"), ("wk", "week"), ("h", "hour"), ("hr", "hour"),
            ("y", "year"), ("yr", "year"), ("s", "second"), ("min", "minute"),
        ])
    func units(word: String, unit: String) {
        #expect(InnerTubeAPI.relativeDateUnit(word) == unit)
    }

    @Test("unknown unit words are rejected", arguments: ["views", "k", "x", "dayz", ""])
    func unknownUnits(word: String) {
        #expect(InnerTubeAPI.relativeDateUnit(word) == nil)
    }
}
