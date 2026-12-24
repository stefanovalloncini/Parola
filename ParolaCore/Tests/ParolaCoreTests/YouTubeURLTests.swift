import Foundation
import Testing
@testable import ParolaCore

@Suite("YouTube URL detection")
struct YouTubeURLTests {
    @Test(
        "classifies isYouTubeVideo",
        arguments: [
            (name: "classic watch URL", url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", isYouTube: true),
            (name: "youtu.be short URL", url: "https://youtu.be/dQw4w9WgXcQ", isYouTube: true),
            (name: "mobile m.youtube.com", url: "https://m.youtube.com/watch?v=abc", isYouTube: true),
            (name: "YouTube shorts", url: "https://www.youtube.com/shorts/abc123", isYouTube: true),
            (name: "YouTube live", url: "https://www.youtube.com/live/dQw4w9WgXcQ", isYouTube: true),
            (name: "YouTube music", url: "https://music.youtube.com/watch?v=abc", isYouTube: true),
            (name: "youtube.com homepage", url: "https://www.youtube.com/", isYouTube: false),
            (name: "vimeo", url: "https://vimeo.com/12345", isYouTube: false),
        ]
    )
    func isYouTubeVideo(name: String, url: String, isYouTube: Bool) throws {
        let parsed = try #require(URL(string: url))
        #expect(parsed.isYouTubeVideo == isYouTube)
    }

    @Test("file URL is not YouTube")
    func fileURLIsNotYouTube() {
        let url = URL(fileURLWithPath: "/tmp/x.mp4")
        #expect(url.isYouTubeVideo == false)
    }

    @Test("a plain page of a known site is told from an address that can carry more", arguments: [
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf&index=2&t=1m30s", true),
        ("https://youtu.be/dQw4w9WgXcQ?si=Ab-c_123", true),
        ("https://www.youtube.com/playlist?list=PLrAXtmErZgOeiKm4sgNOknGvNjby9efdf", true),
        ("https://vimeo.com/76979871?share=copy", true),
        ("https://www.tiktok.com/@user.name/video/7300000000000000000?is_from_webapp=1&sender_device=pc", true),
        ("https://x.com/someone/status/1800000000000000000?s=46&t=Ab_c-1", true),
        ("https://pages.example/watch?v=dQw4w9WgXcQ", false),
        ("https://www.youtube.com.pages.example/watch?v=dQw4w9WgXcQ", false),
        ("https://files.example/episode.mp3", false),
        ("http://www.youtube.com/watch?v=dQw4w9WgXcQ", false),
        ("https://someone@www.youtube.com/watch?v=dQw4w9WgXcQ", false),
        ("https://www.youtube.com/redirect?q=https%3A%2F%2Fpages.example", false),
        ("https://www.facebook.com/l.php?u=https%3A%2F%2Fpages.example%2F", false),
        ("https://www.facebook.com/l.php?u=https%253A%252F%252Fpages", false),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&note=we%20met%20on%20Friday", false),
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ#we%20met", false),
        ("https://www.youtube.com/watch?v=" + String(repeating: "a", count: 250), false),
    ])
    func plainSitePages(link: String, plain: Bool) throws {
        #expect(try #require(URL(string: link)).isPlainSitePage == plain)
    }

    @Test(
        "classifies isYtDlpSupported",
        arguments: [
            (name: "youtube", url: "https://www.youtube.com/watch?v=abc", supported: true),
            (name: "youtube live", url: "https://www.youtube.com/live/dQw4w9WgXcQ", supported: true),
            (name: "vimeo", url: "https://vimeo.com/12345", supported: true),
            (name: "x", url: "https://x.com/user/status/9", supported: true),
            (name: "twitter", url: "https://twitter.com/user/status/9", supported: true),
            (name: "tiktok", url: "https://www.tiktok.com/@u/video/9", supported: true),
            (name: "soundcloud", url: "https://soundcloud.com/u/track", supported: true),
            (name: "facebook", url: "https://www.facebook.com/u/videos/9", supported: true),
            (name: "arbitrary URL", url: "https://example.com/audio.mp3", supported: false),
        ]
    )
    func isYtDlpSupported(name: String, url: String, supported: Bool) throws {
        let parsed = try #require(URL(string: url))
        #expect(parsed.isYtDlpSupported == supported)
    }

    @Test("yt-dlp rejects file URLs")
    func ytDlpRejectsFileURL() {
        #expect(URL(fileURLWithPath: "/tmp/x.mp4").isYtDlpSupported == false)
    }
}
