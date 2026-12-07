use super::*;

#[test]
fn workspace_launch_accepts_optional_monitor_and_enables_named_workspace() {
    let config = Config::parse(
        r#"
version = 1

[[workspaces]]
workspace = 2
launch = "com.tinyspeck.slackmacgap"

[[workspaces]]
workspace = "M"
monitor = "secondary"
launch = "com.apple.Music"

[[workspaces]]
workspace = "G"
launch = "com.granola.app"
"#,
    )
    .unwrap();

    let m = WorkspaceId::named('M').unwrap();
    let g = WorkspaceId::named('G').unwrap();
    assert_eq!(
        config.workspace_launch(WorkspaceId::TWO),
        Some("com.tinyspeck.slackmacgap")
    );
    assert_eq!(config.workspace_launch(m), Some("com.apple.Music"));
    assert_eq!(config.workspace_launch(g), Some("com.granola.app"));
    assert_eq!(config.workspace_launch(WorkspaceId::ONE), None);

    let mut workspaces = Workspaces::default();
    config.configure_workspaces(&mut workspaces);
    assert_eq!(
        workspaces.assignment(WorkspaceId::TWO),
        &DisplaySelector::Main,
        "omitting monitor keeps the built-in display default"
    );
    assert_eq!(workspaces.assignment(m), &DisplaySelector::Secondary);
    assert_eq!(workspaces.assignment(g), &DisplaySelector::Main);
    assert!(workspaces.is_enabled(m));
    assert!(workspaces.is_enabled(g));
    assert_eq!(config.named_workspaces().collect::<Vec<_>>(), vec![m, g]);
}

#[test]
fn workspace_launch_validates_bundle_identifiers_and_requires_monitor_or_launch() {
    let empty_entry = Config::parse("version = 1\n[[workspaces]]\nworkspace = 2\n");
    assert_eq!(
        empty_entry.unwrap_err(),
        "workspace 2 must specify monitor or launch"
    );

    for bad in [
        "",
        "   ",
        "Safari",
        ".com.apple.Safari",
        "com.apple.Safari.",
        "com..Safari",
        "-a",
        "/Applications/Safari.app",
        "com.apple.Safari --args",
        "com.apple.Safari;rm",
        "com.apple.Safari\nnext",
        "_invalid.start",
    ] {
        let source = format!(
            "version = 1\n[[workspaces]]\nworkspace = 2\nlaunch = {}\n",
            toml_edit::Value::from(bad)
        );
        assert!(
            Config::parse(&source).is_err(),
            "expected invalid bundle_id {bad:?} to fail"
        );
    }

    let long = format!("com.{}", "a".repeat(252));
    assert!(validate_bundle_id(&long).is_err());
    assert!(validate_bundle_id("io.github.user_name.my-app2").is_ok());
}

#[test]
fn save_workspace_monitor_preserves_launch_when_clearing_monitor_override() {
    let dir = std::env::temp_dir().join(format!(
        "spaceman-config-launch-save-{}-{}",
        std::process::id(),
        now().as_nanos()
    ));
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join("config.toml");
    std::fs::write(
        &path,
        "version = 1\n\n[[workspaces]]\nworkspace = 2\nmonitor = \"secondary\"\nlaunch = \"com.tinyspeck.slackmacgap\"\n",
    )
    .unwrap();

    let saved = save_workspace_monitor_at(&path, WorkspaceId::TWO, &DisplaySelector::Main).unwrap();
    assert_eq!(
        saved.workspace_launch(WorkspaceId::TWO),
        Some("com.tinyspeck.slackmacgap")
    );
    let written = std::fs::read_to_string(&path).unwrap();
    assert!(!written.contains("monitor"), "{written}");
    assert!(
        written.contains("launch = \"com.tinyspeck.slackmacgap\""),
        "{written}"
    );

    drop(std::fs::remove_dir_all(dir));
}
