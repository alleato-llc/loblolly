//! Rules about the run as a whole, which no node shows.

use super::diagnostic::{Diagnostic, RuleId, Severity};
use super::rule_settings::RuleLimit;
use crate::format::{duration, percent};
use crate::model::document::ExplainDocument;

pub fn findings(document: &ExplainDocument) -> Vec<Diagnostic> {
    let mut findings = Vec::new();
    let limit = |limit| document.rules.limit(limit);
    let Some(execution) = document.execution_time else {
        return findings;
    };

    if let Some(planning) = document.planning_time {
        if planning > execution && planning > limit(RuleLimit::PlanningTime) {
            findings.push(
                Diagnostic::new(
                    RuleId::PlanningDominates,
                    Severity::Moderate,
                    "Planning took longer than execution",
                    format!(
                        "Planning {} versus execution {}. For a query run often, the planner is \
                         now the bottleneck.",
                        duration(planning),
                        duration(execution)
                    ),
                )
                .advise(
                    "Consider a prepared statement so the plan is reused, or simplify the query \
                     -- planning cost grows quickly with the number of joined relations.",
                )
                .share(1.0),
            );
        }
    }
    if execution <= 0.0 || execution < document.rules.short_query() {
        return findings;
    }

    if !document.triggers.is_empty() {
        let time: f64 = document.triggers.iter().map(|t| t.time).sum();
        let share = time / execution;
        if share >= limit(RuleLimit::TriggerShare) {
            let worst =
                document
                    .triggers
                    .iter()
                    .reduce(|worst, t| if t.time > worst.time { t } else { worst });
            findings.push(
                Diagnostic::new(
                    RuleId::TriggerOverhead,
                    if share >= 0.4 {
                        Severity::Moderate
                    } else {
                        Severity::Low
                    },
                    format!("Triggers account for {} of runtime", percent(share)),
                    format!(
                        "{} across {} trigger(s). Slowest: {} at {}.",
                        duration(time),
                        document.triggers.len(),
                        worst.map_or("unknown", |t| &t.name),
                        duration(worst.map(|t| t.time))
                    ),
                )
                .advise(
                    "Trigger time is invisible in the plan tree. Check foreign keys without \
                     indexes on the referencing side.",
                )
                .share(share),
            );
        }
    }

    if let Some((time, functions)) = document.jit_timing() {
        let share = time / execution;
        if share >= limit(RuleLimit::JitShare) {
            findings.push(
                Diagnostic::new(
                    RuleId::JitOverhead,
                    Severity::Moderate,
                    format!("JIT compilation is {} of runtime", percent(share)),
                    format!(
                        "{} spent compiling {functions} functions. JIT pays off on long queries; \
                         on short ones it is pure overhead.",
                        duration(time)
                    ),
                )
                .advise("Raise jit_above_cost, or SET jit = off for this query.")
                .share(share),
            );
        }
    }
    findings
}
