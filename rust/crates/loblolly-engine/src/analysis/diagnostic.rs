/// How much a finding should worry you.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum Severity {
    Info,
    Low,
    Moderate,
    High,
    Critical,
}

impl Severity {
    pub fn label(self) -> &'static str {
        match self {
            Self::Info => "Note",
            Self::Low => "Low",
            Self::Moderate => "Moderate",
            Self::High => "High",
            Self::Critical => "Critical",
        }
    }
}

/// Which rule produced a finding. The catalogue is in `docs/ARCHITECTURE.md`.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum RuleId {
    Hotspot,
    RowMisestimate,
    SequentialScan,
    DiskSort,
    HashSpill,
    TempFiles,
    HeapFetches,
    LossyBitmap,
    NestedLoopBlowup,
    FilterDiscard,
    JoinFilterDiscard,
    ParallelShortfall,
    IoBound,
    MemoizeIneffective,
    PlanningDominates,
    TriggerOverhead,
    JitOverhead,
    NoAnalyze,
}

/// One observation about a plan.
#[derive(Clone, Debug, PartialEq)]
pub struct Diagnostic {
    pub rule: RuleId,
    pub severity: Severity,
    pub title: String,
    /// What was measured.
    pub detail: String,
    /// What to do about it, if there is something to do.
    pub recommendation: Option<String>,
    /// The node it is about. None when it is about the whole plan.
    pub node_id: Option<usize>,
    /// How much of the plan's work it is about, 0 to 1. Orders findings of equal
    /// severity.
    pub share: f64,
    /// More than `node_id` only when the same thing was found on several
    /// partitions of one table.
    pub affected_node_ids: Vec<usize>,
}

impl Diagnostic {
    pub(crate) fn new(
        rule: RuleId,
        severity: Severity,
        title: impl Into<String>,
        detail: impl Into<String>,
    ) -> Self {
        Self {
            rule,
            severity,
            title: title.into(),
            detail: detail.into(),
            recommendation: None,
            node_id: None,
            share: 0.0,
            affected_node_ids: Vec::new(),
        }
    }

    pub(crate) fn advise(mut self, recommendation: impl Into<String>) -> Self {
        self.recommendation = Some(recommendation.into());
        self
    }

    pub(crate) fn share(mut self, share: f64) -> Self {
        self.share = share.min(1.0);
        self
    }
}
