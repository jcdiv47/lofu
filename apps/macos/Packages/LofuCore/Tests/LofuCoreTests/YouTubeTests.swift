import Foundation
import Testing

@testable import LofuCore

@Suite struct YouTubeTests {
  @Test(arguments: [
    ("https://www.youtube.com/watch?v=jNQXAC9IVRw", "jNQXAC9IVRw", 0, false),
    ("https://youtube.com/watch?v=jNQXAC9IVRw&t=90", "jNQXAC9IVRw", 90, false),
    ("https://m.youtube.com/watch?feature=share&v=jNQXAC9IVRw&t=1m5s", "jNQXAC9IVRw", 65, false),
    ("https://youtu.be/jNQXAC9IVRw?si=abc&t=42", "jNQXAC9IVRw", 42, false),
    ("https://www.youtube.com/shorts/jNQXAC9IVRw", "jNQXAC9IVRw", 0, true),
    ("https://www.youtube.com/live/jNQXAC9IVRw?t=1h2m3s", "jNQXAC9IVRw", 3723, false),
    ("https://www.youtube-nocookie.com/embed/jNQXAC9IVRw?start=7", "jNQXAC9IVRw", 7, false),
    ("https://music.youtube.com/watch?v=jNQXAC9IVRw#t=30", "jNQXAC9IVRw", 30, false),
  ])
  func findsTheVideo(url: String, id: String, start: Int, short: Bool) {
    #expect(YouTube.video(url) == YouTube.Video(id: id, start: start, short: short))
  }

  @Test(arguments: [
    "https://www.youtube.com/@jawed",
    "https://www.youtube.com/playlist?list=PL123",
    "https://www.youtube.com/watch?v=short",
    "https://www.youtube.com/results?search_query=zoo",
    "https://notyoutube.com/watch?v=jNQXAC9IVRw",
    "https://example.com/",
  ])
  func ignoresTheRest(url: String) {
    #expect(YouTube.video(url) == nil)
  }

  @Test func playerPage() {
    let v = YouTube.Video(id: "jNQXAC9IVRw", start: 5)
    let html = YouTube.playerHTML(v, title: "Me <at> the \"zoo\"")
    #expect(html.contains("https://www.youtube-nocookie.com/embed/jNQXAC9IVRw?playsinline=1&amp;rel=0&amp;start=5"))
    #expect(html.contains("<title>Me &lt;at&gt; the &quot;zoo&quot;</title>"))
    #expect(html.contains("aspect-ratio: 16 / 9"))
    #expect(YouTube.playerHTML(YouTube.Video(id: "jNQXAC9IVRw", short: true), title: "").contains("aspect-ratio: 9 / 16"))
    #expect(v.watchURL.absoluteString == "https://www.youtube.com/watch?v=jNQXAC9IVRw&t=5s")
  }

  @Test func origin() {
    #expect(YouTube.origin(bundleId: "dev.jcdiv47.Lofu").absoluteString == "https://dev.jcdiv47.lofu/")
    #expect(YouTube.origin(bundleId: nil).absoluteString == "https://localhost/")
  }
}
