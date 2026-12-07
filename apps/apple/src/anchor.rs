//! Highlights are W3C text-quote selectors: the quote and some text either side. They're placed
//! in the article's Markdown source with whitespace and Markdown's own marks ignored, so they
//! land however the text was set (`packages/shared/src/anchor.ts` does the same for the web).

use std::ops::Range;

/// The characters that count, with where each starts in the source. Whitespace, emphasis and
/// code marks, heading and quote marks, link brackets and link targets are skipped.
fn significant(src: &str) -> Vec<(char, usize)> {
    let mut out = Vec::with_capacity(src.len());
    let mut chars = src.char_indices().peekable();
    while let Some((i, c)) = chars.next() {
        if c == ']' && chars.peek().is_some_and(|(_, n)| *n == '(') {
            // A link's target: skip to its closing parenthesis.
            let mut depth = 0;
            for (_, n) in chars.by_ref() {
                match n {
                    '(' => depth += 1,
                    ')' => {
                        depth -= 1;
                        if depth == 0 {
                            break;
                        }
                    }
                    _ => {}
                }
            }
            continue;
        }
        if c.is_whitespace() || matches!(c, '*' | '_' | '`' | '#' | '>' | '[' | ']' | '!' | '\\' | '|' | '~') {
            continue;
        }
        out.push((c, i));
    }
    out
}

fn squeeze(s: &str) -> Vec<char> {
    significant(s).into_iter().map(|(c, _)| c).collect()
}

fn find(hay: &[(char, usize)], needle: &[char], from: usize) -> Option<usize> {
    if needle.is_empty() || needle.len() > hay.len() {
        return None;
    }
    (from..=hay.len() - needle.len()).find(|&i| hay[i..i + needle.len()].iter().map(|(c, _)| c).eq(needle.iter()))
}

/// Where `quote` is in `src`, as a byte range of the source: the occurrence its `prefix` points
/// to when there are several, else the first.
pub fn locate(src: &str, quote: &str, prefix: &str) -> Option<Range<usize>> {
    let hay = significant(src);
    let needle = squeeze(quote);
    let pre = squeeze(prefix);
    let mut best = None;
    let mut from = 0;
    while let Some(i) = find(&hay, &needle, from) {
        if best.is_none() {
            best = Some(i);
        }
        if !pre.is_empty() && i >= pre.len() && hay[i - pre.len()..i].iter().map(|(c, _)| c).eq(pre.iter()) {
            best = Some(i);
            break;
        }
        from = i + 1;
    }
    let i = best?;
    let (last, at) = hay[i + needle.len() - 1];
    Some(hay[i].1..at + last.len_utf8())
}

/// About 32 characters of text either side of the first place `quote` is in `src`, as a highlight
/// keeps for its context.
pub fn context(src: &str, quote: &str) -> (String, String) {
    let Some(r) = locate(src, quote, "") else { return (String::new(), String::new()) };
    // Runs of whitespace as one space, the edges kept.
    let plain = |s: &str| {
        let mut out = String::with_capacity(s.len());
        for c in s.chars().filter(|c| !matches!(c, '*' | '_' | '`' | '#' | '>' | '[' | ']' | '\\')) {
            if c.is_whitespace() {
                if !out.ends_with(' ') {
                    out.push(' ');
                }
            } else {
                out.push(c);
            }
        }
        out
    };
    let before = plain(&src[..r.start]);
    let after = plain(&src[r.end..]);
    let prefix: String = before.chars().rev().take(32).collect::<Vec<_>>().into_iter().rev().collect();
    let suffix: String = after.chars().take(32).collect();
    (prefix, suffix)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quotes_are_found_across_markup_and_lines() {
        let src = "# Title\n\nSome **bold** text and a [link](https://x.y/(z)) here,\nthen more.";
        let r = locate(src, "bold text and a link here, then", "").unwrap();
        assert_eq!(&src[r], "bold** text and a [link](https://x.y/(z)) here,\nthen");
    }

    #[test]
    fn the_prefix_picks_the_occurrence() {
        let src = "one cat. two cat.";
        let r = locate(src, "cat", "two").unwrap();
        assert_eq!(r.start, 13);
        assert!(locate(src, "dog", "").is_none());
    }

    #[test]
    fn context_takes_text_either_side() {
        let (p, s) = context("alpha beta gamma delta", "gamma");
        assert_eq!(p, "alpha beta ");
        assert_eq!(s, " delta");
    }
}
