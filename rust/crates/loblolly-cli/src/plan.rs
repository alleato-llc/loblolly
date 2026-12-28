use loblolly_engine::format::duration;
use loblolly_engine::{Plan, PlanNode, Step};

/// `Seq Scan shop.orders`
pub fn node_name(node: &PlanNode) -> String {
    match node.subject() {
        Some(subject) => format!("{} {subject}", node.title()),
        None => node.title(),
    }
}

pub fn step_time(step: Step, time: Option<f64>, plan: &Plan) -> String {
    match time {
        Some(time) => duration(time),
        None if step == Step::Execute && !plan.document.has_actuals() => "not run".into(),
        None => "not timed".into(),
    }
}
