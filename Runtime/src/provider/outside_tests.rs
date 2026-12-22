//! N10 and XP4: the `Outside` packets (moved out of tests.rs, which was at its limit).
use super::tests::tool_event;
use super::*;

/// N10: work in another checkout is an `outside` record with no file, a
/// record only; a packet naming a file, or an unknown kind, is refused.
#[test]
fn outside_packets_are_records_without_files() {
    let outside = |tool: &str| HookEvent {
        session_id: "fixture".into(),
        event: "Outside".into(),
        tool: tool.into(),
        actor: String::new(),
        call_id: Some("call".into()),
        successful: true,
        file_id: None,
        background: 0,
        commands: 0,
        text: None,
        conversation: None,
        place: None,
        copy: None,
    };
    for kind in ["read", "search", "edit"] {
        assert!(valid_packet(&outside(kind)));
        let activity = activity_for(&outside(kind)).unwrap();
        assert_eq!(
            (activity.kind.as_str(), activity.value.as_str()),
            ("outside", kind)
        );
        assert_eq!(activity.file_id, None);
    }
    assert!(!valid_packet(&outside("Bash")));
    assert!(!valid_packet(&HookEvent {
        file_id: Some("YQ==".into()),
        ..outside("read")
    }));
    let mut observer = ClaudeObserver::new(
        "fixture",
        Path::new("/fixture"),
        crate::provider::waiting::NewerHooks::ALL,
    )
    .unwrap();
    observer.reduce(tool_event("UserPromptSubmit", "", None, ""));
    let endpoint = observer
        .directory
        .path()
        .join("events.sock")
        .to_string_lossy()
        .into_owned();
    send_packets(&endpoint, vec![outside("edit")]).unwrap();
    let mut seen = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(5);
    while seen.is_empty() && Instant::now() < deadline {
        seen.extend(observer.poll());
        std::thread::sleep(Duration::from_millis(2));
    }
    assert!(
        matches!(&seen[..], [Update::Activity(a)] if a.kind == "outside" && a.value == "edit"),
        "{} updates",
        seen.len()
    );
    assert!(observer.active_tools.is_empty());
}

/// XP4: an `Outside` packet names a file exactly when it names a place in an
/// imported project; a place on any other packet is refused; the activity keeps
/// both.
#[test]
fn outside_packets_with_a_place_name_its_file() {
    let place = crate::place::PlaceRef {
        project: "other".into(),
        checkout: crate::place::Checkout::Other,
    };
    let outside = |file: Option<&str>, place: Option<crate::place::PlaceRef>| HookEvent {
        session_id: "fixture".into(),
        event: "Outside".into(),
        tool: "edit".into(),
        actor: String::new(),
        call_id: Some("call".into()),
        successful: true,
        file_id: file.map(str::to_owned),
        background: 0,
        commands: 0,
        text: None,
        conversation: None,
        place,
        copy: None,
    };
    let event = outside(Some("YS5ydw=="), Some(place.clone()));
    assert!(valid_packet(&event));
    let activity = activity_for(&event).unwrap();
    assert_eq!(activity.kind, "outside");
    assert_eq!(activity.file_id.as_deref(), Some("YS5ydw=="));
    assert_eq!(activity.place, Some(place.clone()));
    assert!(!valid_packet(&outside(None, Some(place.clone()))));
    assert!(!valid_packet(&outside(Some("YS5ydw=="), None)));
    assert!(!valid_packet(&outside(
        Some("YS5ydw=="),
        Some(crate::place::PlaceRef {
            project: "bad\nid".into(),
            checkout: crate::place::Checkout::Folder
        })
    )));
    let mut read = outside(Some("YS5ydw=="), Some(place));
    read.event = "PostToolUse".into();
    read.tool = "Read".into();
    assert!(!valid_packet(&read));
}
