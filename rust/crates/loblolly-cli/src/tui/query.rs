//! The statement, with the part the selected node answers for lit up.

use super::theme::Theme;
use crate::text::{clean, width};
use loblolly_engine::sql::QueryLinks;
use ratatui::text::{Line, Span};

pub struct Query {
    pub lines: Vec<Line<'static>>,
    first_lit: usize,
}

impl Query {
    /// Broken at any character: this is code, and its spaces mean something.
    pub fn new(links: &QueryLinks, node_id: usize, theme: &Theme, columns: usize) -> Self {
        let ranges = links.ranges(node_id);
        let mut lines = vec![Line::default()];
        let mut first_lit = None;
        let mut used = 0;
        for (index, text) in links.query().char_indices() {
            if text == '\n' {
                lines.push(Line::default());
                used = 0;
                continue;
            }
            if text == '\r' {
                continue;
            }
            let text = clean(text.encode_utf8(&mut [0; 4]));
            if used > 0 && used + width(&text) >= columns {
                lines.push(Line::default());
                used = 0;
            }
            used += width(&text);
            let is_lit = ranges.iter().any(|link| link.range.contains(&index));
            if is_lit {
                first_lit.get_or_insert(lines.len() - 1);
            }
            let style = if is_lit {
                theme.marked()
            } else {
                theme.secondary()
            };
            if let Some(line) = lines.last_mut() {
                // An accent on its own belongs to the letter before it.
                match line.spans.last_mut() {
                    Some(last) if last.style == style => last.content.to_mut().push_str(&text),
                    _ => line.push_span(Span::styled(text, style)),
                }
            }
        }
        Self {
            lines,
            first_lit: first_lit.unwrap_or(0),
        }
    }

    /// The lines to show in so much room: all of them if they fit, or from just
    /// above the first that is lit.
    pub fn visible(mut self, height: usize) -> Vec<Line<'static>> {
        let last_start = self.lines.len().saturating_sub(height);
        self.lines
            .split_off(self.first_lit.saturating_sub(1).min(last_start))
    }
}
