use super::{FindingReport, QueryReport};

/// Two runs of the same queries, side by side.
#[derive(Clone, Debug, PartialEq)]
pub struct Comparison {
    /// The queries in both. Ones with a new finding come first, and then those that
    /// gained the most pages.
    pub pairs: Vec<Pair>,
    /// Names of queries that are in one run only.
    pub gone: Vec<String>,
    pub new: Vec<String>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Pair {
    pub before: QueryReport,
    pub after: QueryReport,
    /// Findings of the first run that the second does not have.
    pub fixed: Vec<FindingReport>,
    pub added: Vec<FindingReport>,
}

impl Comparison {
    /// Queries are matched by name. Two runs of one query each need no name to go by.
    pub fn new(before: &[QueryReport], after: &[QueryReport]) -> Self {
        if let ([before], [after]) = (before, after) {
            return Self {
                pairs: vec![Pair::new(before, after)],
                gone: Vec::new(),
                new: Vec::new(),
            };
        }
        let mut pairs = Vec::new();
        let mut new = Vec::new();
        for report in after {
            match before.iter().find(|other| other.name == report.name) {
                Some(other) => pairs.push(Pair::new(other, report)),
                None => new.push(report.name.clone()),
            }
        }
        pairs.sort_by(|a, b| {
            let is_worse = |pair: &Pair| !pair.added.is_empty();
            let gained =
                |pair: &Pair| pair.after.pages.unwrap_or(0.0) - pair.before.pages.unwrap_or(0.0);
            is_worse(b)
                .cmp(&is_worse(a))
                .then(gained(b).total_cmp(&gained(a)))
        });
        let gone = before
            .iter()
            .filter(|report| !after.iter().any(|other| other.name == report.name))
            .map(|report| report.name.clone())
            .collect();
        Self { pairs, gone, new }
    }
}

impl Pair {
    fn new(before: &QueryReport, after: &QueryReport) -> Self {
        // Without a plan on both sides nothing can be said to have come or gone.
        let is_comparable = before.error.is_none() && after.error.is_none();
        let (old, new) = if is_comparable {
            (problems(before), problems(after))
        } else {
            Default::default()
        };
        Self {
            fixed: only_in(&old, &new),
            added: only_in(&new, &old),
            before: before.clone(),
            after: after.clone(),
        }
    }
}

fn problems(report: &QueryReport) -> Vec<&FindingReport> {
    let own = report
        .findings
        .iter()
        .filter(|finding| finding.is_problem());
    own.chain(report.nested.iter().flat_map(problems)).collect()
}

/// The findings of one list that the other has nothing like. Alike is the same rule
/// on the same table, or on the same kind of node where there is no table: the
/// figures in a finding change with every run, and so may its place in the plan.
fn only_in(findings: &[&FindingReport], others: &[&FindingReport]) -> Vec<FindingReport> {
    let mut others: Vec<_> = others.iter().map(|finding| key(finding)).collect();
    let mut only = Vec::new();
    for finding in findings {
        match others.iter().position(|other| *other == key(finding)) {
            Some(index) => {
                others.remove(index);
            }
            None => only.push((*finding).clone()),
        }
    }
    only
}

fn key(finding: &FindingReport) -> (&str, Option<&str>) {
    let place = finding.table.as_ref().or(finding.node.as_ref());
    (&finding.rule, place.map(String::as_str))
}
