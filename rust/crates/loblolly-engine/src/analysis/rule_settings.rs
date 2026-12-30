//! Which rules are on, and from where they start to fire.
//!
//! Only that is anyone's to choose. How severe a finding is stays the same for
//! everybody, or "High" would mean something else in each report. The format is
//! in `docs/ARCHITECTURE.md`.

use super::diagnostic::RuleId;
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};

/// What a rule needs to see before it speaks.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum RuleLimit {
    HotspotShare,
    HotspotTime,
    MisestimateFactor,
    MisestimateRows,
    SeqScanRows,
    SeqScanDiscarded,
    GrowingScanRows,
    GrowingScanDiscarded,
    TempMegabytes,
    HeapFetches,
    HeapFetchShare,
    NestedLoopRepeats,
    FilterRows,
    FilterDiscarded,
    JoinFilterRows,
    IoBlocks,
    IoShare,
    MemoizeLookups,
    MemoizeHitRatio,
    PlanningTime,
    PlanningExecution,
    TriggerShare,
    JitShare,
}

impl RuleLimit {
    /// The limits of a rule. None for one that can only be turned off.
    pub fn of(rule: RuleId) -> impl Iterator<Item = Self> {
        let limits = LIMITS.iter().filter(move |limit| limit.1 == rule);
        limits.map(|limit| limit.0)
    }

    /// Its name in the file and its default.
    fn definition(self) -> (&'static str, f64) {
        let known = LIMITS.iter().find(|known| known.0 == self);
        known.map_or(("", f64::INFINITY), |known| (known.2, known.3))
    }

    pub fn is_share(self) -> bool {
        self.definition().0.ends_with("Share")
    }

    fn allows(self, number: f64) -> bool {
        number.is_finite() && number > 0.0 && (!self.is_share() || number <= 1.0)
    }
}

/// Every limit, with its rule, its name in the file and its default.
#[rustfmt::skip]
const LIMITS: [(RuleLimit, RuleId, &str, f64); 23] = [
    (RuleLimit::HotspotShare, RuleId::Hotspot, "minShare", 0.25),
    // Or a trivial plan reports "100% of the work" for an index lookup.
    (RuleLimit::HotspotTime, RuleId::Hotspot, "minMs", 1.0),
    (RuleLimit::MisestimateFactor, RuleId::RowMisestimate, "minFactor", 10.0),
    // 20x off on five rows is noise.
    (RuleLimit::MisestimateRows, RuleId::RowMisestimate, "minRows", 100.0),
    (RuleLimit::SeqScanRows, RuleId::SequentialScan, "minRows", 10_000.0),
    (RuleLimit::SeqScanDiscarded, RuleId::SequentialScan, "minDiscardedShare", 0.90),
    // For every run of the scan: a table of five rows read a thousand times is not
    // one that grows.
    (RuleLimit::GrowingScanRows, RuleId::GrowingScan, "minRows", 1_000.0),
    (RuleLimit::GrowingScanDiscarded, RuleId::GrowingScan, "minDiscardedShare", 0.99),
    (RuleLimit::TempMegabytes, RuleId::TempFiles, "minMegabytes", 1.0),
    (RuleLimit::HeapFetches, RuleId::HeapFetches, "minFetches", 1_000.0),
    (RuleLimit::HeapFetchShare, RuleId::HeapFetches, "minShare", 0.10),
    (RuleLimit::NestedLoopRepeats, RuleId::NestedLoopBlowup, "minRepeats", 10_000.0),
    (RuleLimit::FilterRows, RuleId::FilterDiscard, "minRows", 10_000.0),
    (RuleLimit::FilterDiscarded, RuleId::FilterDiscard, "minDiscardedShare", 0.90),
    (RuleLimit::JoinFilterRows, RuleId::JoinFilterDiscard, "minRows", 10_000.0),
    (RuleLimit::IoBlocks, RuleId::IoBound, "minBlocks", 1_000.0),
    (RuleLimit::IoShare, RuleId::IoBound, "minShare", 0.30),
    (RuleLimit::MemoizeLookups, RuleId::MemoizeIneffective, "minLookups", 1_000.0),
    (RuleLimit::MemoizeHitRatio, RuleId::MemoizeIneffective, "maxHitShare", 0.50),
    (RuleLimit::PlanningTime, RuleId::PlanningDominates, "minMs", 5.0),
    // Against less than this, any planning at all is the longer of the two.
    (RuleLimit::PlanningExecution, RuleId::PlanningDominates, "minExecutionMs", 1.0),
    (RuleLimit::TriggerShare, RuleId::TriggerOverhead, "minShare", 0.10),
    (RuleLimit::JitShare, RuleId::JitOverhead, "minShare", 0.20),
];

const OFF: &str = "off";
const SHORT_QUERY: &str = "shortQueryMs";
const SHORT_QUERY_DEFAULT: f64 = 10.0;

/// The defaults, but for what somebody changed.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct RuleSettings {
    off: BTreeSet<RuleId>,
    changed: BTreeMap<RuleLimit, f64>,
    short_query: Option<f64>,
}

impl RuleSettings {
    /// Reads the file. The error is what is wrong with it, in words: a mistake
    /// that was passed over would look like a rule that does not work.
    pub fn from_json(text: &str) -> Result<Self, String> {
        let file: Value = serde_json::from_str(text.trim_start_matches('\u{feff}'))
            .map_err(|error| format!("It is not valid JSON: {error}"))?;
        let Value::Object(file) = file else {
            return Err("It has to be a JSON object.".into());
        };
        let mut settings = Self::default();
        // In the order of their names, so that which mistake is reported first
        // does not depend on the implementation.
        for (key, value) in &file {
            if key == OFF {
                settings.off = rules_off(value)?;
            } else if key == SHORT_QUERY {
                // Zero says that no query is too short.
                let time = value.as_f64().filter(|&ms| ms >= 0.0);
                let time = time.ok_or(format!("{SHORT_QUERY} has to be a number, 0 or more."))?;
                settings.set_short_query(time);
            } else if let Some(rule) = RuleId::named(key) {
                settings.change(rule, value)?;
            } else {
                return Err(format!("There is no rule or setting called \"{key}\"."));
            }
        }
        Ok(settings)
    }

    fn change(&mut self, rule: RuleId, value: &Value) -> Result<(), String> {
        let name = rule.name();
        let known: Vec<_> = LIMITS.iter().filter(|limit| limit.1 == rule).collect();
        if known.is_empty() {
            return Err(format!("{name} has no limits. It can only be turned off."));
        }
        let Value::Object(given) = value else {
            return Err(format!("{name} has to be an object with its limits."));
        };
        for (key, value) in given {
            let Some(&&(limit, ..)) = known.iter().find(|limit| limit.2 == key) else {
                let names: Vec<_> = known.iter().map(|limit| limit.2).collect();
                return Err(format!(
                    "{name} has no limit called \"{key}\". It has {}.",
                    names.join(" and ")
                ));
            };
            if !value.as_f64().is_some_and(|it| self.set_limit(limit, it)) {
                let range = if limit.is_share() {
                    "above 0 and at most 1"
                } else {
                    "above 0"
                };
                return Err(format!("{name}.{key} has to be a number {range}."));
            }
        }
        Ok(())
    }

    pub fn is_off(&self, rule: RuleId) -> bool {
        self.off.contains(&rule)
    }

    pub fn limit(&self, limit: RuleLimit) -> f64 {
        let changed = self.changed.get(&limit).copied();
        changed.unwrap_or_else(|| limit.definition().1)
    }

    pub fn set_off(&mut self, rule: RuleId, is_off: bool) {
        if is_off {
            self.off.insert(rule);
        } else {
            self.off.remove(&rule);
        }
    }

    /// False, and nothing changed, for a number the limit cannot be.
    pub fn set_limit(&mut self, limit: RuleLimit, number: f64) -> bool {
        if !limit.allows(number) {
            return false;
        }
        if number == limit.definition().1 {
            self.changed.remove(&limit);
        } else {
            self.changed.insert(limit, number);
        }
        true
    }

    /// In milliseconds, and not below zero.
    pub fn set_short_query(&mut self, time: f64) {
        self.short_query = Some(time).filter(|&time| time != SHORT_QUERY_DEFAULT);
    }

    /// The file for these settings: only what is not as it comes, so that a
    /// default that gets better reaches everybody who never touched it.
    pub fn to_json(&self) -> String {
        let mut entries = Vec::new();
        if !self.off.is_empty() {
            let names: Vec<_> = self
                .off
                .iter()
                .map(|r| format!("\"{}\"", r.name()))
                .collect();
            entries.push(format!("\"{OFF}\": [{}]", names.join(", ")));
        }
        if let Some(time) = self.short_query {
            entries.push(format!("\"{SHORT_QUERY}\": {time}"));
        }
        for rule in RuleId::ALL {
            let changed = RuleLimit::of(rule).filter_map(|limit| {
                let number = self.changed.get(&limit)?;
                Some(format!("\"{}\": {number}", limit.definition().0))
            });
            let changed: Vec<_> = changed.collect();
            if !changed.is_empty() {
                entries.push(format!("\"{}\": {{ {} }}", rule.name(), changed.join(", ")));
            }
        }
        if entries.is_empty() {
            return "{}\n".into();
        }
        format!("{{\n  {}\n}}\n", entries.join(",\n  "))
    }

    /// Runs shorter than this, in milliseconds, are not told where their time
    /// went: a large share of nothing is nothing.
    pub fn short_query(&self) -> f64 {
        self.short_query.unwrap_or(SHORT_QUERY_DEFAULT)
    }

    /// A line on what is not as it comes, so that two people who see different
    /// findings on one plan can see why. None when all of it is.
    pub fn note(&self) -> Option<String> {
        let is_changed = |rule: &RuleId| {
            let mut limits = LIMITS.iter().filter(|limit| limit.1 == *rule);
            !self.is_off(*rule) && limits.any(|limit| self.changed.contains_key(&limit.0))
        };
        let mut changed: Vec<&str> = RuleId::ALL
            .iter()
            .filter(|rule| is_changed(rule))
            .map(|rule| rule.name())
            .collect();
        if self.short_query.is_some() {
            changed.push(SHORT_QUERY);
        }
        let off: Vec<&str> = RuleId::ALL
            .iter()
            .filter(|rule| self.is_off(**rule))
            .map(|rule| rule.name())
            .collect();
        let part = |title: &str, names: Vec<&str>| {
            (!names.is_empty()).then(|| format!("{title}: {}.", names.join(", ")))
        };
        let parts = [part("Changed limits", changed), part("Turned off", off)];
        let parts: Vec<String> = parts.into_iter().flatten().collect();
        (!parts.is_empty()).then(|| parts.join(" "))
    }
}

fn rules_off(value: &Value) -> Result<BTreeSet<RuleId>, String> {
    let names = value.as_array().and_then(|names| {
        let names = names.iter().map(Value::as_str);
        names.collect::<Option<Vec<&str>>>()
    });
    let names = names.ok_or(format!("{OFF} has to be a list of rules' names."))?;
    names
        .into_iter()
        .map(|name| RuleId::named(name).ok_or(format!("There is no rule called \"{name}\".")))
        .collect()
}
