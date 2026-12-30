//! The window without a window: sessions through [`App::step`], with the work done
//! in line and the dialogs answered from a list, and the real widgets clicked by
//! iced's simulator.

use iced::widget::text_editor::{Action, Edit};
use iced::Size;
use loblolly_engine::{RuleId, RuleLimit};
use loblolly_gui::app::{Order, Origin, Tab};
use loblolly_gui::connection::Field;
use loblolly_gui::{keys, theme, view, App, Dialogs, Effect, Job, Message};
use rime::testing::{gpu_available, render_on, write_png, Backend, Harness};
use rime::widgets::graph;
use std::cell::RefCell;
use std::collections::VecDeque;
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::Arc;

const SIZE: Size = Size::new(1440.0, 900.0);

#[derive(Clone, Default)]
struct Script {
    answers: Rc<RefCell<VecDeque<Option<PathBuf>>>>,
    suggested: Rc<RefCell<Vec<String>>>,
}

impl Script {
    fn next(&self) -> Option<PathBuf> {
        let answer = self.answers.borrow_mut().pop_front();
        answer.expect("a dialog nobody expected")
    }
}

impl Dialogs for Script {
    fn open(&self) -> Option<PathBuf> {
        self.next()
    }

    fn save(&self, suggested: &str) -> Option<PathBuf> {
        self.suggested.borrow_mut().push(suggested.into());
        self.next()
    }
}

struct Session {
    app: App,
    dialogs: Script,
    clipboard: Result<String, String>,
    /// What a real machine would have been asked to do.
    revealed: Vec<f32>,
}

impl Session {
    fn new() -> Self {
        Self::remembering(None, "")
    }

    fn remembering(file: Option<PathBuf>, saved: &str) -> Self {
        let dialogs = Script::default();
        Self {
            app: App::new(Box::new(dialogs.clone()), file, saved),
            dialogs,
            clipboard: Err("empty".into()),
            revealed: Vec::new(),
        }
    }

    fn with_plan(name: &str) -> Self {
        let mut session = Self::new();
        session.send(Message::OpenFile(fixture(name)));
        assert_eq!(session.app.error, None);
        session
    }

    fn answer(&self, path: Option<PathBuf>) {
        self.dialogs.answers.borrow_mut().push_back(path);
    }

    fn type_query(&mut self, text: &str) {
        self.send(Message::Edit(Action::SelectAll));
        self.send(Message::Edit(Action::Edit(Edit::Paste(Arc::new(
            text.into(),
        )))));
    }
}

impl Harness for Session {
    type Message = Message;

    fn view(&self) -> iced::Element<'_, Message> {
        view::view(&self.app)
    }

    fn send(&mut self, message: Message) {
        let mut queue = VecDeque::from([message]);
        while let Some(message) = queue.pop_front() {
            for effect in self.app.step(message) {
                match effect {
                    Effect::Job(job) => queue.extend(job.run()),
                    Effect::ReadClipboard => {
                        queue.push_back(Message::PlanText(self.clipboard.clone()));
                    }
                    Effect::RevealRow(place) => self.revealed.push(place),
                    Effect::Window(..) => {}
                }
            }
        }
    }

    fn size(&self) -> Size {
        SIZE
    }
}

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../../fixtures/plans")
        .join(format!("{name}.json"))
}

/// A directory for one test.
fn directory(name: &str) -> PathBuf {
    let path = std::env::temp_dir().join(format!("loblolly-gui-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&path);
    std::fs::create_dir_all(&path).unwrap();
    path
}

#[test]
fn it_opens_with_a_sample_and_no_plan() {
    let session = Session::new();
    assert!(session.shows("No plan yet"));
    assert!(session.app.samples.len() > 3);
    assert_eq!(session.app.query_text, session.app.samples[0].sql);
    assert!(session.app.connection.is_test_database());
}

#[test]
fn a_plan_from_a_file_is_explained() {
    let session = Session::with_plan("sample-plan-misestimate");
    let plan = session.app.plan().unwrap();
    assert!(session.shows(&plan.summary.headline));
    assert!(session.shows(plan.summary.verdict));
    assert!(session.shows(&format!("Findings {}", plan.findings.len())));
}

#[test]
fn every_fixture_can_be_looked_at_node_by_node() {
    let plans = fixture("x").parent().unwrap().read_dir().unwrap();
    for path in plans.map(|entry| entry.unwrap().path()) {
        let mut session = Session::new();
        session.send(Message::OpenFile(path.clone()));
        assert_eq!(session.app.error, None, "{path:?}");
        for tab in [Tab::Summary, Tab::Findings, Tab::Node] {
            session.send(Message::Tab(tab));
            let _ = session.simulate();
        }
        let nodes = session.app.plan().unwrap().document.nodes.len();
        for id in 0..nodes {
            session.app.selected = None;
            session.send(Message::Select(Origin::Graph, Some(id)));
            let title = session.app.plan().unwrap().document.nodes[id].title();
            assert!(session.shows(&title), "{path:?} {id}");
        }
    }
}

#[test]
fn selecting_goes_everywhere_and_a_second_press_lets_go() {
    let mut session = Session::with_plan("sample-plan-misestimate");
    session.send(Message::Select(Origin::Graph, Some(2)));
    assert_eq!(
        (session.app.selected, session.app.tab),
        (Some(2), Tab::Node)
    );
    assert_eq!(session.revealed.len(), 1, "the breakdown scrolls to it");
    session.send(Message::Select(Origin::Breakdown, Some(3)));
    assert_eq!(session.app.selected, Some(3));
    assert_eq!(
        session.revealed.len(),
        1,
        "it is in sight if it was pressed"
    );
    session.send(Message::Select(Origin::Breakdown, Some(3)));
    assert_eq!(session.app.selected, None);
    session.send(Message::Select(Origin::Graph, None));
    assert_eq!(session.app.selected, None);
}

#[test]
fn the_breakdown_can_be_sorted_and_pressed() {
    let mut session = Session::with_plan("sample-plan-misestimate");
    session.click("Slowest first");
    assert_eq!(session.app.order, Order::SlowestFirst);
    let slowest = session.app.plan().unwrap().document.slowest_first()[0];
    session.send(Message::Select(Origin::Graph, Some(slowest)));
    assert_eq!(session.revealed, [0.0], "the first row now");
}

#[test]
fn a_finding_opens_and_points_at_its_node() {
    let mut session = Session::with_plan("sample-plan-misestimate");
    let finding = session.app.plan().unwrap().findings[0].clone();
    session.click(format!(
        "Findings {}",
        session.app.plan().unwrap().findings.len()
    ));
    assert!(!session.shows(&finding.detail));
    session.click(finding.title.as_str());
    assert!(session.shows(&finding.detail));
    assert_eq!(session.app.selected, finding.node_id);
    assert_eq!(session.app.tab, Tab::Findings, "still reading the list");
}

#[test]
fn a_section_folds_and_stays_folded() {
    let mut session = Session::with_plan("sample-plan-misestimate");
    let first = session.app.plan().unwrap().summary.paragraphs[0].clone();
    assert!(session.shows(&first));
    session.click("What happened");
    assert!(!session.shows(&first));
    session.send(Message::OpenFile(fixture("sample-plan-misestimate")));
    assert!(!session.shows(&first));
}

/// A limit over a scan, and the query it is for.
fn small_plan() -> Session {
    let mut session = Session::new();
    session.type_query("SELECT o.total\nFROM shop.orders o\nWHERE o.total > 5");
    session.clipboard = Ok(
        r#"[{"Plan": {"Node Type": "Limit", "Output": ["o.total"], "Plans": [
        {"Node Type": "Seq Scan", "Schema": "shop", "Relation Name": "orders", "Alias": "o",
         "Output": ["o.total"], "Filter": "(o.total > 5)"}]}}]"#
            .into(),
    );
    session.send(Message::PastePlan);
    assert!(session.app.loaded.is_some() && !session.app.is_query_edited());
    session
}

/// Presses the query's second line this far along it, and says at which column
/// that put the caret.
fn press_line_two(session: &mut Session, x: f32) -> usize {
    let sent = session.act(|ui| {
        let title = ui.find("Query").unwrap().bounds();
        rime::testing::click_at(ui, iced::Point::new(title.x + x, title.y + 66.0));
    });
    assert!(sent > 0);
    let caret = session.app.query.cursor().position;
    assert_eq!(caret.line, 1);
    caret.column
}

#[test]
fn a_press_on_a_table_in_the_query_finds_its_node() {
    let mut session = small_plan();
    // How wide a letter is depends on the fonts there are, so look for the alias,
    // which is what stands for a table that has one.
    let on_name = (0..120)
        .map(|step| step as f32 * 2.0)
        .find(|&x| press_line_two(&mut session, x) == 17)
        .expect("the alias is somewhere on its line");
    session.app.selected = None;
    press_line_two(&mut session, on_name);
    assert_eq!(
        (session.app.selected, session.app.tab),
        (Some(1), Tab::Node)
    );
    // Beside it, the selection stays.
    assert!(press_line_two(&mut session, 0.0) < 5);
    assert_eq!(session.app.selected, Some(1));

    // After an edit the places mean nothing.
    session.type_query("SELECT 1\nFROM shop.orders o");
    session.app.selected = None;
    press_line_two(&mut session, on_name);
    assert_eq!(session.app.selected, None);
}

#[test]
fn a_plan_is_saved_with_its_query_and_opens_with_it() {
    let directory = directory("save");
    let path = directory.join("saved.json");
    let mut session = Session::new();
    session.type_query("SELECT 'ü'\nFROM t -- mine");
    session.clipboard = Ok(r#"[{"Plan": {"Node Type": "Seq Scan", "Relation Name": "t"}}]"#.into());
    session.send(Message::PastePlan);
    session.answer(Some(path.clone()));
    session.send(Message::SavePlan);
    assert_eq!(session.app.error, None);
    assert_eq!(*session.dialogs.suggested.borrow(), ["seq-scan-plan.json"]);

    let mut other = Session::new();
    other.answer(Some(path));
    other.send(Message::OpenPlan);
    assert_eq!(other.app.query_text, "SELECT 'ü'\nFROM t -- mine");
    assert!(!other.app.is_query_edited());
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn a_sample_asks_before_it_replaces_a_plan() {
    let directory = directory("replace");
    let mut session = Session::with_plan("sample-plan-spill");
    let sample = session.app.samples[1].clone();
    session.send(Message::PickSample(sample.clone()));
    session.click("Cancel");
    assert!(session.app.loaded.is_some());

    // Backing out of the save dialog leaves everything as it was.
    session.send(Message::PickSample(sample.clone()));
    session.answer(None);
    session.click("Save Plan…");
    assert!(session.app.loaded.is_some() && session.app.waiting_sample.is_some());
    // As does a file that cannot be written.
    session.answer(Some(directory.join("no/such/place.json")));
    session.click("Save Plan…");
    assert!(session.app.loaded.is_some() && session.app.error.is_some());

    session.send(Message::PickSample(sample.clone()));
    let path = directory.join("kept.json");
    session.answer(Some(path.clone()));
    session.click("Save Plan…");
    assert!(path.exists());
    assert!(session.app.loaded.is_none());
    assert_eq!(session.app.query_text, sample.sql);
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn what_is_not_a_plan_is_said_and_changes_nothing() {
    let mut session = Session::with_plan("sample-plan-spill");
    session.clipboard = Ok("hello".into());
    session.send(Message::PastePlan);
    assert!(session.app.error.is_some());
    assert!(session.app.loaded.is_some());
    session.click("Dismiss");
    assert_eq!(session.app.error, None);
    session.send(Message::OpenFile("/no/such/file".into()));
    assert!(session.app.error.is_some());
}

#[test]
fn the_answer_to_a_run_that_was_overtaken_is_dropped() {
    let mut session = Session::new();
    let effects = session.app.step(Message::Explain { analyze: false });
    assert!(matches!(
        &effects[..],
        [Effect::Job(Job::Explain {
            run: 1,
            analyze: false,
            ..
        })]
    ));
    assert!(session
        .app
        .step(Message::Explain { analyze: true })
        .is_empty());
    // The query cannot change under it.
    let before = session.app.query_text.clone();
    session.type_query("SELECT 2");
    assert_eq!(session.app.query_text, before);

    session.send(Message::OpenFile(fixture("sample-plan-spill")));
    session.send(Message::Explained(1, Err("too late".into())));
    assert_eq!(session.app.error, None);
    assert!(session.app.loaded.is_some());
}

#[test]
fn a_connection_is_checked_kept_and_kept_without_its_password() {
    let directory = directory("connection");
    let file = directory.join("deep/window.json");
    let mut session = Session::remembering(Some(file.clone()), "");
    session.send(Message::ShowConnection);
    session.send(Message::ConnectionEdit(Field::Port, "none".into()));
    session.click("Test");
    assert!(session.shows("\"none\" is not a port number."));
    session.click("Done");
    // Running with a bad connection brings the form back.
    session.send(Message::Explain { analyze: false });
    assert!(session.app.is_connection_shown && session.app.running.is_none());

    session.send(Message::ConnectionEdit(Field::Port, "5433".into()));
    session.send(Message::ConnectionEdit(Field::Host, "db.example".into()));
    session.send(Message::ConnectionEdit(Field::Role, "api".into()));
    session.send(Message::ConnectionEdit(Field::Session, "nonsense".into()));
    assert!(session.app.connection.settings().is_err());
    session.send(Message::ConnectionEdit(
        Field::Session,
        "app.tenant=7, a.b=c=d,".into(),
    ));
    session.app.connection.password.clear();
    session.app.connection.password.push_str("hunter2");
    session.send(Message::CloseConnection);
    session.send(Message::Theme("Nord"));

    let saved = std::fs::read_to_string(&file).unwrap();
    assert!(!saved.contains("hunter2"));
    let again = Session::remembering(None, &saved);
    assert_eq!(again.app.connection.target(), "db.example:5433/loblolly");
    assert!(again.app.connection.password.is_empty());
    let settings = again.app.connection.settings().unwrap();
    assert_eq!(settings.role.as_deref(), Some("api"));
    let expected = [("app.tenant", "7"), ("a.b", "c=d")];
    let expected = expected.map(|(name, value)| (name.to_string(), value.to_string()));
    assert_eq!(settings.session_settings, expected);
    assert_eq!(again.app.palette().name, "Nord");
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn a_preferences_file_that_is_nonsense_is_no_preferences() {
    for text in ["", "{", "[]", r#"{"theme": 3, "host": null}"#] {
        let session = Session::remembering(None, text);
        assert!(session.app.connection.is_test_database());
        assert_eq!(session.app.palette().name, "Loblolly Dark");
    }
}

#[test]
fn every_shared_theme_is_offered() {
    let files = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../themes");
    let count = files.read_dir().unwrap().count();
    assert_eq!(
        theme::names().len(),
        count + 1,
        "and one that follows the system"
    );
    for name in &theme::names()[1..] {
        assert_eq!(theme::named(name, true).name, *name);
    }
}

#[test]
fn shortcuts_need_the_command_key() {
    use iced::keyboard::{key::Named, Key, Modifiers};
    let enter = Key::Named(Named::Enter);
    assert!(keys::shortcut(&enter, Modifiers::empty()).is_none());
    let command = Modifiers::COMMAND;
    for (modifiers, expected) in [(command, false), (command | Modifiers::SHIFT, true)] {
        let message = keys::shortcut(&enter, modifiers);
        assert!(matches!(message, Some(Message::Explain { analyze }) if analyze == expected));
    }
    // Pasting text is not pasting a plan.
    assert!(keys::shortcut(&Key::Character("v".into()), command).is_none());
}

/// Every shared theme, and the states that look different, drawn on the GPU into
/// `$LOBLOLLY_GUI_SHOTS`. To be looked at: there is nothing to compare them with.
/// By itself, because rime names the renderer in the environment, which the other
/// tests also do: `cargo test --test gui -- --ignored`
#[test]
#[ignore = "draws pictures to look at"]
fn pictures() {
    let directory = std::env::var_os("LOBLOLLY_GUI_SHOTS").map(PathBuf::from);
    let directory = directory.expect("LOBLOLLY_GUI_SHOTS names a directory");
    assert!(gpu_available(), "the graph is only drawn on a GPU");
    let draw = |session: &Session, name: &str| {
        let theme = theme::for_rime(&session.app.palette()).surface_theme("test");
        let image = render_on(Backend::Gpu, session.view(), &theme, SIZE);
        write_png(&directory.join(format!("{name}.png")), &image);
    };
    let mut session = small_plan();
    session.send(Message::Select(Origin::Graph, Some(1)));
    draw(&session, "marked");
    session = Session::new();
    draw(&session, "empty");
    session.send(Message::ShowConnection);
    draw(&session, "connection");
    session.send(Message::CloseConnection);
    session.send(Message::ShowRules);
    session.send(Message::ToggleRule(RuleId::RowMisestimate));
    session.send(Message::LimitEdit(RuleLimit::HotspotShare, "250".into()));
    draw(&session, "rules");
    let plan = std::env::var_os("LOBLOLLY_GUI_PLAN").map(PathBuf::from);
    let plan = plan.unwrap_or_else(|| fixture("sample-plan-misestimate"));
    session = Session::new();
    session.send(Message::OpenFile(plan));
    for name in &theme::names()[1..] {
        session.send(Message::Theme(name));
        draw(&session, &name.to_lowercase().replace(' ', "-"));
    }
    session.send(Message::Theme("Loblolly Dark"));
    let slowest = session.app.plan().unwrap().document.slowest_first()[0];
    session.send(Message::Select(Origin::Graph, Some(slowest)));
    draw(&session, "selected");
    session.send(Message::Look(graph::View::At {
        zoom: 1.4,
        center: iced::Point::new(400.0, 300.0),
    }));
    session.send(Message::Tab(Tab::Findings));
    session.send(Message::ExpandFinding(0));
    session.send(Message::Order(Order::SlowestFirst));
    session.type_query("DELETE FROM shop.orders");
    session.send(Message::PlanText(Err(
        "ERROR: it did not work\nHint: try again".into(),
    )));
    draw(&session, "findings");
}

#[test]
fn rules_are_changed_and_kept() {
    let directory = directory("rules");
    let file = directory.join("loblolly/window.json");
    let rules = directory.join("loblolly/rules.json");
    let mut session = Session::remembering(Some(file.clone()), "");
    session.send(Message::ReadRules);
    session.send(Message::OpenFile(fixture("sample-plan-spill")));
    let findings = |session: &Session| session.app.plan().unwrap().findings.len();
    let all = findings(&session);
    assert_eq!(session.app.rules_note(), None);
    session.send(Message::Select(Origin::Graph, Some(1)));

    // By the buttons, the way a person would.
    session.click("Rules…");
    session.click(RuleId::Hotspot.title());
    session.send(Message::LimitEdit(RuleLimit::HeapFetches, "none".into()));
    session.send(Message::SaveRules);
    assert!(
        session.app.rules_form.is_some(),
        "saved with a mistake in it"
    );
    assert!(!rules.exists());
    // Turned off, its fields are out of sight, and so must not hold up the rest.
    session.send(Message::ToggleRule(RuleId::HeapFetches));
    let form = session.app.rules_form.as_ref().unwrap();
    assert!(form.settings().is_some());
    session.send(Message::ToggleRule(RuleId::HeapFetches));
    session.send(Message::LimitEdit(RuleLimit::HeapFetches, "5000".into()));
    session.click("Save");
    assert!(session.app.rules_form.is_none());

    // The plan on screen follows, and the selection stays.
    assert!(findings(&session) < all);
    assert_eq!(session.app.selected, Some(1));
    let note = "Changed limits: heapFetches. Turned off: hotspot.";
    assert_eq!(session.app.rules_note().unwrap(), note);

    // Another start, and a plan that is opened after it.
    let mut later = Session::remembering(Some(file), "");
    later.send(Message::ReadRules);
    later.send(Message::OpenFile(fixture("sample-plan-spill")));
    assert_eq!(later.app.rules_note().unwrap(), note);
    assert_eq!(findings(&later), findings(&session));

    // Changed by hand, badly. Said once, and what was in the file is not lost.
    std::fs::write(&rules, "{\"hotspt\": {}}").unwrap();
    later.send(Message::ReadRules);
    assert_eq!(findings(&later), all);
    assert!(later.app.error.as_ref().unwrap().contains("hotspt"));
    later.send(Message::DismissError);
    later.send(Message::ReadRules);
    assert_eq!(later.app.error, None);
    assert!(later.app.rules_note().unwrap().contains("hotspt"));
    later.send(Message::ShowRules);
    later.send(Message::CloseRules);
    assert!(std::fs::read_to_string(&rules).unwrap().contains("hotspt"));

    later.send(Message::ShowRules);
    later.send(Message::ResetRules);
    later.send(Message::SaveRules);
    assert_eq!(std::fs::read_to_string(&rules).unwrap(), "{}\n");
    assert_eq!(later.app.rules_note(), None);
    std::fs::remove_dir_all(directory).unwrap();
}
