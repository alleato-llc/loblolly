//! Turns `EXPLAIN` JSON into an opinion.
//!
//! Knows nothing of databases or of screens. What has to match the other
//! implementations is written down in `docs/ARCHITECTURE.md`; names here follow
//! the Swift engine's so the two can be read side by side.

pub mod analysis;
pub mod archive;
pub mod audit;
pub mod format;
pub mod layout;
pub mod model;
pub mod palette;
pub mod sql;

pub use analysis::diagnose;
pub use analysis::diagnostic::{Diagnostic, RuleId, Severity};
pub use analysis::metrics::{Metric, MetricGroup};
pub use analysis::node_guide::NodeExplanation;
pub use analysis::pipeline::{QueryPipeline, ServerNotice, ServerStatistics, Step};
pub use analysis::plan::Plan;
pub use analysis::rule_settings::{RuleLimit, RuleSettings};
pub use analysis::stage::{Ending, PlanStage};
pub use analysis::stats::Stat;
pub use analysis::summary::PlanSummary;
pub use layout::PlanLayout;
pub use model::document::ExplainDocument;
pub use model::foreign_key::ForeignKey;
pub use model::kind::NodeKind;
pub use model::node::{BufferUsage, NodeMetrics, PlanNode};
pub use model::parser::{parse, ParseError};
