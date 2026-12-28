use super::diagnose;
use super::diagnostic::{Diagnostic, Severity};
use super::pipeline::{QueryPipeline, ServerStatistics};
use super::stage::PlanStage;
use super::summary::PlanSummary;
use crate::model::document::ExplainDocument;
use crate::sql::QueryLinks;

/// A plan with everything worked out from it, ready to show.
pub struct Plan {
    pub document: ExplainDocument,
    pub findings: Vec<Diagnostic>,
    pub summary: PlanSummary,
    pub stages: Vec<PlanStage>,
    pub pipeline: QueryPipeline,
    pub links: Option<QueryLinks>,
}

impl Plan {
    pub fn new(document: ExplainDocument, statistics: &ServerStatistics) -> Self {
        let findings = diagnose(&document);
        Self {
            summary: PlanSummary::new(&document, &findings),
            stages: document.stages(),
            pipeline: QueryPipeline::new(&document, statistics),
            links: document
                .query_text
                .as_deref()
                .map(|query| QueryLinks::new(&document, query)),
            findings,
            document,
        }
    }

    pub fn findings_on(&self, node_id: usize) -> impl Iterator<Item = &Diagnostic> {
        self.findings
            .iter()
            .filter(move |finding| finding.affected_node_ids.contains(&node_id))
    }

    pub fn worst_severity_on(&self, node_id: usize) -> Option<Severity> {
        self.findings_on(node_id).map(|f| f.severity).max()
    }

    /// Where the stage a node belongs to is in the list.
    pub fn stage_of(&self, node_id: usize) -> Option<usize> {
        self.stages
            .iter()
            .position(|stage| stage.node_ids.contains(&node_id))
    }
}
