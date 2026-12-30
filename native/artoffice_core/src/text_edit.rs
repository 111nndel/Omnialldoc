//! Streaming transformations shared by styled paragraph runs and literal cells.
use std::ops::Range;

/// Literal, non-overlapping byte spans. Charge the entire edit before allocating
/// expanded strings, including repeated matches across cells or slides.
pub(super) struct Replacement<'a> {
    pub find: &'a str,
    pub with: &'a str,
    pub count: usize,
    whole_words: bool,
}

impl<'a> Replacement<'a> {
    pub fn parse(j: &'a serde_json::Value) -> Result<Self, String> {
        let find = j["find"].as_str().filter(|s| !s.is_empty() && s.len() <= 1024)
            .ok_or("Find text must contain 1..1024 bytes")?;
        let with = j["replacement"].as_str()
            .filter(|s| s.len() <= 65536 && !s.contains(['\0', '\u{fffc}']))
            .ok_or("Invalid replacement text")?;
        let whole_words = match j.get("wholeWords") {
            Some(value) => value.as_bool().ok_or("Invalid whole word option")?,
            None => false,
        };
        Ok(Self { find, with, count: 0, whole_words })
    }

    // Same Unicode identifier boundaries as the Dart search index. This
    // includes combining marks, digits and underscores next to the match.
    pub fn accepts(&self, text: &str, start: usize, end: usize) -> bool {
        !self.whole_words ||
            (!text[..start].chars().next_back().is_some_and(unicode_ident::is_xid_continue)
            && !text[end..].chars().next().is_some_and(unicode_ident::is_xid_continue))
    }

    pub fn spans(&mut self, text: &str) -> Result<Vec<(usize, usize)>, String> {
        let mut spans = Vec::new();
        let mut cursor = 0;
        while let Some(offset) = text[cursor..].find(self.find) {
            let start = cursor + offset;
            let end = start + self.find.len();
            if !self.accepts(text, start, end) {
                // A rejected phrase can overlap the next valid one.
                cursor = start + self.find.chars().next().unwrap().len_utf8();
                continue;
            }
            cursor = end;
            self.count += 1;
            if self.count > 10000 || self.count * self.with.len() > super::MAX_TEXT_BYTES {
                return Err("Too many matches; narrow the search".into());
            }
            spans.push((start, end));
        }
        Ok(spans)
    }

    pub fn result_len(&self, bytes: usize, matches: usize) -> usize {
        bytes - matches * self.find.len() + matches * self.with.len()
    }
}

#[derive(Clone, Copy)]
pub(super) enum TextEdit {
    Upper, Lower, Title, Toggle, Sentence, Spaces,
}

impl TextEdit {
    pub(super) fn parse(mode: Option<&str>) -> Result<Self, String> {
        match mode {
            Some("upper") => Ok(Self::Upper),
            Some("lower") => Ok(Self::Lower),
            Some("title") => Ok(Self::Title),
            Some("toggle") => Ok(Self::Toggle),
            Some("sentence") => Ok(Self::Sentence),
            Some("spaces") => Ok(Self::Spaces),
            _ => Err("Unknown text transformation".into()),
        }
    }

    pub(super) fn start(self, text: &str, range: Range<usize>) -> TextWriter {
        let trailing = if matches!(self, Self::Spaces) {
            text.trim_end_matches(' ').len()
        } else {
            text.len()
        };
        TextWriter { edit: self, range, trailing, capitalize: true, space: true }
    }
}

pub(super) struct TextWriter {
    edit: TextEdit,
    range: Range<usize>,
    trailing: usize,
    capitalize: bool,
    space: bool,
}

impl TextWriter {
    // The caller records output lengths at each run boundary. Whitespace and
    // sentence state are carried across formatting changes within the selection.
    pub(super) fn append(&mut self, text: &str, offset: usize, out: &mut String) {
        for (i, ch) in text.char_indices() {
            let at = offset + i;
            if !self.range.contains(&at) {
                self.space = ch == ' ';
                out.push(ch);
                continue;
            }
            let upper = match self.edit {
                TextEdit::Spaces => {
                    if ch != ' ' || (!self.space && at < self.trailing) {
                        out.push(ch);
                    }
                    self.space = ch == ' ';
                    continue;
                }
                TextEdit::Sentence => {
                    let upper = self.capitalize;
                    if ch.is_alphabetic() {
                        self.capitalize = false;
                    } else if matches!(ch, '.' | '!' | '?' | '…' | '\r' | '\n') {
                        self.capitalize = true;
                    }
                    upper
                }
                TextEdit::Title => {
                    let upper = self.capitalize;
                    if ch.is_alphanumeric() {
                        self.capitalize = false;
                    } else if ch.is_whitespace() || ch.is_ascii_punctuation() || "«»—–".contains(ch) {
                        self.capitalize = true;
                    }
                    upper
                }
                TextEdit::Toggle => ch.is_lowercase(),
                TextEdit::Upper => true,
                TextEdit::Lower => false,
            };
            if upper { out.extend(ch.to_uppercase()); }
            else { out.extend(ch.to_lowercase()); }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn word_boundaries_in_utf8_and_overlapping_phrases() {
        let request = json!({"find":"акт","replacement":"отчёт","wholeWords":true});
        let mut plan = Replacement::parse(&request).unwrap();
        let text = "😀акт, контракт, акт2, _акт, акт\u{301} и акт!";
        let spans = plan.spans(text).unwrap();
        assert_eq!(spans, [(4,10), (text.len()-7, text.len()-1)]);
        assert_eq!(plan.count, 2);
        let phrase = json!({"find":"a a","replacement":"","wholeWords":true});
        assert_eq!(Replacement::parse(&phrase).unwrap().spans("xa a a").unwrap(), [(3,6)]);
        let invalid = json!({"find":"a","replacement":"","wholeWords":"false"});
        assert!(Replacement::parse(&invalid).is_err());
    }
}
