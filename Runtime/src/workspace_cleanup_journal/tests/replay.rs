//! The cleanup journal's completed-replay refusals (split from tests.rs for N9).
use super::*;

#[test]
fn completed_replay_refuses_contradictory_owner_and_changed_raw_history() {
    let f = Fixture::new();
    f.record().unwrap();
    let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
    valid.phase = Phase::Completed {
        outcome: CompletedOutcome::Removed,
    };
    let original = serde_json::to_string_pretty(&valid).unwrap();
    f.set_record(&original);
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    fs::rename(
        Path::new(&f.session.workspace),
        f.data.join("retained-original-workspace"),
    )
    .unwrap();
    fs::rename(
        f.repository.common().join("atlas-iso"),
        f.repository.common().join("retained-original-iso"),
    )
    .unwrap();
    fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    let before = f.tables();
    // RID1: a device number alone is no contradiction (macOS can number a
    // volume differently after a restart); the same directories' replay
    // completes.
    for case in ["device", "data-device"] {
        let mut renumbered = valid.clone();
        match case {
            "device" => renumbered.owner.intent.root.device ^= 1,
            _ => renumbered.owner.intent.data.device ^= 1,
        }
        renumbered.entry.extra.insert(
            OWNER_KEY.into(),
            serde_json::to_value(&renumbered.owner).unwrap(),
        );
        f.set_record(&serde_json::to_string(&renumbered).unwrap());
        assert_eq!(
            f.record().unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed),
            "{case}"
        );
    }
    f.set_record(&original);
    for case in ["root", "common", "inode", "data-inode", "unknown", "format"] {
        let mut corrupt = valid.clone();
        match case {
            "root" => corrupt.owner.intent.root.path = PathBuf::from("/unrelated-original-root"),
            "common" => {
                corrupt.owner.intent.common.path = PathBuf::from("/unrelated-original-common")
            }
            "inode" => corrupt.owner.intent.common.inode ^= 1,
            "data-inode" => corrupt.owner.intent.data.inode ^= 1,
            "unknown" => {
                let mut raw: serde_json::Value =
                    serde_json::from_str(&corrupt.raw_session).unwrap();
                raw["future_unknown"] = "changed bytes".into();
                corrupt.raw_session = serde_json::to_string_pretty(&raw).unwrap();
            }
            _ => {
                corrupt.raw_session = serde_json::to_string(
                    &serde_json::from_str::<serde_json::Value>(&corrupt.raw_session).unwrap(),
                )
                .unwrap()
            }
        }
        // Matching duplicated ISO owner must not hide disagreement with
        // the unchanged historical repository or current raw Session.
        corrupt.entry.extra.insert(
            OWNER_KEY.into(),
            serde_json::to_value(&corrupt.owner).unwrap(),
        );
        let bytes = serde_json::to_string(&corrupt).unwrap();
        f.set_record(&bytes);
        assert!(f.record().is_err(), "{case}");
        assert_eq!(f.stored().unwrap(), bytes, "{case}");
        assert_eq!(f.tables(), before, "{case}");
    }
    f.set_record(&original);
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    assert_eq!(f.stored().unwrap(), original);
}

#[test]
fn completed_replay_refuses_unsupported_repository_versions_without_live_paths() {
    let mut accepted_versions = Vec::new();
    for linked in [false, true] {
        let f = Fixture::with_linked_root(linked);
        assert_eq!(f.record().unwrap(), Recorded::Requested);
        let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        valid.phase = Phase::Completed {
            outcome: CompletedOutcome::Removed,
        };
        let original = serde_json::to_string_pretty(&valid).unwrap();
        let repository_key = format!("repository_identity:{}", f.session.project_id);
        let original_binding = text(&f.db.0, &repository_key).unwrap().unwrap();
        f.set_record(&original);
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-original-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-original-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        for version in [0, 2, u32::MAX] {
            let mut value = serde_json::to_value(&f.repository).unwrap();
            value["version"] = version.into();
            let unsupported: Repository = serde_json::from_value(value).unwrap();
            let mut journal = valid.clone();
            journal.repository = unsupported.clone();
            let bytes = serde_json::to_string_pretty(&journal).unwrap();
            f.db.0
                .execute(
                    "UPDATE metadata SET value=?1 WHERE key=?2",
                    params![serde_json::to_string(&unsupported).unwrap(), repository_key],
                )
                .unwrap();
            f.set_record(&bytes);
            let supplied =
                repository_identity::load_record(&f.db.0, &f.session.project_id).unwrap();
            assert!(equal(&supplied, &unsupported).unwrap());
            let before = f.tables();
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            let result = record_requested(
                f.session.clone(),
                supplied,
                &f.data,
                f.files.clone(),
                f.request.clone(),
            );
            eprintln!("Repository version={version} linked={linked}: {result:?}");
            if result.is_ok() {
                accepted_versions.push((linked, version));
            }
            assert_eq!(f.stored().unwrap(), bytes);
            assert_eq!(f.tables(), before);
            assert!(!Path::new(&f.session.workspace).exists());
            assert!(!f.repository.common().join("atlas-iso").exists());
            assert!(!f.repository.common().join("atlas-operation.lock").exists());
            f.db.0.execute_batch("ROLLBACK").unwrap();
            // Restoring only the original supported binding/record must
            // replay read-only even though the original paths stay absent.
            f.db.0
                .execute(
                    "UPDATE metadata SET value=?1 WHERE key=?2",
                    params![original_binding, repository_key],
                )
                .unwrap();
            f.set_record(&original);
            let restored = f.tables();
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            assert_eq!(
                f.record().unwrap(),
                Recorded::AlreadyCompleted(CompletedOutcome::Removed)
            );
            assert_eq!(f.tables(), restored);
            assert_eq!(f.stored().unwrap(), original);
            f.db.0.execute_batch("ROLLBACK").unwrap();
        }
    }
    assert!(
        accepted_versions.is_empty(),
        "Unsupported historical Repository versions accepted: {accepted_versions:?}"
    );
}

#[test]
fn completed_replay_refuses_repeated_path_contradictions_for_main_and_linked_roots() {
    for linked in [false, true] {
        let f = Fixture::with_linked_root(linked);
        assert_eq!(f.record().unwrap(), Recorded::Requested);
        let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
        assert_eq!(
            matches!(valid.administrative[1], NamedProof::File { .. }),
            linked
        );
        valid.phase = Phase::Completed {
            outcome: CompletedOutcome::Removed,
        };
        let original = serde_json::to_string_pretty(&valid).unwrap();
        f.set_record(&original);
        fs::rename(
            Path::new(&f.session.workspace),
            f.data.join("retained-original-workspace"),
        )
        .unwrap();
        fs::rename(
            f.repository.common().join("atlas-iso"),
            f.repository.common().join("retained-original-iso"),
        )
        .unwrap();
        fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
        let before = f.tables();
        for case in [
            "workspace-parent-device",
            "workspace-parent-inode",
            "root-admin-inode",
            "root-git-device",
            "root-head-parent-device",
            "absent-parent-inode",
            "present-below-absent",
            "directory-file-conflict",
        ] {
            let mut corrupt = valid.clone();
            match case {
                "workspace-parent-device" | "workspace-parent-inode" => {
                    let NamedProof::File { parent, .. } = &mut corrupt.administrative[0] else {
                        panic!("Workspace .git must be a file");
                    };
                    if case.ends_with("device") {
                        parent.device ^= 1;
                    } else {
                        parent.inode ^= 1;
                    }
                }
                "root-admin-inode" => corrupt.directories[2].inode ^= 1,
                "root-git-device" => match &mut corrupt.administrative[1] {
                    NamedProof::Directory { directory } => directory.device ^= 1,
                    NamedProof::File { parent, .. } => parent.device ^= 1,
                    _ => panic!("Root .git must exist"),
                },
                "root-head-parent-device" => {
                    let NamedProof::File { parent, .. } = &mut corrupt.administrative[2] else {
                        panic!("Original HEAD must be a file");
                    };
                    parent.device ^= 1;
                }
                "absent-parent-inode" => {
                    let NamedProof::Absent { parent, .. } = &mut corrupt.administrative[9] else {
                        panic!("Fixture packed-refs must be absent");
                    };
                    parent.inode ^= 1;
                }
                "present-below-absent" => {
                    corrupt.administrative[10] = NamedProof::Absent {
                        parent: valid.owner.intent.common.clone(),
                        missing: valid.owner.intent.common.path.join("refs"),
                    };
                }
                "directory-file-conflict" => {
                    // Root administration is pinned as a directory. A
                    // main root .git cannot also be a regular file; in a
                    // linked root its real file parent must remain a dir.
                    if linked {
                        let NamedProof::File { parent, .. } = &mut corrupt.administrative[1] else {
                            panic!("Linked root .git must be a file");
                        };
                        parent.inode ^= 1;
                    } else {
                        corrupt.administrative[1] = NamedProof::File {
                            parent: valid.owner.intent.root.clone(),
                            file: FileProof {
                                path: valid.owner.intent.common.path.clone(),
                                device: valid.owner.intent.common.device,
                                inode: valid.owner.intent.common.inode,
                                digest: "0".repeat(64),
                                limit: 4096,
                            },
                        };
                    }
                }
                _ => unreachable!(),
            }
            let bytes = serde_json::to_string(&corrupt).unwrap();
            f.set_record(&bytes);
            f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
            let result = f.record();
            f.db.0.execute_batch("ROLLBACK").unwrap();
            if case.ends_with("-device") {
                // RID1: a device number alone is no contradiction (macOS can
                // number a volume differently after a restart).
                assert!(result.is_ok(), "linked={linked}, case={case}: {result:?}");
            } else {
                assert!(result.is_err(), "linked={linked}, case={case}: {result:?}");
            }
            assert_eq!(f.stored().unwrap(), bytes, "{case}");
            assert_eq!(f.tables(), before, "{case}");
            assert!(!Path::new(&f.session.workspace).exists());
            assert!(!f.repository.common().join("atlas-iso").exists());
            assert!(!f.repository.common().join("atlas-operation.lock").exists());
        }
        f.set_record(&original);
        f.db.0.execute_batch("BEGIN IMMEDIATE").unwrap();
        let result = f.record();
        f.db.0.execute_batch("ROLLBACK").unwrap();
        assert_eq!(
            result.unwrap(),
            Recorded::AlreadyCompleted(CompletedOutcome::Removed)
        );
        assert_eq!(f.stored().unwrap(), original);
        assert_eq!(f.tables(), before);
    }
}

#[test]
fn completed_replay_refuses_malformed_original_proof_shape_without_filesystem_access() {
    let f = Fixture::new();
    f.record().unwrap();
    let mut valid: Journal = serde_json::from_str(&f.stored().unwrap()).unwrap();
    valid.phase = Phase::Completed {
        outcome: CompletedOutcome::Removed,
    };
    let original = serde_json::to_string(&valid).unwrap();
    f.set_record(&original);
    fs::rename(
        Path::new(&f.session.workspace),
        f.data.join("retained-original-workspace"),
    )
    .unwrap();
    fs::rename(
        f.repository.common().join("atlas-iso"),
        f.repository.common().join("retained-original-iso"),
    )
    .unwrap();
    fs::remove_file(f.repository.common().join("atlas-operation.lock")).unwrap();
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    let before = f.tables();
    for case in [
        "digest",
        "limit",
        "state-path",
        "home",
        "directories",
        "administrative",
        "directory-path",
        "file-parent",
        "file-path",
        "absent-path",
        "locked-digest",
    ] {
        let mut corrupt = valid.clone();
        match case {
            "digest" => corrupt.iso_state.digest = "not-a-sha256-fingerprint".into(),
            "limit" => corrupt.iso_state.limit = u64::MAX,
            "state-path" => corrupt.iso_state.path = PathBuf::from("/unrelated-state"),
            "home" => corrupt.iso_home.path = PathBuf::from("/unrelated-home"),
            "directories" => corrupt.directories.clear(),
            "administrative" => corrupt.administrative.clear(),
            "directory-path" => corrupt.directories[0].path = PathBuf::from("/unrelated-workspace"),
            "file-parent" => {
                if let NamedProof::File { parent, .. } = &mut corrupt.administrative[0] {
                    parent.path = PathBuf::from("/unrelated-parent");
                }
            }
            "file-path" => {
                if let NamedProof::File { file, .. } = &mut corrupt.administrative[0] {
                    file.path = PathBuf::from("/unrelated-file");
                }
            }
            "absent-path" => {
                corrupt.administrative[9] = NamedProof::Absent {
                    parent: valid.owner.intent.common.clone(),
                    missing: PathBuf::from("/unrelated-absent"),
                }
            }
            _ => {
                if let NamedProof::File { file, .. } = &mut corrupt.administrative[8] {
                    file.digest = "0".repeat(64);
                }
            }
        }
        let bytes = serde_json::to_string(&corrupt).unwrap();
        f.set_record(&bytes);
        assert!(f.record().is_err(), "{case}");
        assert_eq!(f.stored().unwrap(), bytes, "{case}");
        assert_eq!(f.tables(), before, "{case}");
    }
    f.set_record(&original);
    assert_eq!(
        f.record().unwrap(),
        Recorded::AlreadyCompleted(CompletedOutcome::Removed)
    );
    assert!(!f.repository.common().join("atlas-iso").exists());
    assert!(!f.repository.common().join("atlas-operation.lock").exists());
}
