// ============================================================================
// File: compiler/proto-asm/src/lexer.rs
// Description: Lexer and Tokenizer for SBB-08 VLIW Microcode Assembly
// ============================================================================

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TokenKind {
    Ident(String),
    Number(i128),
    NumberWithPlus(i128),
    StringLit(String),
    Colon,
    Comma,
    Equal,
    Arrow,    // ->
    At,       // @
    Dot,      // .
    LBracket, // [
    RBracket, // ]
    Newline,
    Eof,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Span {
    pub line: usize,
    pub col: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Token {
    pub kind: TokenKind,
    pub span: Span,
}

pub struct Lexer<'a> {
    chars: std::iter::Peekable<std::str::CharIndices<'a>>,
    line: usize,
    col: usize,
}

impl<'a> Lexer<'a> {
    pub fn new(src: &'a str) -> Self {
        Self {
            chars: src.char_indices().peekable(),
            line: 1,
            col: 1,
        }
    }

    fn advance(&mut self) -> Option<(usize, char)> {
        if let Some((idx, ch)) = self.chars.next() {
            if ch == '\n' {
                self.line += 1;
                self.col = 1;
            } else {
                self.col += 1;
            }
            Some((idx, ch))
        } else {
            None
        }
    }

    fn peek_char(&mut self) -> Option<char> {
        self.chars.peek().map(|&(_, ch)| ch)
    }

    pub fn tokenize(&mut self) -> Result<Vec<Token>, String> {
        let mut tokens: Vec<Token> = Vec::new();

        while let Some(&(_, ch)) = self.chars.peek() {
            let start_line = self.line;
            let start_col = self.col;

            // Whitespace (excluding newline)
            if ch == ' ' || ch == '\t' || ch == '\r' {
                self.advance();
                continue;
            }

            // Newline
            if ch == '\n' {
                self.advance();
                // Deduplicate multiple consecutive newlines
                if let Some(last) = tokens.last()
                    && last.kind != TokenKind::Newline {
                        tokens.push(Token {
                            kind: TokenKind::Newline,
                            span: Span { line: start_line, col: start_col },
                        });
                    }
                continue;
            }

            // Comments: //, ;, #
            if ch == ';' || ch == '#' || (ch == '/' && self.peek_next_char() == Some('/')) {
                // Skip to end of line
                while let Some(&(_, c)) = self.chars.peek() {
                    if c == '\n' {
                        break;
                    }
                    self.advance();
                }
                continue;
            }

            // Punctuation
            if ch == ':' {
                self.advance();
                tokens.push(Token { kind: TokenKind::Colon, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == ',' {
                self.advance();
                tokens.push(Token { kind: TokenKind::Comma, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == '=' {
                self.advance();
                tokens.push(Token { kind: TokenKind::Equal, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == '@' {
                self.advance();
                tokens.push(Token { kind: TokenKind::At, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == '.' {
                self.advance();
                tokens.push(Token { kind: TokenKind::Dot, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == '[' {
                self.advance();
                tokens.push(Token { kind: TokenKind::LBracket, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == ']' {
                self.advance();
                tokens.push(Token { kind: TokenKind::RBracket, span: Span { line: start_line, col: start_col } });
                continue;
            }
            if ch == '+' {
                self.advance();
                if self.peek_char().is_some_and(|c| c.is_ascii_digit()) {
                    let num = self.read_number(false)?;
                    tokens.push(Token { kind: TokenKind::NumberWithPlus(num), span: Span { line: start_line, col: start_col } });
                } else {
                    return Err(format!("Unexpected character '+' at line {}:{}", start_line, start_col));
                }
                continue;
            }
            if ch == '-' {
                self.advance();
                if self.peek_char() == Some('>') {
                    self.advance();
                    tokens.push(Token { kind: TokenKind::Arrow, span: Span { line: start_line, col: start_col } });
                } else if self.peek_char().is_some_and(|c| c.is_ascii_digit()) {
                    // Negative number
                    let num = self.read_number(true)?;
                    tokens.push(Token { kind: TokenKind::Number(num), span: Span { line: start_line, col: start_col } });
                } else {
                    return Err(format!("Unexpected character '-' at line {}:{}", start_line, start_col));
                }
                continue;
            }

            // String literals
            if ch == '"' {
                self.advance();
                let mut s = String::new();
                while let Some((_, c)) = self.advance() {
                    if c == '"' {
                        break;
                    }
                    if c == '\\' {
                        if let Some((_, esc)) = self.advance() {
                            match esc {
                                'n' => s.push('\n'),
                                't' => s.push('\t'),
                                'r' => s.push('\r'),
                                '"' => s.push('"'),
                                '\\' => s.push('\\'),
                                _ => s.push(esc),
                            }
                        }
                    } else {
                        s.push(c);
                    }
                }
                tokens.push(Token { kind: TokenKind::StringLit(s), span: Span { line: start_line, col: start_col } });
                continue;
            }

            // Numbers: 0x..., 0b..., decimal
            if ch.is_ascii_digit() {
                let num = self.read_number(false)?;
                tokens.push(Token { kind: TokenKind::Number(num), span: Span { line: start_line, col: start_col } });
                continue;
            }

            // Identifiers / Keywords
            if ch.is_ascii_alphanumeric() || ch == '_' {
                let mut ident = String::new();
                while let Some(&(_, c)) = self.chars.peek() {
                    if c.is_ascii_alphanumeric() || c == '_' {
                        ident.push(c);
                        self.advance();
                    } else {
                        break;
                    }
                }
                tokens.push(Token { kind: TokenKind::Ident(ident), span: Span { line: start_line, col: start_col } });
                continue;
            }

            return Err(format!("Unrecognized character '{}' at line {}:{}", ch, start_line, start_col));
        }

        // Add trailing newline if not present, then EOF
        if let Some(last) = tokens.last()
            && last.kind != TokenKind::Newline {
                tokens.push(Token {
                    kind: TokenKind::Newline,
                    span: Span { line: self.line, col: self.col },
                });
            }
        tokens.push(Token {
            kind: TokenKind::Eof,
            span: Span { line: self.line, col: self.col },
        });

        Ok(tokens)
    }

    fn peek_next_char(&self) -> Option<char> {
        let mut clone = self.chars.clone();
        clone.next();
        clone.peek().map(|&(_, ch)| ch)
    }

    fn read_number(&mut self, is_negative: bool) -> Result<i128, String> {
        let mut s = String::new();
        while let Some(&(_, ch)) = self.chars.peek() {
            if ch.is_ascii_alphanumeric() || ch == '_' {
                if ch != '_' {
                    s.push(ch);
                }
                self.advance();
            } else {
                break;
            }
        }

        let val = if s.starts_with("0x") || s.starts_with("0X") {
            i128::from_str_radix(&s[2..], 16)
                .map_err(|e| format!("Invalid hex literal '{}': {}", s, e))?
        } else if s.starts_with("0b") || s.starts_with("0B") {
            i128::from_str_radix(&s[2..], 2)
                .map_err(|e| format!("Invalid binary literal '{}': {}", s, e))?
        } else {
            s.parse::<i128>()
                .map_err(|e| format!("Invalid integer literal '{}': {}", s, e))?
        };

        Ok(if is_negative { -val } else { val })
    }
}
