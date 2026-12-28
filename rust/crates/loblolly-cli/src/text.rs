//! Text on its way to a terminal. Widths are in columns: a Chinese character takes
//! two, an accent on its own none.

use ratatui::text::Span;

pub fn width(text: &str) -> usize {
    Span::raw(text).width()
}

/// As much of the start of a text as fits.
pub fn fit(text: &str, room: usize) -> &str {
    let mut used = 0;
    for (index, character) in text.char_indices() {
        used += width(character.encode_utf8(&mut [0; 4]));
        if used > room {
            return &text[..index];
        }
    }
    text
}

/// Takes out control characters. Plans and queries come from elsewhere, and an
/// escape sequence in one would be obeyed by the terminal, not shown.
pub fn clean(text: &str) -> String {
    text.replace("\r\n", " ").replace(char::is_control, " ")
}

/// Breaks at spaces, and inside a word only when it is wider than the line.
pub fn wrap(text: &str, columns: usize) -> Vec<String> {
    let mut lines = Vec::new();
    let mut line = String::new();
    for mut word in text.split_whitespace() {
        if !line.is_empty() && width(&line) + 1 + width(word) > columns {
            lines.push(std::mem::take(&mut line));
        }
        while width(word) > columns {
            let first = word.chars().next().map_or(0, char::len_utf8);
            // At least one, or a line narrower than a character never ends.
            let (start, rest) = word.split_at(fit(word, columns).len().max(first));
            lines.push(start.into());
            word = rest;
        }
        if !line.is_empty() {
            line.push(' ');
        }
        line += word;
    }
    if !line.is_empty() || lines.is_empty() {
        lines.push(line);
    }
    lines
}

/// The lines drawn in front of each node, from the depths in printed order.
pub fn tree_prefixes(depths: &[usize]) -> Vec<String> {
    // Whether a later row continues each level, worked out from the bottom.
    let mut continues: Vec<bool> = Vec::new();
    let mut prefixes: Vec<String> = depths
        .iter()
        .rev()
        .map(|&depth| {
            continues.resize(depth + 1, false);
            let mut prefix = String::new();
            for &continues in continues.iter().take(depth).skip(1) {
                prefix += if continues { "│  " } else { "   " };
            }
            if depth > 0 {
                prefix += if continues[depth] {
                    "├─ "
                } else {
                    "└─ "
                };
            }
            continues[depth] = true;
            prefix
        })
        .collect();
    prefixes.reverse();
    prefixes
}

#[cfg(test)]
mod tests;
