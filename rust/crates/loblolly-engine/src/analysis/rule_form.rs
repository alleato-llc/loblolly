//! The rules' settings as a form: what each rule and limit is called, and limits
//! as people type them. Shares are percentages here and fractions in the file.

use super::diagnostic::RuleId;
use super::rule_settings::{RuleLimit, RuleSettings};

impl RuleId {
    /// What it looks for.
    pub fn title(self) -> &'static str {
        match self {
            Self::Hotspot => "One node does much of the work",
            Self::RowMisestimate => "The row estimate is far off",
            Self::SequentialScan => "A sequential scan throws away most of what it reads",
            Self::GrowingScan => "A scan of a small table that will slow down as it grows",
            Self::DiskSort => "A sort spills to disk",
            Self::HashSpill => "A hash spills to disk",
            Self::TempFiles => "A node writes temporary files",
            Self::HeapFetches => "An index-only scan still visits the table",
            Self::LossyBitmap => "A bitmap runs out of memory",
            Self::NestedLoopBlowup => "A nested loop repeats its inner side many times",
            Self::FilterDiscard => "A filter throws away most of what it is given",
            Self::JoinFilterDiscard => "A join filter throws away many rows",
            Self::ParallelShortfall => "Fewer parallel workers start than planned",
            Self::IoBound => "A node waits for the disk",
            Self::MemoizeIneffective => "A Memoize cache seldom helps",
            Self::PlanningDominates => "Planning takes longer than running",
            Self::TriggerOverhead => "Triggers take much of the run",
            Self::JitOverhead => "JIT compilation takes much of the run",
            Self::NoAnalyze => "The plan has estimates only",
        }
    }
}

impl RuleLimit {
    pub fn label(self) -> &'static str {
        match self {
            Self::HotspotShare => "Share of the plan's work, at least",
            Self::HotspotTime => "Time of its own, at least",
            Self::MisestimateFactor => "Off by a factor of at least",
            Self::MisestimateRows => "Rows, at least",
            Self::SeqScanRows => "Rows read, at least",
            Self::SeqScanDiscarded => "Share thrown away, at least",
            Self::GrowingScanRows => "Rows read in one run, at least",
            Self::GrowingScanDiscarded => "Share thrown away, at least",
            Self::TempMegabytes => "Written, at least",
            Self::HeapFetches => "Visits, at least",
            Self::HeapFetchShare => "Visits as a share of rows, at least",
            Self::NestedLoopRepeats => "Repeats, at least",
            Self::FilterRows => "Rows thrown away, at least",
            Self::FilterDiscarded => "Share thrown away, at least",
            Self::JoinFilterRows => "Rows thrown away, at least",
            Self::IoBlocks => "Blocks read, at least",
            Self::IoShare => "Share of its time spent waiting, at least",
            Self::MemoizeLookups => "Lookups, at least",
            Self::MemoizeHitRatio => "Share answered from the cache, below",
            Self::PlanningTime => "Planning time, more than",
            Self::PlanningExecution => "Execution time, at least",
            Self::TriggerShare => "Share of the run, at least",
            Self::JitShare => "Share of the run, at least",
        }
    }

    /// What goes behind the number. Empty for one that has no unit.
    pub fn unit(self) -> &'static str {
        match self {
            _ if self.is_share() => "%",
            Self::HotspotTime | Self::PlanningTime | Self::PlanningExecution => "ms",
            Self::TempMegabytes => "MB",
            _ => "",
        }
    }
}

impl RuleSettings {
    /// A limit as a field shows it.
    pub fn entry(&self, limit: RuleLimit) -> String {
        let scale = if limit.is_share() { 100.0 } else { 1.0 };
        shown(self.limit(limit) * scale)
    }

    /// Takes what was typed. The error says what it has to be.
    pub fn enter(&mut self, limit: RuleLimit, text: &str) -> Result<(), &'static str> {
        let (scale, error) = if limit.is_share() {
            (100.0, "This has to be a number above 0 and at most 100.")
        } else {
            (1.0, "This has to be a number above 0.")
        };
        let number = typed(text).ok_or(error)? / scale;
        if self.set_limit(limit, number) {
            Ok(())
        } else {
            Err(error)
        }
    }

    pub fn short_query_entry(&self) -> String {
        shown(self.short_query())
    }

    pub fn enter_short_query(&mut self, text: &str) -> Result<(), &'static str> {
        let time = typed(text).ok_or("This has to be a number, 0 or more.")?;
        self.set_short_query(time);
        Ok(())
    }
}

/// Without the tail that a fraction times a hundred can have.
fn shown(number: f64) -> String {
    let rounded = (number * 1e6).round() / 1e6;
    // One too small for that is better long than shown as 0.
    let number = if rounded > 0.0 { rounded } else { number };
    number.to_string()
}

/// Digits and a point: a comma is a thousand to some and a tenth to others.
fn typed(text: &str) -> Option<f64> {
    let text = text.trim();
    let is_plain = text
        .bytes()
        .all(|byte| byte.is_ascii_digit() || byte == b'.');
    let number = text.parse().ok().filter(|number: &f64| number.is_finite());
    number.filter(|_| is_plain)
}
