//! Streaming transformations shared by styled paragraph runs and literal cells.
use std::ops::Range;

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
