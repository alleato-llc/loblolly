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
    pub const ALL: [Self; 5] = [
        Self::Info,
        Self::Low,
        Self::Moderate,
        Self::High,
        Self::Critical,
    ];

    /// The label in small letters, as a report in JSON and a command line spell it.
    pub fn named(name: &str) -> Option<Self> {
        Self::ALL
            .into_iter()
            .find(|severity| severity.name() == name)
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Info => "note",
            Self::Low => "low",
            Self::Moderate => "moderate",
            Self::High => "high",
            Self::Critical => "critical",
        }
    }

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
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum RuleId {
    Hotspot,
    RowMisestimate,
    SequentialScan,
    GrowingScan,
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

impl RuleId {
    /// In the order of the catalogue.
    pub const ALL: [Self; 19] = [
        Self::Hotspot,
        Self::RowMisestimate,
        Self::SequentialScan,
        Self::GrowingScan,
        Self::DiskSort,
        Self::HashSpill,
        Self::TempFiles,
        Self::HeapFetches,
        Self::LossyBitmap,
        Self::NestedLoopBlowup,
        Self::FilterDiscard,
        Self::JoinFilterDiscard,
        Self::ParallelShortfall,
        Self::IoBound,
        Self::MemoizeIneffective,
        Self::PlanningDominates,
        Self::TriggerOverhead,
        Self::JitOverhead,
        Self::NoAnalyze,
    ];

    /// As the catalogue and the settings file call it.
    pub fn name(self) -> &'static str {
        match self {
            Self::Hotspot => "hotspot",
            Self::RowMisestimate => "rowMisestimate",
            Self::SequentialScan => "sequentialScan",
            Self::GrowingScan => "growingScan",
            Self::DiskSort => "diskSort",
            Self::HashSpill => "hashSpill",
            Self::TempFiles => "tempFiles",
            Self::HeapFetches => "heapFetches",
            Self::LossyBitmap => "lossyBitmap",
            Self::NestedLoopBlowup => "nestedLoopBlowup",
            Self::FilterDiscard => "filterDiscard",
            Self::JoinFilterDiscard => "joinFilterDiscard",
            Self::ParallelShortfall => "parallelShortfall",
            Self::IoBound => "ioBound",
            Self::MemoizeIneffective => "memoizeIneffective",
            Self::PlanningDominates => "planningDominates",
            Self::TriggerOverhead => "triggerOverhead",
            Self::JitOverhead => "jitOverhead",
            Self::NoAnalyze => "noAnalyze",
        }
    }

    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|rule| rule.name() == name)
    }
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
    /// A statement that would make an index worth trying.
    pub suggested_index: Option<String>,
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
            suggested_index: None,
            node_id: None,
            share: 0.0,
            affected_node_ids: Vec::new(),
        }
    }

    pub(crate) fn advise(mut self, recommendation: impl Into<String>) -> Self {
        self.recommendation = Some(recommendation.into());
        self
    }

    pub(crate) fn index(mut self, statement: Option<String>) -> Self {
        self.suggested_index = statement;
        self
    }

    pub(crate) fn share(mut self, share: f64) -> Self {
        self.share = share.min(1.0);
        self
    }
}
