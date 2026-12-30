//! State and behavior. No I/O: what needs a machine goes out as an [`Effect`] or
//! through [`Dialogs`].

use crate::connection::{ConnectionForm, Field};
use crate::rules::{self, RulesForm};
use crate::{preferences, theme};
use iced::widget::text_editor::{Action, Content};
use iced::window;
use loblolly_engine::archive::{archive, suggested_filename};
use loblolly_engine::palette::Palette;
use loblolly_engine::sql::may_change_data;
use loblolly_engine::{parse, Plan, PlanLayout, RuleId, RuleLimit, RuleSettings, ServerStatistics};
use loblolly_postgres::{saved_password, ConnectionSettings, Request, TlsMode};
use rime::widgets::graph;
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Arc;

/// A query that shows something off, from `fixtures/queries.json`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Sample {
    pub name: String,
    pub summary: String,
    pub sql: String,
}

/// As the menu names it.
impl std::fmt::Display for Sample {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.name)
    }
}

fn samples() -> Vec<Sample> {
    let text = include_str!("../../../../fixtures/queries.json");
    let file: serde_json::Value = serde_json::from_str(text).unwrap_or_default();
    let queries = file["queries"].as_array().cloned().unwrap_or_default();
    let read = |query: &serde_json::Value| {
        let field = |key: &str| Some(query.get(key)?.as_str()?.to_string());
        Some(Sample {
            name: field("name")?,
            summary: field("summary")?,
            sql: field("sql")?,
        })
    };
    queries.iter().filter_map(read).collect()
}

/// A plan and all that is worked out from it once.
pub struct Loaded {
    pub plan: Plan,
    pub layout: PlanLayout,
    /// As the server gave it, to save.
    json: String,
    /// It came from running the statement here, in a transaction that was rolled
    /// back.
    pub was_rolled_back: bool,
}

impl std::fmt::Debug for Loaded {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Loaded({} nodes)", self.plan.document.nodes.len())
    }
}

impl Loaded {
    fn new(json: String, query: Option<&str>, was_rolled_back: bool) -> Result<Self, String> {
        let document = parse(&json, query).map_err(|error| error.to_string())?;
        Ok(Self {
            layout: PlanLayout::new(&document),
            plan: Plan::new(document, &ServerStatistics::NotCollected),
            json,
            was_rolled_back,
        })
    }

    /// The same plan, judged by other rules.
    fn with_rules(&self, rules: &RuleSettings) -> Self {
        let mut document = self.plan.document.clone();
        document.rules = rules.clone();
        Self {
            plan: Plan::new(document, &ServerStatistics::NotCollected),
            layout: self.layout.clone(),
            json: self.json.clone(),
            was_rolled_back: self.was_rolled_back,
        }
    }

    /// The same plan with the foreign keys nobody indexed, which it does not say
    /// itself. Without them the finding about triggers is still good.
    fn with_foreign_keys(mut self, settings: &ConnectionSettings) -> Self {
        if !self.plan.document.triggers.is_empty() {
            let keys = loblolly_postgres::unindexed_foreign_keys(settings).unwrap_or_default();
            self.plan.document.unindexed_foreign_keys = keys;
            let rules = self.plan.document.rules.clone();
            self = self.with_rules(&rules);
        }
        self
    }

    fn query(&self) -> &str {
        self.plan.document.query_text.as_deref().unwrap_or_default()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Tab {
    Summary,
    Findings,
    Node,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Order {
    Plan,
    SlowestFirst,
}

/// The dividers between the panes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Divider {
    Left,
    Query,
    Right,
}

/// What the title bar asks of the window.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WindowAction {
    Drag,
    Close,
    Minimize,
    Zoom,
}

/// Where a node was pressed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Origin {
    Graph,
    Breakdown,
    Query,
    Finding,
}

#[derive(Clone, Debug)]
pub enum Message {
    Edit(Action),
    Explain {
        analyze: bool,
    },
    /// A run is over. The number says which: a later one may have taken its place.
    Explained(u64, Result<Arc<Loaded>, String>),

    PickSample(Sample),
    /// The answers to "Replace the current plan?"
    SaveThenReplace,
    Replace,
    KeepPlan,

    OpenPlan,
    OpenFile(PathBuf),
    PastePlan,
    /// What was in a file or on the clipboard.
    PlanText(Result<String, String>),
    SavePlan,
    Saved(Result<(), String>),

    Select(Origin, Option<usize>),
    Hover(Option<usize>),
    Look(graph::View),
    Tab(Tab),
    Order(Order),
    Fold(&'static str),
    ExpandFinding(usize),
    Resize(Divider, f32),

    ShowConnection,
    ConnectionEdit(Field, String),
    PasswordEdit,
    Tls(TlsMode),
    UseTestDatabase,
    TestConnection,
    ConnectionTested(ConnectionSettings, Result<(), String>),
    CloseConnection,

    /// The window has come to the front: the file may have been changed meanwhile.
    ReadRules,
    RulesRead(Result<RuleSettings, String>),
    ShowRules,
    ToggleRule(RuleId),
    LimitEdit(RuleLimit, String),
    ShortQueryEdit(String),
    ResetRules,
    SaveRules,
    RulesSaved(Result<(), String>),
    CloseRules,

    Theme(&'static str),
    SystemIsDark(bool),
    DismissError,
    WindowOpened(window::Id),
    Window(WindowAction),
}

/// Work that takes a while, for a thread of its own.
#[derive(Clone, Debug)]
pub enum Job {
    Explain {
        run: u64,
        sql: String,
        analyze: bool,
        settings: ConnectionSettings,
    },
    TestConnection(ConnectionSettings),
    Read(PathBuf),
    Write(PathBuf, String),
    ReadRules(PathBuf),
    WriteRules(PathBuf, RuleSettings),
    /// Nobody is told if this fails: the look of the window is not worth a
    /// message.
    Remember(PathBuf, String),
}

/// Explains, with the password from the file `psql` keeps them in where the form has
/// none. The message says so when that file is there and could not be used.
fn explain(request: &Request, settings: &mut ConnectionSettings) -> Result<String, String> {
    let mut problem = None;
    if settings.password.is_none() {
        match saved_password(settings, |name| std::env::var(name).ok()) {
            Ok(password) => settings.password = password,
            Err(error) => problem = Some(error),
        }
    }
    let result = loblolly_postgres::explain(request, settings);
    result
        .map(|explained| explained.json)
        .map_err(|error| match problem {
            Some(problem) => format!("{error} {problem}"),
            None => error.to_string(),
        })
}

impl Job {
    pub fn run(self) -> Option<Message> {
        Some(match self {
            Self::Explain {
                run,
                sql,
                analyze,
                mut settings,
            } => {
                let result = explain(&Request::new(&sql, analyze), &mut settings)
                    .and_then(|json| Loaded::new(json, Some(&sql), analyze))
                    .map(|loaded| loaded.with_foreign_keys(&settings));
                Message::Explained(run, result.map(Arc::new))
            }
            Self::TestConnection(settings) => {
                let request = Request::new("SELECT 1", false);
                let result = explain(&request, &mut settings.clone()).map(|_| ());
                Message::ConnectionTested(settings, result)
            }
            Self::Read(path) => {
                let text = std::fs::read_to_string(&path);
                Message::PlanText(
                    text.map_err(|error| format!("{} could not be read: {error}", path.display())),
                )
            }
            Self::Write(path, text) => {
                let result = std::fs::write(&path, text);
                Message::Saved(
                    result.map_err(|error| {
                        format!("{} could not be written: {error}", path.display())
                    }),
                )
            }
            Self::ReadRules(path) => Message::RulesRead(rules::read(&path)),
            Self::WriteRules(path, settings) => Message::RulesSaved(rules::write(&path, &settings)),
            Self::Remember(path, text) => {
                if let Some(directory) = path.parent() {
                    let _ = std::fs::create_dir_all(directory);
                }
                let _ = std::fs::write(path, text);
                return None;
            }
        })
    }
}

/// Something for the outside to do.
#[derive(Clone, Debug)]
pub enum Effect {
    Job(Job),
    /// Answer with [`Message::PlanText`].
    ReadClipboard,
    /// Scroll the breakdown so that this part of the way down it is in sight.
    RevealRow(f32),
    Window(window::Id, WindowAction),
}

/// Native file dialogs, which block.
pub trait Dialogs {
    fn open(&self) -> Option<PathBuf>;
    fn save(&self, suggested: &str) -> Option<PathBuf>;
}

pub struct App {
    dialogs: Box<dyn Dialogs>,
    preferences_file: Option<PathBuf>,

    pub samples: Vec<Sample>,
    pub query: Content,
    /// The text of `query`, which takes a walk over it to get.
    pub query_text: String,
    pub loaded: Option<Arc<Loaded>>,
    /// The number of the run being waited for.
    pub running: Option<u64>,
    runs: u64,
    pub error: Option<String>,
    /// A sample to load once it is settled what becomes of the plan.
    pub waiting_sample: Option<Sample>,

    pub selected: Option<usize>,
    pub hovered: Option<usize>,
    pub look: graph::View,
    pub tab: Tab,
    pub order: Order,
    /// Sections that are not the way they start out.
    toggled: HashSet<&'static str>,
    /// Findings shown in full, by their place in the list.
    pub expanded: HashSet<usize>,
    pub left_width: f32,
    pub query_height: f32,
    pub right_width: f32,

    pub connection: ConnectionForm,
    pub is_connection_shown: bool,
    pub is_testing: bool,
    /// How trying the connection went, in the form.
    pub connection_result: Option<Result<(), String>>,
    /// The settings that last reached a server.
    reached: Option<ConnectionSettings>,

    rules: RuleSettings,
    /// What is wrong with their file. The defaults apply then.
    pub rules_problem: Option<String>,
    /// While they are being changed.
    pub rules_form: Option<RulesForm>,

    pub theme_name: String,
    system_is_dark: bool,
    window: Option<window::Id>,
}

/// Sections of the analysis that start folded: things to look up, not to read.
const STARTS_FOLDED: [&str; 2] = [SETTINGS_SECTION, FIELDS_SECTION];
pub const SETTINGS_SECTION: &str = "Non-default settings";
pub const FIELDS_SECTION: &str = "All reported fields";

impl App {
    /// `preferences_file` is where the theme and the connection are kept, and
    /// `preferences` what is in it.
    pub fn new(
        dialogs: Box<dyn Dialogs>,
        preferences_file: Option<PathBuf>,
        preferences: &str,
    ) -> Self {
        let (theme_name, connection) = preferences::from_json(preferences);
        let samples = samples();
        let query_text = samples.first().map_or("SELECT 1;", |s| &s.sql).to_string();
        Self {
            dialogs,
            preferences_file,
            query: Content::with_text(&query_text),
            query_text,
            samples,
            loaded: None,
            running: None,
            runs: 0,
            error: None,
            waiting_sample: None,
            selected: None,
            hovered: None,
            look: graph::View::Fit,
            tab: Tab::Summary,
            order: Order::Plan,
            toggled: HashSet::new(),
            expanded: HashSet::new(),
            left_width: 420.0,
            query_height: 330.0,
            right_width: 370.0,
            connection,
            is_connection_shown: false,
            is_testing: false,
            connection_result: None,
            reached: None,
            rules: RuleSettings::default(),
            rules_problem: None,
            rules_form: None,
            theme_name,
            system_is_dark: true,
            window: None,
        }
    }

    // --- What the view asks ---

    pub fn palette(&self) -> Palette {
        theme::named(&self.theme_name, self.system_is_dark)
    }

    pub fn plan(&self) -> Option<&Plan> {
        self.loaded.as_ref().map(|loaded| &loaded.plan)
    }

    /// What to know about the findings, when they do not go by the defaults or are
    /// not the ones asked for.
    pub fn rules_note(&self) -> Option<String> {
        match &self.rules_problem {
            Some(problem) => Some(format!("The rules' defaults apply. {problem}")),
            None => self.rules.note(),
        }
    }

    pub fn is_open(&self, section: &'static str) -> bool {
        STARTS_FOLDED.contains(&section) == self.toggled.contains(section)
    }

    /// The query has changed since the plan was made, so the plan's places in it
    /// mean nothing.
    pub fn is_query_edited(&self) -> bool {
        let loaded = self.loaded.as_ref();
        loaded.is_some_and(|loaded| loaded.query() != self.query_text)
    }

    pub fn is_query_writing(&self) -> bool {
        may_change_data(&self.query_text)
    }

    /// The node whose part of the query to mark. The selected one first: moving
    /// the pointer to the query should not change what is marked there.
    pub fn marked_node(&self) -> Option<usize> {
        self.selected.or(self.hovered)
    }

    /// Whether the connection as it is described has worked.
    pub fn has_reached_server(&self) -> bool {
        self.reached.is_some() && self.reached == self.connection.settings().ok()
    }

    // --- What happens ---

    pub fn step(&mut self, message: Message) -> Vec<Effect> {
        match message {
            Message::Edit(action) => return self.edit(action),
            Message::Explain { analyze } => return self.explain(analyze),
            Message::Explained(run, result) => {
                if self.running != Some(run) {
                    return Vec::new();
                }
                self.running = None;
                match result {
                    Ok(loaded) => {
                        self.reached = self.connection.settings().ok();
                        self.show(loaded);
                    }
                    Err(error) => self.error = Some(error),
                }
            }

            Message::PickSample(sample) => {
                if self.loaded.is_some() {
                    self.waiting_sample = Some(sample);
                } else {
                    self.load_sample(sample);
                }
            }
            Message::SaveThenReplace => {
                // Nothing is replaced until the plan is safely written.
                return match self.save() {
                    Some(effect) => vec![effect],
                    None => Vec::new(),
                };
            }
            Message::Replace => {
                if let Some(sample) = self.waiting_sample.take() {
                    self.load_sample(sample);
                }
            }
            Message::KeepPlan => self.waiting_sample = None,

            Message::OpenPlan => {
                let path = self.dialogs.open();
                return path
                    .map(|path| Effect::Job(Job::Read(path)))
                    .into_iter()
                    .collect();
            }
            Message::OpenFile(path) => return vec![Effect::Job(Job::Read(path))],
            Message::PastePlan => return vec![Effect::ReadClipboard],
            Message::PlanText(text) => self.open(text),
            Message::SavePlan => return self.save().into_iter().collect(),
            Message::Saved(result) => match result {
                Ok(()) => return self.step(Message::Replace),
                Err(error) => {
                    self.waiting_sample = None;
                    self.error = Some(error);
                }
            },

            Message::Select(from, id) => return self.select(from, id),
            Message::Hover(id) => self.hovered = id,
            Message::Look(view) => self.look = view,
            Message::Tab(tab) => self.tab = tab,
            Message::Order(order) => self.order = order,
            Message::Fold(section) => {
                if !self.toggled.remove(section) {
                    self.toggled.insert(section);
                }
            }
            Message::ExpandFinding(index) => {
                if !self.expanded.remove(&index) {
                    self.expanded.insert(index);
                }
                let finding = self.plan().and_then(|plan| plan.findings.get(index));
                if let Some(id) = finding.and_then(|finding| finding.node_id) {
                    return self.select(Origin::Finding, Some(id));
                }
            }
            Message::Resize(divider, size) => {
                *match divider {
                    Divider::Left => &mut self.left_width,
                    Divider::Query => &mut self.query_height,
                    Divider::Right => &mut self.right_width,
                } = size;
            }

            Message::ShowConnection => {
                self.is_connection_shown = true;
                self.connection_result = None;
            }
            Message::ConnectionEdit(field, text) => {
                self.connection.edit(field, text);
                self.connection_result = None;
            }
            Message::PasswordEdit => self.connection_result = None,
            Message::Tls(mode) => {
                self.connection.tls = mode;
                self.connection_result = None;
            }
            Message::UseTestDatabase => {
                self.connection = ConnectionForm::test_database();
                self.connection_result = None;
            }
            Message::TestConnection => match self.connection.settings() {
                Ok(settings) => {
                    self.is_testing = true;
                    self.connection_result = None;
                    return vec![Effect::Job(Job::TestConnection(settings))];
                }
                Err(error) => self.connection_result = Some(Err(error)),
            },
            Message::ConnectionTested(settings, result) => {
                self.is_testing = false;
                if result.is_ok() {
                    self.reached = Some(settings.clone());
                }
                // Not if the form has moved on to something else since.
                if self.connection.settings().is_ok_and(|now| now == settings) {
                    self.connection_result = Some(result);
                }
            }
            Message::CloseConnection => {
                self.is_connection_shown = false;
                return self.remember();
            }

            Message::ReadRules => {
                let file = self.rules_file();
                return file
                    .map(|path| Effect::Job(Job::ReadRules(path)))
                    .into_iter()
                    .collect();
            }
            Message::RulesRead(Ok(rules)) => {
                self.rules_problem = None;
                self.judge_by(rules);
            }
            Message::RulesRead(Err(problem)) => {
                self.judge_by(RuleSettings::default());
                // Said once. It stays next to the findings.
                if self.rules_problem.as_ref() != Some(&problem) {
                    self.error = Some(format!("{problem}\nThe rules' defaults apply."));
                    self.rules_problem = Some(problem);
                }
            }
            Message::ShowRules => self.rules_form = Some(RulesForm::new(self.rules.clone())),
            Message::ToggleRule(rule) => {
                if let Some(form) = &mut self.rules_form {
                    form.toggle(rule);
                }
            }
            Message::LimitEdit(limit, text) => {
                if let Some(form) = &mut self.rules_form {
                    form.edit(limit, text);
                }
            }
            Message::ShortQueryEdit(text) => {
                if let Some(form) = &mut self.rules_form {
                    form.short_query = text;
                }
            }
            Message::ResetRules => {
                self.rules_form = Some(RulesForm::new(RuleSettings::default()));
            }
            Message::SaveRules => {
                let form = self.rules_form.as_ref();
                let Some(rules) = form.and_then(RulesForm::settings) else {
                    return Vec::new();
                };
                self.rules_form = None;
                self.judge_by(rules.clone());
                let file = self.rules_file();
                return file
                    .map(|path| Effect::Job(Job::WriteRules(path, rules)))
                    .into_iter()
                    .collect();
            }
            Message::RulesSaved(Ok(())) => self.rules_problem = None,
            Message::RulesSaved(Err(error)) => self.error = Some(error),
            Message::CloseRules => self.rules_form = None,

            Message::Theme(name) => {
                self.theme_name = name.into();
                return self.remember();
            }
            Message::SystemIsDark(is_dark) => self.system_is_dark = is_dark,
            Message::DismissError => self.error = None,
            Message::WindowOpened(id) => self.window = Some(id),
            Message::Window(action) => {
                let window = self.window;
                return window
                    .map(|id| Effect::Window(id, action))
                    .into_iter()
                    .collect();
            }
        }
        Vec::new()
    }

    /// Next to the preferences, where the command-line tools look for it.
    fn rules_file(&self) -> Option<PathBuf> {
        let file = self.preferences_file.as_ref()?;
        Some(file.with_file_name("rules.json"))
    }

    /// Applies to the plan on screen too, and leaves the selection alone.
    fn judge_by(&mut self, rules: RuleSettings) {
        if self.rules == rules {
            return;
        }
        self.rules = rules;
        // They are numbered by their place in a list that is about to change.
        self.expanded.clear();
        if let Some(loaded) = &self.loaded {
            self.loaded = Some(Arc::new(loaded.with_rules(&self.rules)));
        }
    }

    fn edit(&mut self, action: Action) -> Vec<Effect> {
        // What is running was asked with the text as it is.
        if self.running.is_some() && action.is_edit() {
            return Vec::new();
        }
        let is_click = matches!(action, Action::Click(_));
        self.query.perform(action);
        self.query_text = self.query.text();
        let node = self.node_at_caret().filter(|_| is_click);
        node.filter(|_| self.selected != node)
            .map(|id| self.select(Origin::Query, Some(id)))
            .unwrap_or_default()
    }

    /// The node that reads the table under the caret; the one that does the most
    /// work, if there are several.
    fn node_at_caret(&self) -> Option<usize> {
        if self.is_query_edited() {
            return None;
        }
        let caret = self.query.cursor().position;
        let before = self.query_text.split('\n').take(caret.line);
        let offset = before.map(|line| line.len() + 1).sum::<usize>() + caret.column;
        let plan = self.plan()?;
        let document = &plan.document;
        let impact = |id: usize| document.impact(&document.nodes[id]);
        let nodes = plan.links.as_ref()?.nodes_at(offset);
        nodes.reduce(|best, id| if impact(id) > impact(best) { id } else { best })
    }

    fn explain(&mut self, analyze: bool) -> Vec<Effect> {
        if self.running.is_some() {
            return Vec::new();
        }
        self.error = None;
        if self.query_text.trim().is_empty() {
            self.error = Some("There is no query to run.".into());
            return Vec::new();
        }
        match self.connection.settings() {
            Ok(settings) => {
                self.runs += 1;
                self.running = Some(self.runs);
                vec![Effect::Job(Job::Explain {
                    run: self.runs,
                    sql: self.query_text.clone(),
                    analyze,
                    settings,
                })]
            }
            Err(error) => {
                self.is_connection_shown = true;
                self.connection_result = Some(Err(error));
                Vec::new()
            }
        }
    }

    /// Puts a plan on screen, or takes the old one off.
    fn show(&mut self, loaded: impl Into<Option<Arc<Loaded>>>) {
        let judged = |loaded: Arc<Loaded>| {
            if loaded.plan.document.rules == self.rules {
                return loaded;
            }
            Arc::new(loaded.with_rules(&self.rules))
        };
        self.loaded = loaded.into().map(judged);
        self.running = None;
        self.error = None;
        self.waiting_sample = None;
        self.selected = None;
        self.hovered = None;
        self.expanded.clear();
        self.look = graph::View::Fit;
        self.tab = Tab::Summary;
    }

    fn set_query(&mut self, text: &str) {
        self.query = Content::with_text(text);
        // As the editor has it, which is what a plan's places are looked up in.
        self.query_text = self.query.text();
    }

    /// The plan goes too: next to a query it did not come from, every figure in it
    /// would be read wrongly.
    fn load_sample(&mut self, sample: Sample) {
        self.set_query(&sample.sql);
        self.show(None);
    }

    /// Shows a saved plan. One that has no query with it is taken to belong to the
    /// query in the editor.
    fn open(&mut self, text: Result<String, String>) {
        let opened = text.and_then(|json| {
            let loaded = Loaded::new(json, None, false)?;
            // With the line ends the editor gives it: the places the plan has in
            // it are looked up in the editor's text.
            let query = match &loaded.plan.document.query_text {
                Some(query) => <Content>::with_text(query).text(),
                None => self.query_text.clone(),
            };
            Loaded::new(loaded.json, Some(&query), false)
        });
        match opened {
            Ok(loaded) => {
                let query = loaded.query().to_string();
                self.show(Arc::new(loaded));
                if query != self.query_text {
                    self.set_query(&query);
                }
            }
            Err(error) => self.error = Some(error),
        }
    }

    /// Asks where to, and writes the plan with its query.
    fn save(&mut self) -> Option<Effect> {
        let loaded = self.loaded.as_ref()?;
        let path = self
            .dialogs
            .save(&suggested_filename(&loaded.plan.document))?;
        match archive(&loaded.json, loaded.query()) {
            Ok(text) => Some(Effect::Job(Job::Write(path, text))),
            Err(error) => {
                self.error = Some(error.to_string());
                None
            }
        }
    }

    fn select(&mut self, from: Origin, id: Option<usize>) -> Vec<Effect> {
        // Pressing the selected one again lets go of it.
        let is_again = from != Origin::Finding && self.selected == id;
        self.selected = id.filter(|_| !is_again);
        let Some(id) = self.selected else {
            return Vec::new();
        };
        if from != Origin::Finding {
            self.tab = Tab::Node;
        }
        if from == Origin::Breakdown {
            return Vec::new();
        }
        self.reveal(id).into_iter().collect()
    }

    fn reveal(&self, id: usize) -> Option<Effect> {
        let document = &self.plan()?.document;
        let place = match self.order {
            Order::Plan => id,
            Order::SlowestFirst => document.slowest_first().iter().position(|&at| at == id)?,
        };
        let last = document.nodes.len().saturating_sub(1).max(1);
        Some(Effect::RevealRow(place as f32 / last as f32))
    }

    fn remember(&self) -> Vec<Effect> {
        let text = preferences::to_json(&self.theme_name, &self.connection);
        self.preferences_file
            .clone()
            .map(|path| Effect::Job(Job::Remember(path, text)))
            .into_iter()
            .collect()
    }
}
