import Foundation
import Testing

@testable import LofuCore

@Suite struct MarkdownTests {
  let md = MarkdownRenderer()

  @Test func blocks() {
    let html = md.render(
      """
      # Title

      A *para* with **bold**, `code`, ~~gone~~ and a [link](https://a.b/c "T").

      > quoted
      > more

      - one
      - two
        - nested

      1. first
      2. second

      ```swift
      let x = 1 < 2
      ```

      ---
      """)
    #expect(html.contains("<h1>Title</h1>"))
    #expect(html.contains("<em>para</em>") && html.contains("<strong>bold</strong>"))
    #expect(html.contains("<code>code</code>") && html.contains("<del>gone</del>"))
    #expect(html.contains("<a href=\"https://a.b/c\" title=\"T\">link</a>"))
    #expect(html.contains("<blockquote>\n<p>quoted\nmore</p>\n</blockquote>"))
    #expect(html.contains("<ul>\n<li>one</li>\n<li>two<ul>\n<li>nested</li>\n</ul>\n</li>\n</ul>"))
    #expect(html.contains("<ol>\n<li>first</li>"))
    #expect(html.contains("<pre><code class=\"language-swift\">let x = 1 &lt; 2</code></pre>"))
    #expect(html.contains("<hr>"))
  }

  @Test func tables() {
    let html = md.render(
      """
      | Name | Count |
      |:-----|------:|
      | a \\| b | 1 |
      | c | 2 |
      """)
    #expect(html.contains("<th style=\"text-align:left\">Name</th>"))
    #expect(html.contains("<td style=\"text-align:right\">1</td>"))
    #expect(html.contains("<td style=\"text-align:left\">a | b</td>"))
  }

  @Test func footnotes() {
    let html = md.render("Claim[^1].\n\n[^1]: The source.")
    #expect(html.contains("<sup class=\"footnote-ref\" id=\"fnref-1\"><a href=\"#fn-1\">1</a></sup>"))
    #expect(html.contains("<li id=\"fn-1\">The source."))
  }

  @Test func imagesUseTheirKeptCopyAndSize() {
    let r = MarkdownRenderer(image: { src in
      src == "https://i/x.png" ? .init(src: "lofu-asset://b/x", width: 640, height: 480) : nil
    })
    let html = r.render("![A cat](https://i/x.png)\n\n![fig](lofu:figure/abc)")
    #expect(html.contains("src=\"lofu-asset://b/x\" alt=\"A cat\" loading=\"lazy\" width=\"640\" height=\"480\""))
    #expect(html.contains("class=\"figure\""))
  }

  @Test func formulas() {
    let r = MarkdownRenderer(formula: { tex, display in
      tex == "x^2" ? .init(light: "L", dark: "D", width: 36, height: 18, depth: 4) : nil
    })
    let html = r.render("Area $x^2$ costs $5 and $6.\n\n$$\nx^2\n$$\n\n$$\\unknown$$")
    #expect(html.contains("<span class=\"math inline\"><img class=\"formula ink-light\" src=\"L\""))
    #expect(html.contains("costs $5 and $6."))
    #expect(html.contains("<div class=\"math display\"><img"))
    #expect(html.contains("<div class=\"math display tex\">\\unknown</div>"))
  }

  @Test func rawHTMLIsSanitized() {
    let html = md.render(
      """
      <div onclick="evil()"><svg viewBox="0 0 1 1"><rect/></svg></div>

      <script>alert(1)</script>

      Text <sup>2</sup> <a href="javascript:alert(1)">x</a> [y](javascript:alert(2))
      """)
    #expect(!html.contains("onclick") && !html.contains("<script") && !html.contains("javascript:"))
    #expect(html.contains("<svg viewBox=\"0 0 1 1\">") && html.contains("<sup>2</sup>"))
    #expect(html.contains("y"))
  }

  @Test func escapesText() {
    #expect(md.render("1 < 2 & \"q\"") == "<p>1 &lt; 2 &amp; &quot;q&quot;</p>\n")
    #expect(md.render("snake_case_name stays") == "<p>snake_case_name stays</p>\n")
  }

  @Test func plainText() {
    #expect(PlainText.of(markdown: "# Hi\n\n**Bold** [link](x) ![img](y)").contains("Bold link img"))
  }
}
