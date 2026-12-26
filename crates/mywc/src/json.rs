//! Reads JSON, as far as the list of releases needs it.

/// More levels than any answer that we read has.
const MAX_DEPTH: u32 = 32;

#[derive(Debug, PartialEq)]
pub enum Json {
    /// Numbers and null: nothing here needs them.
    Other,
    Truth(bool),
    Text(String),
    List(Vec<Json>),
    Object(Vec<(String, Json)>),
}

impl Json {
    /// Nothing if the text isn't complete and correct.
    pub fn parse(text: &str) -> Option<Json> {
        let mut parser = Parser { text: text.as_bytes(), at: 0 };
        let value = parser.value(0)?;
        parser.space();
        (parser.at == text.len()).then_some(value)
    }

    pub fn get(&self, name: &str) -> Option<&Json> {
        match self {
            Json::Object(fields) => fields.iter().find(|(n, _)| n == name).map(|(_, v)| v),
            _ => None,
        }
    }

    pub fn text(&self) -> Option<&str> {
        match self {
            Json::Text(text) => Some(text),
            _ => None,
        }
    }

    pub fn list(&self) -> &[Json] {
        match self {
            Json::List(items) => items,
            _ => &[],
        }
    }
}

struct Parser<'a> {
    text: &'a [u8],
    at: usize,
}

impl Parser<'_> {
    fn space(&mut self) {
        while matches!(self.text.get(self.at), Some(b' ' | b'\t' | b'\r' | b'\n')) {
            self.at += 1;
        }
    }

    /// Whether `word` comes next. If so, it is skipped.
    fn skip(&mut self, word: &str) -> bool {
        self.space();
        let found = self.text[self.at..].starts_with(word.as_bytes());
        if found {
            self.at += word.len();
        }
        found
    }

    fn value(&mut self, depth: u32) -> Option<Json> {
        if depth > MAX_DEPTH {
            return None;
        }
        self.space();
        match self.text.get(self.at)? {
            b'"' => self.string().map(Json::Text),
            b'[' => {
                let mut items = Vec::new();
                self.members("[", "]", |p| {
                    items.push(p.value(depth + 1)?);
                    Some(())
                })?;
                Some(Json::List(items))
            }
            b'{' => {
                let mut fields = Vec::new();
                self.members("{", "}", |p| {
                    p.space();
                    let name = p.string()?;
                    p.skip(":").then_some(())?;
                    fields.push((name, p.value(depth + 1)?));
                    Some(())
                })?;
                Some(Json::Object(fields))
            }
            b'-' | b'0'..=b'9' => {
                let number = |b: &u8| matches!(b, b'0'..=b'9' | b'+' | b'-' | b'.' | b'e' | b'E');
                self.at += self.text[self.at..].iter().take_while(|b| number(b)).count();
                Some(Json::Other)
            }
            _ if self.skip("true") => Some(Json::Truth(true)),
            _ if self.skip("false") => Some(Json::Truth(false)),
            _ if self.skip("null") => Some(Json::Other),
            _ => None,
        }
    }

    /// Everything between two brackets, with commas in between.
    fn members(
        &mut self,
        open: &str,
        close: &str,
        mut member: impl FnMut(&mut Self) -> Option<()>,
    ) -> Option<()> {
        self.skip(open).then_some(())?;
        if self.skip(close) {
            return Some(());
        }
        loop {
            member(self)?;
            if self.skip(close) {
                return Some(());
            }
            self.skip(",").then_some(())?;
        }
    }

    fn string(&mut self) -> Option<String> {
        (self.text.get(self.at) == Some(&b'"')).then_some(())?;
        self.at += 1;
        let mut out = Vec::new();
        loop {
            let byte = *self.text.get(self.at)?;
            self.at += 1;
            match byte {
                b'"' => return String::from_utf8(out).ok(),
                b'\\' => {
                    let escaped = *self.text.get(self.at)?;
                    self.at += 1;
                    let letter = match escaped {
                        b'n' => '\n',
                        b't' => '\t',
                        b'r' => '\r',
                        b'b' => '\u{8}',
                        b'f' => '\u{c}',
                        b'u' => {
                            let digits = self.text.get(self.at..self.at + 4)?;
                            self.at += 4;
                            let code = std::str::from_utf8(digits).ok()?;
                            // Letters that need two of these don't matter in what we read.
                            char::from_u32(u32::from_str_radix(code, 16).ok()?)
                                .unwrap_or(char::REPLACEMENT_CHARACTER)
                        }
                        b'"' | b'\\' | b'/' => char::from(escaped),
                        _ => return None,
                    };
                    out.extend(letter.encode_utf8(&mut [0; 4]).bytes());
                }
                other => out.push(other),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_every_kind_of_value() {
        let json = Json::parse(
            " { \"a\" : [ 1, -2.5e+3, true, false, null, [], {} ],\r\n\t\"b\\n\\u0041\\\"\\/\": \"x \\ud83d y\u{e9}\" } ",
        )
        .unwrap();
        assert_eq!(json.get("a").unwrap().list().len(), 7);
        assert_eq!(json.get("a").unwrap().list()[2], Json::Truth(true));
        assert_eq!(json.get("b\nA\"/").unwrap().text(), Some("x \u{fffd} y\u{e9}"));
        assert_eq!(json.get("c"), None);
        assert_eq!(json.text(), None);
    }

    #[test]
    fn refuses_text_that_is_broken_or_cut_off() {
        let whole = "[{\"a\":\"b\\u0041\",\"c\":[true,1]}]";
        assert!(Json::parse(whole).is_some());
        for end in 0..whole.len() {
            assert_eq!(Json::parse(&whole[..end]), None, "{}", &whole[..end]);
        }
        for bad in ["[1,]", "[1 2]", "{\"a\" 1}", "{a:1}", "[] x", "\"\\x\"", "\"\\u00g0\"", "tru"]
        {
            assert_eq!(Json::parse(bad), None, "{bad}");
        }
        assert_eq!(Json::parse(&"[".repeat(100_000)), None);
    }
}
