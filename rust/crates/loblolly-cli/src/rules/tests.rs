use super::*;
use loblolly_engine::RuleId;

fn read(args: Args, home: &str) -> Result<RuleSettings, String> {
    settings(&args, |name| (name == "HOME").then(|| home.to_string()))
}

#[test]
fn the_usual_file_may_be_missing_and_one_asked_for_may_not() {
    let directory = std::env::temp_dir().join(format!("loblolly-rules-{}", std::process::id()));
    let config = directory.join(".config/loblolly");
    std::fs::create_dir_all(&config).unwrap();
    let home = directory.to_str().unwrap();
    let file = config.join("rules.json");
    let asking = |path: &str| Args {
        rules: Some(path.into()),
        ..Args::default()
    };

    assert_eq!(read(Args::default(), home), Ok(RuleSettings::default()));
    assert!(read(asking("/no/such/file"), home).is_err());

    std::fs::write(&file, r#"{"off": ["hotspot"]}"#).unwrap();
    assert!(read(Args::default(), home).unwrap().is_off(RuleId::Hotspot));
    let without = Args {
        default_rules: true,
        ..Args::default()
    };
    assert_eq!(read(without, home), Ok(RuleSettings::default()));

    std::fs::write(&file, r#"{"of": []}"#).unwrap();
    let mistake = read(Args::default(), home).unwrap_err();
    assert!(mistake.contains("rules.json: There is no rule or setting called \"of\"."));
    std::fs::remove_dir_all(directory).unwrap();
}

#[test]
fn the_config_directory_has_to_be_absolute() {
    let file = |config: &str| {
        usual_file(|name| {
            let value = if name == "HOME" { "/home/me" } else { config };
            Some(value.to_string())
        })
    };
    let expected = |path: &str| Some(PathBuf::from(path));
    assert_eq!(file("/etc/me"), expected("/etc/me/loblolly/rules.json"));
    assert_eq!(file("me"), expected("/home/me/.config/loblolly/rules.json"));
    assert_eq!(usual_file(|_| None), None);
}
