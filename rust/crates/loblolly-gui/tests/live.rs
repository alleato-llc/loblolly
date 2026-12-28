//! Against the container in `docker/`. Ignored unless asked for:
//! `cargo test --test live -- --ignored`

use loblolly_gui::{App, Dialogs, Effect, Message};
use std::path::PathBuf;

struct NoDialogs;

impl Dialogs for NoDialogs {
    fn open(&self) -> Option<PathBuf> {
        None
    }

    fn save(&self, _: &str) -> Option<PathBuf> {
        None
    }
}

fn send(app: &mut App, message: Message) {
    for effect in app.step(message) {
        if let Effect::Job(job) = effect {
            let answer = job.run().expect("an answer");
            send(app, answer);
        }
    }
}

fn app(sql: &str) -> App {
    let mut app = App::new(Box::new(NoDialogs), None, "");
    let mut sample = app.samples[0].clone();
    sample.sql = sql.into();
    app.step(Message::PickSample(sample));
    app
}

#[test]
#[ignore = "needs the test database"]
fn every_sample_is_planned_and_linked_to_its_query() {
    let samples = app("").samples;
    for sample in samples {
        let mut app = app(&sample.sql);
        send(&mut app, Message::Explain { analyze: false });
        assert_eq!(app.error, None, "{}", sample.name);
        let plan = app.plan().unwrap();
        assert!(!plan.document.has_actuals());
        assert!(
            plan.links.as_ref().unwrap().linked_nodes() > 0,
            "{}",
            sample.name
        );
        assert!(app.has_reached_server() && !app.is_query_edited());
    }
}

#[test]
#[ignore = "needs the test database"]
fn analyze_runs_a_delete_and_changes_nothing() {
    let delete = "DELETE FROM shop.order_items WHERE order_id < 100";
    let deleted = |app: &App| {
        let nodes = &app.plan().unwrap().document.nodes;
        nodes[1].metrics.total_actual_rows
    };
    let mut first = app(delete);
    send(&mut first, Message::Explain { analyze: true });
    assert_eq!(first.error, None);
    assert!(first.loaded.as_ref().unwrap().was_rolled_back);
    let mut second = app(delete);
    send(&mut second, Message::Explain { analyze: true });
    assert!(deleted(&first) > Some(0.0));
    assert_eq!(deleted(&first), deleted(&second), "they were still there");
}

#[test]
#[ignore = "needs the test database"]
fn the_server_says_what_is_wrong() {
    let mut app = app("SELECT nothing FROM shop.orders");
    send(&mut app, Message::Explain { analyze: false });
    assert!(app.error.as_ref().unwrap().contains("nothing"));
    assert!(app.running.is_none());

    send(&mut app, Message::ShowConnection);
    send(&mut app, Message::TestConnection);
    assert_eq!(app.connection_result, Some(Ok(())));
    app.connection.password.clear();
    app.connection.password.push_str("wrong");
    send(&mut app, Message::TestConnection);
    assert!(matches!(app.connection_result, Some(Err(_))));
}
