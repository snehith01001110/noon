use super::*;

const TASK: &str = "0f4e8c2a-5b7d-4e61-9a3c-2d1b0e9f8a76";
const PNG: &[u8] = b"\x89PNG\r\n\x1a\nrest of a picture";

fn attachment(file: &str, kind: Kind, bytes: &[u8]) -> Attachment {
    Attachment {
        file: file.into(),
        name: format!("the user's {file}"),
        kind,
        size: bytes.len() as u64,
        sha256: format!("{:x}", Sha256::digest(bytes)),
    }
}

fn of_size(number: usize, size: u64) -> Attachment {
    Attachment {
        size,
        ..attachment(&format!("{number}-big.bin"), Kind::File, b"")
    }
}

fn said<T: std::fmt::Debug>(result: Result<T>) -> String {
    format!("{:#}", result.unwrap_err())
}

fn upload(data: &Path) -> PathBuf {
    uploads(data).join(TASK)
}

#[test]
fn stored_names_stay_in_their_folder() {
    let long = format!("1-{}", "a".repeat(62));
    assert_eq!(long.len(), 64);
    for good in ["1-a", "10-Screenshot_2.png", "2-a..b", "3-9.tar.gz", &long] {
        attachment(good, Kind::File, b"x").validate().unwrap();
    }
    let longer = format!("{long}a");
    for bad in [
        "",
        "a",
        "1",
        "1-",
        "-a",
        "../x",
        "1-../x",
        "1-a/b",
        "1-.hidden",
        "1--a",
        "1-a b",
        "1-a,b",
        "1-ä",
        "1-a\n",
        "0-a",
        "01-a",
        "+1-a",
        "11-a",
        "99999999999999999999-a",
        &longer,
    ] {
        let refused = attachment(bad, Kind::File, b"x").validate();
        assert!(refused.is_err(), "{bad:?} was taken");
    }
}

#[test]
fn shown_names_digests_and_limits_are_checked() {
    let good = attachment("1-a", Kind::File, b"x");
    for name in ["", "  ", "a\nb", "a\u{7f}", &"é".repeat(128)] {
        let bad = Attachment {
            name: name.into(),
            ..good.clone()
        };
        assert!(bad.validate().is_err(), "{name:?} was taken");
    }
    let bad = Attachment {
        sha256: good.sha256.to_uppercase(),
        ..good.clone()
    };
    assert!(bad.validate().is_err());
    validate(&[]).unwrap();
    let mib = 1024 * 1024;
    validate(&[
        of_size(1, 20 * mib),
        of_size(2, 20 * mib),
        of_size(3, 10 * mib),
    ])
    .unwrap();
    let over = [
        of_size(1, 20 * mib),
        of_size(2, 20 * mib),
        of_size(3, 10 * mib + 1),
    ];
    assert!(said(validate(&over)).contains("50 MB together"));
    assert!(said(validate(&[of_size(1, 20 * mib + 1)])).contains("larger than 20 MB"));
    let mut many: Vec<_> = (1..=10).map(|n| of_size(n, 1)).collect();
    validate(&many).unwrap();
    many.push(of_size(1, 1));
    assert!(said(validate(&many)).contains("at most 10"));
    // `1-a.part` would be where `1-a` arrives.
    let same = [
        attachment("1-a", Kind::File, b"x"),
        attachment("1-a.part", Kind::File, b"y"),
    ];
    assert!(said(validate(&same)).contains("same number"));
}

#[test]
fn pieces_arrive_in_order_whatever_is_repeated() {
    let folder = tempfile::tempdir().unwrap();
    let data = folder.path();
    let bytes: Vec<u8> = (0..1000u32).flat_map(|n| n.to_le_bytes()).collect();
    let a = attachment("1-numbers.bin", Kind::File, &bytes);
    let only = std::slice::from_ref(&a);
    let send = |from: usize, to: usize| put(data, TASK, &a, from as u64, &bytes[from..to]);
    let partly = |received| Received {
        received,
        done: false,
    };
    assert_eq!(send(1000, 2000).unwrap(), partly(0)); // too early
    assert_eq!(send(0, 1000).unwrap(), partly(1000));
    assert_eq!(send(0, 1000).unwrap(), partly(1000)); // again
    assert_eq!(send(500, 1500).unwrap(), partly(1000)); // overlapping
    assert_eq!(send(3000, 4000).unwrap(), partly(1000)); // too late
    assert_eq!(send(0, 0).unwrap(), partly(1000)); // only asks
    assert!(said(arrived(data, TASK, only)).contains("didn't finish uploading"));
    assert_eq!(send(1000, 4000).unwrap().received, 4000);
    let done = Received {
        received: 4000,
        done: true,
    };
    assert_eq!(send(1000, 4000).unwrap(), done);
    assert_eq!(send(0, 0).unwrap(), done);
    arrived(data, TASK, only).unwrap();
    assert_eq!(fs::read(upload(data).join(&a.file)).unwrap(), bytes);
    let mode = |path: PathBuf| fs::metadata(path).unwrap().mode() & 0o777;
    assert_eq!(mode(upload(data)), 0o700);
    assert_eq!(mode(upload(data).join(&a.file)), 0o600);
    assert!(!upload(data).join("1-numbers.bin.part").exists());
    // The same name for something else is refused, and changes nothing.
    let other = attachment("1-numbers.bin", Kind::File, b"other");
    assert!(put(data, TASK, &other, 0, b"other").is_err());
    arrived(data, TASK, only).unwrap();
}

#[test]
fn a_file_whose_last_rename_a_stop_prevented_is_finished_by_the_next_piece() {
    let folder = tempfile::tempdir().unwrap();
    let data = folder.path();
    let a = attachment("1-a", Kind::File, b"whole");
    put(data, TASK, &a, 0, b"who").unwrap();
    fs::write(upload(data).join("1-a.part"), b"whole").unwrap();
    assert!(put(data, TASK, &a, 3, b"le").unwrap().done);
    arrived(data, TASK, &[a]).unwrap();
}

#[test]
fn a_damaged_file_and_a_false_image_leave_nothing_and_can_be_sent_again() {
    let folder = tempfile::tempdir().unwrap();
    let data = folder.path();
    let a = attachment("1-a.txt", Kind::File, b"right");
    assert!(said(put(data, TASK, &a, 0, b"wrong")).contains("didn't arrive as it was sent"));
    assert_eq!(fs::read_dir(upload(data)).unwrap().count(), 1); // the manifest
    assert!(put(data, TASK, &a, 0, b"right").unwrap().done);
    let text = attachment("2-a.png", Kind::Image, b"not a picture");
    assert!(said(put(data, TASK, &text, 0, b"not a picture")).contains("isn't a PNG"));
    let picture = attachment("2-a.png", Kind::Image, PNG);
    assert!(put(data, TASK, &picture, 0, PNG).unwrap().done);
    for start in [
        &b"\xff\xd8\xff\xe0"[..],
        b"GIF87a",
        b"GIF89a",
        b"RIFF\x01\x02\x03\x04WEBPVP8 ",
    ] {
        assert!(is_image(start));
    }
    for start in [&b""[..], b"RIFF\x01\x02\x03\x04WAVE", b"%PDF-1.7", b"BM"] {
        assert!(!is_image(start));
    }
}

#[test]
fn a_limit_is_refused_before_anything_is_written() {
    let folder = tempfile::tempdir().unwrap();
    let data = folder.path();
    assert!(put(data, TASK, &of_size(1, FILE_LIMIT + 1), 0, b"x").is_err());
    let a = attachment("1-a", Kind::File, b"abc");
    assert!(put(data, TASK, &a, 0, b"abcd").is_err());
    assert!(put(data, TASK, &a, u64::MAX, b"abc").is_err());
    let piece = vec![0; PIECE_LIMIT + 1];
    assert!(put(data, TASK, &of_size(1, FILE_LIMIT), 0, &piece).is_err());
    assert!(put(data, "../elsewhere", &a, 0, b"abc").is_err());
    assert!(!uploads(data).exists());
    for number in [1, 2] {
        put(data, TASK, &of_size(number, FILE_LIMIT), 0, b"x").unwrap();
    }
    let third = put(data, TASK, &of_size(3, FILE_LIMIT), 0, b"x");
    assert!(said(third).contains("50 MB together"));
    assert!(!upload(data).join("3-big.bin.part").exists());
}

#[test]
fn an_empty_file_arrives() {
    let folder = tempfile::tempdir().unwrap();
    let a = attachment("1-empty", Kind::File, b"");
    assert!(put(folder.path(), TASK, &a, 0, b"").unwrap().done);
    arrived(folder.path(), TASK, &[a]).unwrap();
}

#[test]
fn a_link_is_never_followed() {
    let folder = tempfile::tempdir().unwrap();
    let data = folder.path();
    let outside = data.join("outside");
    fs::write(&outside, b"mine").unwrap();
    let a = attachment("1-a", Kind::File, b"abcdef");
    put(data, TASK, &a, 0, b"abc").unwrap();
    let part = upload(data).join("1-a.part");
    fs::remove_file(&part).unwrap();
    std::os::unix::fs::symlink(&outside, &part).unwrap();
    assert!(put(data, TASK, &a, 4, b"ef").is_err());
    assert_eq!(fs::read(&outside).unwrap(), b"mine");
    let elsewhere = tempfile::tempdir().unwrap();
    let other = crate::ids::Uuid::new_v4().to_string();
    std::os::unix::fs::symlink(elsewhere.path(), uploads(data).join(&other)).unwrap();
    assert!(put(data, &other, &a, 0, b"abc").is_err());
    assert_eq!(fs::read_dir(elsewhere.path()).unwrap().count(), 0);
}

#[test]
fn a_task_gets_what_it_lists_once() {
    let fixture = tempfile::tempdir().unwrap();
    let data = fixture.path();
    let a = attachment("1-a.png", Kind::Image, PNG);
    let left_out = attachment("2-b", Kind::File, b"bb");
    put(data, TASK, &a, 0, PNG).unwrap();
    put(data, TASK, &left_out, 0, b"b").unwrap();
    let list = [a.clone()];
    adopt(data, TASK, &list).unwrap();
    adopt(data, TASK, &list).unwrap();
    let folder = folder(&crate::task_temp::prepare(data, TASK).unwrap());
    assert_eq!(fs::read_dir(&folder).unwrap().count(), 1);
    assert_eq!(fs::read(folder.join("1-a.png")).unwrap(), PNG);
    assert!(!upload(data).exists());
    assert!(said(adopt(data, TASK, &[a, left_out])).contains("is missing"));
    // A task without attachments makes no folder.
    let other = crate::ids::Uuid::new_v4().to_string();
    adopt(data, &other, &[]).unwrap();
    assert!(!data.join("task-temp").join(other).exists());
}

#[test]
fn the_sweep_delivers_keeps_and_removes() {
    let fixture = tempfile::tempdir().unwrap();
    let data = fixture.path();
    let a = attachment("1-a", Kind::File, b"abc");
    let [task, waiting, gone, fresh] = std::array::from_fn(|_| {
        let id = crate::ids::Uuid::new_v4().to_string();
        put(data, &id, &a, 0, b"abc").unwrap();
        id
    });
    let owner = |id: &str| match id {
        id if id == task => Owner::Task(vec![a.clone()]),
        id if id == waiting => Owner::Waiting,
        id if id == gone => Owner::Gone,
        _ => Owner::Nobody,
    };
    let there = |id: &str| uploads(data).join(id).exists();
    sweep(data, SystemTime::now(), owner);
    let kept = data.join("task-temp").join(&task).join("attachments/1-a");
    assert_eq!(fs::read(kept).unwrap(), b"abc");
    assert!(!there(&task) && there(&waiting) && !there(&gone) && there(&fresh));
    let hours = |n: u64| SystemTime::now() + Duration::from_secs(n * 60 * 60);
    sweep(data, hours(23), owner);
    assert!(there(&waiting) && there(&fresh));
    sweep(data, hours(25), owner);
    assert!(there(&waiting) && !there(&fresh));
}
