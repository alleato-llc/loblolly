use super::*;
use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseEventKind};
use explorer::View;
use loblolly_engine::Plan;
use loblolly_engine::{parse, ServerStatistics};
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;

const QUERY: &str = "\
SELECT p.name, sum(oi.quantity) AS units FROM shop.order_items oi
JOIN shop.products p ON p.product_id = oi.product_id
JOIN shop.orders o ON o.order_id = oi.order_id
GROUP BY p.name";

fn plan(name: &str, query: Option<&str>) -> Plan {
    let path = format!(
        "{}/../../../fixtures/plans/{name}.json",
        env!("CARGO_MANIFEST_DIR")
    );
    let json = std::fs::read_to_string(path).unwrap();
    Plan::new(
        parse(&json, query).unwrap(),
        &ServerStatistics::NotCollected,
    )
}

fn theme(is_dark: bool) -> Theme {
    Theme::new(Palette::built_in(is_dark), true)
}

fn draw(screen: &mut Screen, explorer: &Explorer, width: u16, height: u16) -> Buffer {
    let area = Rect::new(0, 0, width, height);
    let mut buffer = Buffer::empty(area);
    screen.render(explorer, area, &mut buffer);
    buffer
}

fn text(buffer: &Buffer) -> String {
    let rows = buffer.content.chunks(buffer.area.width.into());
    rows.map(|row| row.iter().map(|cell| cell.symbol()).collect::<String>() + "\n")
        .collect()
}

fn shown(explorer: &Explorer) -> String {
    text(&draw(&mut Screen::new(theme(true)), explorer, 140, 45))
}

fn press(explorer: &mut Explorer, keys: &[KeyCode]) {
    for &key in keys {
        assert!(explorer.press(key.into()).is_continue());
    }
}

fn key(character: char) -> KeyCode {
    KeyCode::Char(character)
}

#[test]
fn moving_stops_at_the_ends() {
    let plan = plan("sample-plan-limit", None);
    let mut explorer = Explorer::new(&plan);
    for (keys, expected) in [
        (&[KeyCode::Up][..], 0),
        (&[KeyCode::Down, key('j')], 2),
        (
            &[KeyCode::End, KeyCode::Down],
            plan.document.nodes.len() - 1,
        ),
        (&[KeyCode::Home], 0),
    ] {
        press(&mut explorer, keys);
        assert_eq!(explorer.selected(), expected, "{keys:?}");
    }
}

#[test]
fn changing_view_keeps_the_place() {
    let plan = plan("sample-plan-limit", None);
    let mut explorer = Explorer::new(&plan);
    press(&mut explorer, &[KeyCode::End]);
    let node = explorer.node_id;
    press(&mut explorer, &[key('2')]);
    assert!(explorer.stage().node_ids.contains(&node));
    press(&mut explorer, &[KeyCode::Enter]);
    assert_eq!(
        (explorer.view, explorer.node_id),
        (View::Nodes, explorer.stage().head_id)
    );
    press(&mut explorer, &[KeyCode::Left]);
    assert_eq!(explorer.view, View::Findings);
    press(&mut explorer, &[KeyCode::Tab]);
    assert_eq!(explorer.view, View::Nodes);
}

#[test]
fn sorting_keeps_the_selection() {
    let plan = plan("sample-plan-limit", None);
    let mut explorer = Explorer::new(&plan);
    press(
        &mut explorer,
        &[KeyCode::Down, KeyCode::Down, KeyCode::Down],
    );
    let node = explorer.node_id;
    press(&mut explorer, &[key('s')]);
    assert_eq!(explorer.node_id, node);
    assert_eq!(
        plan.document.nodes[explorer.rows[0]].title(),
        "Parallel Hash Join"
    );
    press(&mut explorer, &[key('s')]);
    assert_eq!((explorer.node_id, explorer.selected()), (node, 3));
}

#[test]
fn help_and_quitting() {
    let plan = plan("sample-plan-limit", None);
    let mut explorer = Explorer::new(&plan);
    press(&mut explorer, &[key('?')]);
    assert!(shown(&explorer).contains("Any key closes this"));
    press(&mut explorer, &[KeyCode::Down]);
    assert!(!explorer.is_help_shown);
    assert_eq!(explorer.selected(), 0);
    // Only with ctrl.
    press(&mut explorer, &[key('c')]);
    assert!(explorer.press(key('q').into()).is_break());
    let ctrl_c = KeyEvent::new(key('c'), KeyModifiers::CONTROL);
    assert!(explorer.press(ctrl_c).is_break());
}

#[test]
fn each_view_shows_its_subject() {
    let plan = plan("sample-plan-limit", Some(QUERY));
    let mut explorer = Explorer::new(&plan);
    for (view, expected) in [
        (
            '1',
            &[
                "Parallel Hash Join",
                "╭─ Query ",
                "What the planner predicted",
            ][..],
        ),
        ('2', &["Build a hash table of shop.products", "Goes to"]),
        ('3', &["Rewrite", "not timed", "A saved plan records"][..2]),
        ('4', &["34% of the plan's work"]),
    ] {
        press(&mut explorer, &[key(view), KeyCode::Home]);
        let screen = shown(&explorer);
        for text in expected {
            assert!(
                screen.contains(text),
                "{text} is not in view {view}:\n{screen}"
            );
        }
    }
}

#[test]
fn a_plan_without_problems_is_described() {
    let json = r#"[{"Plan": {"Node Type": "Result", "Actual Rows": 1, "Actual Loops": 1,
        "Actual Total Time": 0.01}, "Execution Time": 0.02}]"#;
    let plan = Plan::new(parse(json, None).unwrap(), &ServerStatistics::NotCollected);
    let mut explorer = Explorer::new(&plan);
    press(&mut explorer, &[key('4'), KeyCode::Down, KeyCode::Enter]);
    let screen = shown(&explorer);
    assert!(screen.contains("Nothing to report."), "{screen}");
    assert!(
        screen.contains("The plan has 1 node nested 1 level deep."),
        "{screen}"
    );
}

/// A cell without one shows the terminal's own, whatever that is.
#[test]
fn every_cell_has_the_themes_background() {
    let plan = plan("sample-plan-limit", Some(QUERY));
    let mut explorer = Explorer::new(&plan);
    for keys in [
        &[key('1')][..],
        &[key('2')],
        &[key('3')],
        &[key('4')],
        &[key('?')],
    ] {
        press(&mut explorer, keys);
        let buffer = draw(&mut Screen::new(theme(true)), &explorer, 140, 45);
        let bare = |cell: &&ratatui::buffer::Cell| cell.bg == ratatui::style::Color::Reset;
        assert_eq!(buffer.content.iter().filter(bare).count(), 0, "{keys:?}");
    }
}

/// A crash here is a crash in somebody's terminal.
#[test]
fn draws_anything_at_any_size() {
    let sizes = [
        (200, 60),
        (100, 30),
        (99, 40),
        (80, 24),
        (30, 10),
        (12, 6),
        (3, 3),
        (1, 1),
    ];
    for name in [
        "sample-plan-limit",
        "sample-plan-estimates-only",
        "sample-plan-recursive",
        "rule-partition-discard",
    ] {
        let plan = plan(name, Some(QUERY));
        let mut explorer = Explorer::new(&plan);
        // The one screen throughout, as when a window is resized.
        let mut screen = Screen::new(theme(false));
        for (width, height) in sizes {
            for _ in View::ALL {
                press(&mut explorer, &[KeyCode::End, KeyCode::PageDown]);
                draw(&mut screen, &explorer, width, height);
                press(&mut explorer, &[key('?')]);
                draw(&mut screen, &explorer, width, height);
                press(&mut explorer, &[KeyCode::Esc, KeyCode::Tab]);
            }
        }
    }
}

#[test]
fn scrolling_stops_at_the_end_of_the_text() {
    let plan = plan("sample-plan-limit", None);
    let short = |explorer: &Explorer| text(&draw(&mut Screen::new(theme(true)), explorer, 140, 30));
    let mut explorer = Explorer::new(&plan);
    assert!(short(&explorer).contains(" more "));
    for _ in 0..50 {
        press(&mut explorer, &[KeyCode::PageDown]);
    }
    let screen = short(&explorer);
    assert!(
        screen.contains("What to watch") && !screen.contains(" more "),
        "{screen}"
    );
    explorer.wheel(MouseEventKind::ScrollUp);
    assert_eq!(explorer.detail_scroll, 497);
}

#[test]
fn escape_sequences_are_not_sent_to_the_terminal() {
    let plan = plan(
        "sample-plan-limit",
        Some("SELECT '\u{1b}]0;owned\u{7}'\r\n\tFROM shop.orders o"),
    );
    let screen = shown(&Explorer::new(&plan));
    assert!(screen.contains("owned"));
    assert!(!screen.replace('\n', "").contains(char::is_control));
}

#[test]
fn the_part_of_the_query_a_node_answers_for_is_marked() {
    let plan = plan("sample-plan-limit", Some(QUERY));
    let mut explorer = Explorer::new(&plan);
    let subject = |id: usize| plan.document.nodes[id].alias.as_deref();
    while subject(explorer.node_id) != Some("p") {
        press(&mut explorer, &[KeyCode::Down]);
    }
    let theme = theme(true);
    let query = query::Query::new(plan.links.as_ref().unwrap(), explorer.node_id, &theme, 80);
    let marked: Vec<String> = query
        .lines
        .iter()
        .flat_map(|line| &line.spans)
        .filter(|span| span.style == theme.marked())
        .map(|span| span.content.to_string())
        .collect();
    assert_eq!(marked, ["p.name", "p", "p.product_id", "p.name"]);
}

#[test]
fn colors_without_true_color_are_the_nearest_of_256() {
    let theme = Theme::new(Palette::built_in(true), false);
    let indexed = |style: ratatui::style::Style| match style.fg {
        Some(ratatui::style::Color::Indexed(index)) => index,
        other => panic!("{other:?}"),
    };
    // #64A0FF is nearest to #5FAFFF, and the pale ink to a grey or close to it.
    assert_eq!(indexed(theme.accent()), 75);
    assert!(matches!(indexed(theme.base()), 231 | 255 | 254 | 189 | 195));
}
