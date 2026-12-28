use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseEventKind};
use loblolly_engine::Plan;
use loblolly_engine::{Diagnostic, PlanNode, PlanStage, Step};
use std::ops::ControlFlow;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum View {
    Nodes,
    Stages,
    Pipeline,
    Findings,
}

impl View {
    pub const ALL: [Self; 4] = [Self::Nodes, Self::Stages, Self::Pipeline, Self::Findings];

    pub fn title(self) -> &'static str {
        match self {
            Self::Nodes => "Nodes",
            Self::Stages => "Stages",
            Self::Pipeline => "Pipeline",
            Self::Findings => "Findings",
        }
    }
}

/// What the explorer is showing, and what each key does to it.
///
/// Draws nothing, so all of it can be tested by pressing keys.
pub struct Explorer<'a> {
    pub plan: &'a Plan,
    pub view: View,
    pub is_slowest_first: bool,
    /// Node ids in the order they are listed.
    pub rows: Vec<usize>,
    pub is_help_shown: bool,
    /// Lines the detail is scrolled by. May be past the end, which only the
    /// screen knows.
    pub detail_scroll: usize,
    pub node_id: usize,
    stage: usize,
    step: usize,
    finding: usize,
}

impl<'a> Explorer<'a> {
    pub fn new(plan: &'a Plan) -> Self {
        let entries = &plan.pipeline.entries;
        let time = |index: usize| entries[index].1.unwrap_or(0.0);
        let longest = |best, index| {
            if time(index) > time(best) {
                index
            } else {
                best
            }
        };
        Self {
            plan,
            view: View::Nodes,
            is_slowest_first: false,
            rows: (0..plan.document.nodes.len()).collect(),
            is_help_shown: false,
            detail_scroll: 0,
            node_id: 0,
            stage: 0,
            step: (0..entries.len()).reduce(longest).unwrap_or(0),
            finding: 0,
        }
    }

    pub fn node(&self) -> &'a PlanNode {
        &self.plan.document.nodes[self.node_id]
    }

    pub fn stage(&self) -> &'a PlanStage {
        &self.plan.stages[self.stage]
    }

    pub fn step(&self) -> (Step, Option<f64>) {
        self.plan.pipeline.entries[self.step]
    }

    /// None when there are no findings.
    pub fn finding(&self) -> Option<&'a Diagnostic> {
        self.plan.findings.get(self.finding)
    }

    /// Where the selection is in the current list.
    pub fn selected(&self) -> usize {
        match self.view {
            View::Nodes => self
                .rows
                .iter()
                .position(|&id| id == self.node_id)
                .unwrap_or(0),
            View::Stages => self.stage,
            View::Pipeline => self.step,
            View::Findings => self.finding,
        }
    }

    /// Breaks when it is time to stop.
    pub fn press(&mut self, key: KeyEvent) -> ControlFlow<()> {
        let is_ctrl_c =
            key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL);
        if is_ctrl_c || key.code == KeyCode::Char('q') {
            return ControlFlow::Break(());
        }
        if self.is_help_shown {
            self.is_help_shown = false;
            return ControlFlow::Continue(());
        }
        match key.code {
            KeyCode::Char('?') => self.is_help_shown = true,
            KeyCode::Tab | KeyCode::Right | KeyCode::Char('l') => self.turn(1),
            KeyCode::BackTab | KeyCode::Left | KeyCode::Char('h') => self.turn(View::ALL.len() - 1),
            KeyCode::Char('1') => self.show(View::Nodes),
            KeyCode::Char('2') => self.show(View::Stages),
            KeyCode::Char('3') => self.show(View::Pipeline),
            KeyCode::Char('4') => self.show(View::Findings),
            KeyCode::Down | KeyCode::Char('j') => self.select(self.selected() + 1),
            KeyCode::Up | KeyCode::Char('k') => self.select(self.selected().saturating_sub(1)),
            KeyCode::Home | KeyCode::Char('g') => self.select(0),
            KeyCode::End | KeyCode::Char('G') => self.select(usize::MAX),
            KeyCode::PageDown | KeyCode::Char(' ') => self.detail_scroll += 10,
            KeyCode::PageUp | KeyCode::Char('b') => self.scroll_up(10),
            KeyCode::Char('s') if self.view == View::Nodes => self.reorder(),
            KeyCode::Enter => self.open_node(),
            _ => {}
        }
        ControlFlow::Continue(())
    }

    pub fn wheel(&mut self, event: MouseEventKind) {
        match event {
            MouseEventKind::ScrollDown => self.detail_scroll += 3,
            MouseEventKind::ScrollUp => self.scroll_up(3),
            _ => {}
        }
    }

    fn scroll_up(&mut self, lines: usize) {
        self.detail_scroll = self.detail_scroll.saturating_sub(lines);
    }

    fn turn(&mut self, places: usize) {
        self.show(View::ALL[(self.view as usize + places) % View::ALL.len()]);
    }

    fn show(&mut self, view: View) {
        if view == self.view {
            return;
        }
        // Keep the place: open the stage the node belongs to.
        if let (View::Nodes, View::Stages) = (self.view, view) {
            self.stage = self.plan.stage_of(self.node_id).unwrap_or(self.stage);
        }
        self.view = view;
        self.detail_scroll = 0;
    }

    /// Stops at the end of the list.
    fn select(&mut self, index: usize) {
        let within = |count: usize| index.min(count.saturating_sub(1));
        match self.view {
            View::Nodes => self.node_id = self.rows[within(self.rows.len())],
            View::Stages => self.stage = within(self.plan.stages.len()),
            View::Pipeline => self.step = within(self.plan.pipeline.entries.len()),
            View::Findings => self.finding = within(self.plan.findings.len()),
        }
        self.detail_scroll = 0;
    }

    fn reorder(&mut self) {
        self.is_slowest_first = !self.is_slowest_first;
        self.rows = if self.is_slowest_first {
            self.plan.document.slowest_first()
        } else {
            (0..self.plan.document.nodes.len()).collect()
        };
    }

    /// Goes to the node behind the selected stage or finding.
    fn open_node(&mut self) {
        match self.view {
            View::Nodes => return,
            View::Stages => self.node_id = self.stage().head_id,
            View::Pipeline if self.step().0 == Step::Execute => {}
            View::Pipeline => return,
            View::Findings => match self.finding().and_then(|finding| finding.node_id) {
                Some(id) => self.node_id = id,
                None => return,
            },
        }
        self.show(View::Nodes);
    }
}
