//! The rules' settings: the file the command-line tools read too, and the form it is
//! changed in.

use loblolly_engine::{RuleId, RuleLimit, RuleSettings};
use std::collections::BTreeMap;
use std::io::ErrorKind;
use std::path::Path;

/// Settings on their way to being saved, with the fields as they were typed.
#[derive(Clone, Debug)]
pub struct RulesForm {
    settings: RuleSettings,
    texts: BTreeMap<RuleLimit, String>,
    pub short_query: String,
}

impl RulesForm {
    pub fn new(settings: RuleSettings) -> Self {
        let limits = RuleId::ALL.into_iter().flat_map(RuleLimit::of);
        Self {
            texts: limits.map(|it| (it, settings.entry(it))).collect(),
            short_query: settings.short_query_entry(),
            settings,
        }
    }

    pub fn is_off(&self, rule: RuleId) -> bool {
        self.settings.is_off(rule)
    }

    pub fn toggle(&mut self, rule: RuleId) {
        self.settings.set_off(rule, !self.is_off(rule));
        // Its fields go out of sight, and a mistake there could not be found.
        for limit in RuleLimit::of(rule) {
            if self.mistake(limit).is_some() {
                self.texts.insert(limit, self.settings.entry(limit));
            }
        }
    }

    pub fn text(&self, limit: RuleLimit) -> &str {
        self.texts.get(&limit).map_or("", String::as_str)
    }

    pub fn edit(&mut self, limit: RuleLimit, text: String) {
        self.texts.insert(limit, text);
    }

    /// What is wrong with a field.
    pub fn mistake(&self, limit: RuleLimit) -> Option<&'static str> {
        let text = self.text(limit);
        self.settings.clone().enter(limit, text).err()
    }

    pub fn short_query_mistake(&self) -> Option<&'static str> {
        let text = &self.short_query;
        self.settings.clone().enter_short_query(text).err()
    }

    /// None while a field has a mistake in it.
    pub fn settings(&self) -> Option<RuleSettings> {
        let mut settings = self.settings.clone();
        settings.enter_short_query(&self.short_query).ok()?;
        for (limit, text) in &self.texts {
            settings.enter(*limit, text).ok()?;
        }
        Some(settings)
    }
}

/// No file is the same as one that changes nothing.
pub fn read(path: &Path) -> Result<RuleSettings, String> {
    let name = path.display();
    match std::fs::read(path) {
        Ok(bytes) => RuleSettings::from_json(&String::from_utf8_lossy(&bytes))
            .map_err(|mistake| format!("{name}: {mistake}")),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(RuleSettings::default()),
        Err(error) => Err(format!("{name} could not be read: {error}")),
    }
}

pub fn write(path: &Path, settings: &RuleSettings) -> Result<(), String> {
    let written = path
        .parent()
        .map_or(Ok(()), std::fs::create_dir_all)
        .and_then(|()| std::fs::write(path, settings.to_json()));
    written.map_err(|error| format!("{} could not be written: {error}", path.display()))
}
