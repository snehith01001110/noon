//! The merge output collector as a separate process, the way the merge worker runs it.
//! Also makes Cargo build the runtime binary that the merge unit tests run as collector.
use std::{
    fs::File,
    io::Write,
    process::{Command, Stdio},
    time::{Duration, Instant},
};

#[test]
fn stopped_collector_keeps_every_byte_it_read() {
    let dir = tempfile::tempdir().unwrap();
    let log = dir.path().join("output.log");
    let mut collector = Command::new(env!("CARGO_BIN_EXE_atlas-runtime"))
        .arg("merge-output")
        .stdin(Stdio::piped())
        .stdout(File::create(&log).unwrap())
        .spawn()
        .unwrap();
    let mut input = collector.stdin.take().unwrap();
    input.write_all(b"diagnostic before cutoff\n").unwrap();
    let end = Instant::now() + Duration::from_secs(5);
    while std::fs::metadata(&log).unwrap().len() == 0 && Instant::now() < end {
        std::thread::sleep(Duration::from_millis(10));
    }
    // The pipe stays open, as when a background hook holds it; SIGKILL loses nothing.
    collector.kill().unwrap();
    collector.wait().unwrap();
    assert_eq!(
        std::fs::read_to_string(&log).unwrap(),
        "diagnostic before cutoff\n"
    );
    drop(input);
}
