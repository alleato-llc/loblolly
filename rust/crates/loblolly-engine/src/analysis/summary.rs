use super::diagnostic::{Diagnostic, RuleId, Severity};
use super::prose;
use super::stats::{stats, Stat};
use crate::format::{duration, rows};
use crate::model::document::ExplainDocument;

/// The plan in prose: two sentences, and then the longer story.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PlanSummary {
    pub headline: String,
    pub verdict: &'static str,
    pub verdict_severity: Severity,
    pub paragraphs: Vec<String>,
    pub stats: Vec<Stat>,
}

impl PlanSummary {
    pub fn new(document: &ExplainDocument, findings: &[Diagnostic]) -> Self {
        // A hotspot says where the work is, not that there is too much of it.
        // Every plan has one, so it gets no say in the verdict.
        let worst = findings
            .iter()
            .filter(|finding| finding.rule != RuleId::Hotspot)
            .map(|finding| finding.severity)
            .max()
            .unwrap_or(Severity::Info);
        Self {
            headline: match document.wall_time() {
                Some(wall) => format!("Query completed in {}", duration(wall)),
                None => format!(
                    "Estimated cost {}",
                    rows(document.root().metrics.total_cost)
                ),
            },
            verdict: match worst {
                Severity::Critical => {
                    "This plan has a critical problem — the planner is working from badly wrong \
                     information."
                }
                Severity::High => {
                    "This plan has serious inefficiencies that are costing real time."
                }
                Severity::Moderate => "This plan works, but there is clear room to improve it.",
                Severity::Low => "This plan is broadly healthy, with minor things worth noting.",
                Severity::Info if document.has_actuals() => {
                    "Nothing structurally wrong with this plan."
                }
                Severity::Info => "Estimates only — run with ANALYZE for a real assessment.",
            },
            verdict_severity: worst,
            paragraphs: prose::paragraphs(document, findings),
            stats: stats(document),
        }
    }
}
