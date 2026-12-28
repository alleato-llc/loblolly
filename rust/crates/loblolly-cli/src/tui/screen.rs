use super::explorer::{Explorer, View};
use super::query::Query;
use super::theme::Theme;
use super::{detail, lists};
use crate::text::clean;
use ratatui::buffer::Buffer;
use ratatui::layout::{Constraint, Flex, Layout, Rect};
use ratatui::text::{Line, Span};
use ratatui::widgets::{
    Block, BorderType, Clear, HighlightSpacing, List, ListState, Padding, Paragraph,
    StatefulWidget, Widget,
};

/// Draws the explorer: a list on the left, the selected thing on the right.
pub struct Screen {
    theme: Theme,
    /// How far each view's list is scrolled, so that going back to one finds it
    /// as it was.
    lists: [ListState; 4],
}

impl Screen {
    pub fn new(theme: Theme) -> Self {
        Self {
            theme,
            lists: Default::default(),
        }
    }

    pub fn render(&mut self, explorer: &Explorer, area: Rect, buffer: &mut Buffer) {
        Block::new().style(self.theme.base()).render(area, buffer);
        let [header, tabs, content, footer] = Layout::vertical([
            Constraint::Length(1),
            Constraint::Length(1),
            Constraint::Fill(1),
            Constraint::Length(1),
        ])
        .areas(area);
        self.header(explorer).render(header, buffer);
        self.tabs(explorer).render(tabs, buffer);
        self.content(explorer, content, buffer);
        self.footer(explorer).render(footer, buffer);
        if explorer.is_help_shown {
            self.help(area, buffer);
        }
    }

    // --- Around the edges ---

    fn header(&self, explorer: &Explorer) -> Line<'static> {
        let summary = &explorer.plan.summary;
        Line::from(vec![
            Span::styled(
                format!(" {}  ", clean(&summary.headline)),
                self.theme.strong(),
            ),
            Span::styled(
                summary.verdict,
                self.theme.severity(summary.verdict_severity),
            ),
        ])
    }

    fn tabs(&self, explorer: &Explorer) -> Line<'static> {
        let mut spans = vec![Span::raw(" ")];
        for (index, view) in View::ALL.into_iter().enumerate() {
            let is_current = view == explorer.view;
            let style = if is_current {
                self.theme.marked()
            } else {
                self.theme.secondary()
            };
            spans.push(Span::styled(
                format!(" {} {} ", index + 1, view.title()),
                style,
            ));
            spans.push(Span::raw(" "));
        }
        Line::from(spans)
    }

    fn footer(&self, explorer: &Explorer) -> Line<'static> {
        let own = match explorer.view {
            View::Nodes if explorer.is_slowest_first => "   s plan order",
            View::Nodes => "   s slowest first",
            View::Stages | View::Findings => "   ⏎ open node",
            View::Pipeline => "",
        };
        let hints = format!(" ↑↓ select   tab view   space/b scroll{own}   ? keys   q quit");
        Line::styled(hints, self.theme.faint())
    }

    fn help(&self, area: Rect, buffer: &mut Buffer) {
        let keys = [
            ("↑ ↓  k j", "select"),
            ("g G", "first, last"),
            ("tab ← →  1 2 3 4", "change view"),
            ("space b  PgDn PgUp", "scroll the detail, or use the wheel"),
            ("⏎", "open the node behind a stage or finding"),
            ("s", "nodes: slowest first, or plan order"),
            ("q  ctrl-c", "quit"),
        ];
        let mut lines: Vec<Line> = keys
            .into_iter()
            .map(|(keys, meaning)| {
                Line::from(vec![
                    Span::styled(format!(" {keys:<20}"), self.theme.accent()),
                    Span::styled(meaning, self.theme.base()),
                ])
            })
            .collect();
        for note in [
            "",
            " Bars and percentages are shares of the plan's work,",
            " which adds up parallel workers. It is not clock time.",
            "",
            " Any key closes this.",
            "",
        ] {
            lines.push(Line::styled(note, self.theme.faint()));
        }

        let height = lines.len() as u16 + 2;
        let [area] = Layout::vertical([Constraint::Length(height)])
            .flex(Flex::Center)
            .areas(area);
        let [area] = Layout::horizontal([Constraint::Length(64)])
            .flex(Flex::Center)
            .areas(area);
        Clear.render(area, buffer);
        // Clear leaves the terminal's own background.
        Paragraph::new(lines)
            .style(self.theme.base())
            .block(self.block("Keys"))
            .render(area, buffer);
    }

    // --- The two panes ---

    fn content(&mut self, explorer: &Explorer, area: Rect, buffer: &mut Buffer) {
        // Side by side when both fit, one above the other when they do not.
        let [mut list, detail] = if area.width >= 100 {
            Layout::horizontal([
                Constraint::Length(area.width * 14 / 25),
                Constraint::Fill(1),
            ])
            .areas(area)
        } else {
            Layout::vertical([Constraint::Length(area.height / 2), Constraint::Fill(1)]).areas(area)
        };
        if let (View::Nodes, Some(links), 18..) = (explorer.view, &explorer.plan.links, list.height)
        {
            let columns = usize::from(list.width.saturating_sub(2));
            let query = Query::new(links, explorer.node_id, &self.theme, columns);
            let wanted = u16::try_from(query.lines.len() + 2).unwrap_or(u16::MAX);
            let below;
            [list, below] = Layout::vertical([
                Constraint::Fill(1),
                Constraint::Length(wanted.min(list.height * 2 / 5)),
            ])
            .areas(list);
            let block = self.block("Query");
            let inside = block.inner(below);
            block.render(below, buffer);
            Paragraph::new(query.visible(inside.height.into())).render(inside, buffer);
        }
        self.list(explorer, list, buffer);
        self.detail(explorer, detail, buffer);
    }

    fn list(&mut self, explorer: &Explorer, area: Rect, buffer: &mut Buffer) {
        let columns = usize::from(area.width.saturating_sub(2));
        let state = &mut self.lists[explorer.view as usize];
        let is_empty = explorer.view == View::Findings && explorer.finding().is_none();
        state.select((!is_empty).then(|| explorer.selected()));
        let list = List::new(lists::lines(explorer, &self.theme, columns))
            .highlight_style(self.theme.selection())
            .highlight_symbol("▌")
            .highlight_spacing(HighlightSpacing::Always)
            .block(block(&self.theme, lists::title(explorer)));
        StatefulWidget::render(list, area, buffer, state);
    }

    fn detail(&self, explorer: &Explorer, area: Rect, buffer: &mut Buffer) {
        let height = usize::from(area.height.saturating_sub(2));
        let columns = usize::from(area.width.saturating_sub(4)).max(10);
        let mut lines = detail::lines(explorer, &self.theme, columns);
        let scroll = explorer
            .detail_scroll
            .min(lines.len().saturating_sub(height));
        let more = lines.len().saturating_sub(height + scroll);
        let mut title = detail::title(explorer);
        if more > 0 {
            title += &format!("  ↓ {more} more");
        }
        Paragraph::new(lines.split_off(scroll))
            .block(self.block(&title).padding(Padding::left(1)))
            .render(area, buffer);
    }

    fn block(&self, title: &str) -> Block<'static> {
        block(&self.theme, title)
    }
}

fn block(theme: &Theme, title: &str) -> Block<'static> {
    Block::bordered()
        .border_type(BorderType::Rounded)
        .border_style(theme.border())
        .title(Line::from(vec![
            Span::styled("─", theme.border()),
            Span::styled(format!(" {title} "), theme.heading()),
        ]))
}
