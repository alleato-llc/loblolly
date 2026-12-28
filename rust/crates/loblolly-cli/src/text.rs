//! Text on its way to a terminal. Widths count characters, so wide ones, such as
//! Chinese, throw off the columns.

/// Takes out control characters. Plans and queries come from elsewhere, and an
/// escape sequence in one would be obeyed by the terminal, not shown.
pub fn clean(text: &str) -> String {
    text.replace("\r\n", " ").replace(char::is_control, " ")
}

/// Breaks at spaces, and inside a word only when it is wider than the line.
pub fn wrap(text: &str, width: usize) -> Vec<String> {
    let width = width.max(1);
    let mut lines = Vec::new();
    let (mut line, mut length) = (String::new(), 0);
    for word in text.split_whitespace() {
        let mut word: Vec<char> = word.chars().collect();
        if length > 0 && length + 1 + word.len() > width {
            lines.push(std::mem::take(&mut line));
            length = 0;
        }
        while word.len() > width {
            lines.push(word.drain(..width).collect());
        }
        if length > 0 {
            line.push(' ');
            length += 1;
        }
        length += word.len();
        line.extend(word);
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
