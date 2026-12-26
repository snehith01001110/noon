//! Highlighting in a process of its own (`atlas-runtime highlight`, ED6). A file's
//! text is anyone's: some makes a grammar's scanner abort, overflow the parser's stack
//! (JavaScript's `{a:` 120 KB deep) or run for minutes between two looks at the clock.
//! In the runtime that would end every task; here the worker dies or is killed and the
//! text stays plain.
//!
//! A worker answers one request after another over its pipes and keeps the compiled
//! queries. It ends when its input closes (the runtime went, however it went), after
//! `IDLE`, and by itself soon after a request's deadline, so it never outlives its use.
use crate::highlight::{self, Class, Highlights, Language, SPAN_BYTES, SPAN_LIMIT, TEXT_LIMIT};
use anyhow::{bail, Context, Result};
use std::{
    io::{self, Read, Write},
    os::{
        fd::AsRawFd,
        unix::process::{CommandExt, ExitStatusExt},
    },
    process::{Child, ChildStdin, ChildStdout, Command, Stdio},
    sync::Mutex,
    time::{Duration, Instant},
};

/// From asking to the whole answer, a new worker's start and its first query included;
/// parsing itself gives up after 2 s.
const DEADLINE: Duration = Duration::from_secs(4);
/// A worker nobody asks ends.
const IDLE: Duration = Duration::from_secs(120);
/// How often a waiting request looks whether the runtime is shutting down.
const LOOK: Duration = Duration::from_millis(25);
/// Workers kept between requests: the inspection slots.
const KEPT: usize = 2;
/// The parser's recursion on deep text; reserved, not used, by ordinary text.
const STACK: usize = 512 * 1024 * 1024;
/// A worker some text made larger than this ends once it has answered.
const MEMORY: u64 = 256 * 1024 * 1024;
/// The first byte of a request and of an answer. An update can replace the program
/// under a running runtime: a worker that speaks otherwise colours nothing.
const FORMAT: u8 = 1;
/// Format, truncated, number of spans.
const ANSWER_HEAD: usize = 6;

static WAITING: Mutex<Vec<Worker>> = Mutex::new(Vec::new());

/// `text`'s spans; none (truncated) when it can't be highlighted in time or at all.
pub fn highlight(language: Language, text: &[u8]) -> Highlights {
    if text.len() > TEXT_LIMIT {
        return Highlights::incomplete();
    }
    // Unit tests run in Cargo's program, which is no worker: scripts/test_files.py has them.
    if cfg!(test) {
        return highlight::highlight(language, text).unwrap_or_else(|_| Highlights::incomplete());
    }
    ask(language.name(), text, DEADLINE).unwrap_or_else(|error| {
        // Never what the text holds.
        diag!("highlight: {} left plain: {error:#}", language.name());
        Highlights::incomplete()
    })
}

fn ask(language: &str, text: &[u8], limit: Duration) -> Result<Highlights> {
    let deadline = Instant::now() + limit;
    let mut request = Vec::with_capacity(text.len() + language.len() + 6);
    request.push(FORMAT);
    request.push(language.len() as u8);
    request.extend_from_slice(language.as_bytes());
    request.extend_from_slice(&(text.len() as u32).to_le_bytes());
    request.extend_from_slice(text);
    if let Some(mut worker) = waiting() {
        match worker.exchange(&request, deadline) {
            Ok(found) => {
                worker.keep();
                return Ok(found);
            }
            // It ended by itself just now, idle: this text isn't to blame.
            Err(_) if worker.ended_well() => {}
            Err(error) => return Err(error),
        }
    }
    let mut worker = Worker::start()?;
    let found = worker.exchange(&request, deadline)?;
    worker.keep();
    Ok(found)
}

/// A worker that still runs, those that ended meanwhile reaped.
fn waiting() -> Option<Worker> {
    loop {
        let next = WAITING.lock().unwrap_or_else(|p| p.into_inner()).pop();
        let mut worker = next?;
        if matches!(worker.child.try_wait(), Ok(None)) {
            return Some(worker);
        }
    }
}

struct Worker {
    child: Child,
    input: ChildStdin,
    output: ChildStdout,
}

impl Worker {
    fn start() -> Result<Self> {
        crate::inspection::check_cancelled()?;
        let mut command = Command::new(std::env::current_exe()?);
        command
            .arg("highlight")
            // Never a workspace: a program working in one keeps it from being removed.
            .current_dir("/")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .process_group(0);
        let mut child = crate::descriptors::spawn(&mut command).context("start the highlighter")?;
        let input = child.stdin.take().context("the highlighter's input")?;
        let output = child.stdout.take().context("the highlighter's output")?;
        let worker = Self {
            child,
            input,
            output,
        };
        for fd in [worker.input.as_raw_fd(), worker.output.as_raw_fd()] {
            let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
            if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0
            {
                return Err(io::Error::last_os_error()).context("the highlighter's pipes");
            }
        }
        Ok(worker)
    }

    fn exchange(&mut self, request: &[u8], deadline: Instant) -> Result<Highlights> {
        let mut sent = 0;
        while sent < request.len() {
            match self.input.write(&request[sent..]) {
                Ok(0) => bail!("the highlighter closed its input"),
                Ok(n) => sent += n,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    wait(self.input.as_raw_fd(), libc::POLLOUT, deadline)?
                }
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) => return Err(e).context("the highlighter's input"),
            }
        }
        let head = self.read(ANSWER_HEAD, deadline)?;
        let count = u32::from_le_bytes([head[2], head[3], head[4], head[5]]) as usize;
        if head[0] != FORMAT || count > SPAN_LIMIT {
            bail!("the highlighter speaks another format");
        }
        let packed = self.read(count * SPAN_BYTES, deadline)?;
        let mut found = Highlights {
            spans: Vec::with_capacity(count),
            truncated: head[1] != 0,
        };
        for span in packed.chunks_exact(SPAN_BYTES) {
            let at = |i: usize| {
                u32::from_le_bytes([span[i], span[i + 1], span[i + 2], span[i + 3]]) as usize
            };
            let class = Class::from_code(span[8]).context("a class nobody knows")?;
            found.spans.push((at(0), at(4), class));
        }
        Ok(found)
    }

    fn read(&mut self, length: usize, deadline: Instant) -> Result<Vec<u8>> {
        let mut bytes = vec![0; length];
        let mut got = 0;
        while got < length {
            match self.output.read(&mut bytes[got..]) {
                Ok(0) => bail!("the highlighter ended"),
                Ok(n) => got += n,
                Err(e) if e.kind() == io::ErrorKind::WouldBlock => {
                    wait(self.output.as_raw_fd(), libc::POLLIN, deadline)?
                }
                Err(e) if e.kind() == io::ErrorKind::Interrupted => {}
                Err(e) => return Err(e).context("the highlighter's output"),
            }
        }
        Ok(bytes)
    }

    /// Whether it ended by itself without an error, given a moment to be reaped.
    fn ended_well(&mut self) -> bool {
        for _ in 0..20 {
            match self.child.try_wait() {
                Ok(Some(status)) => return status.signal().is_none() && status.success(),
                Ok(None) => std::thread::sleep(Duration::from_millis(1)),
                Err(_) => return false,
            }
        }
        false
    }

    fn keep(self) {
        let mut waiting = WAITING.lock().unwrap_or_else(|p| p.into_inner());
        if waiting.len() < KEPT {
            waiting.push(self);
        }
    }
}

impl Drop for Worker {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// Until `fd` is ready; an error at the deadline and when the runtime shuts down.
fn wait(fd: i32, events: i16, deadline: Instant) -> Result<()> {
    loop {
        crate::inspection::check_cancelled()?;
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            bail!("it took too long");
        }
        let mut poll = libc::pollfd {
            fd,
            events,
            revents: 0,
        };
        let ready = unsafe { libc::poll(&mut poll, 1, left.min(LOOK).as_millis().max(1) as i32) };
        if ready > 0 {
            return Ok(());
        }
    }
}

/// `atlas-runtime highlight`: the worker.
pub fn run() -> Result<()> {
    // A text that crashes the parser ends this process quietly: no crash report each time.
    unsafe {
        libc::signal(libc::SIGABRT, quit as *const () as usize);
    }
    std::thread::Builder::new()
        .stack_size(STACK)
        .spawn(serve)
        .or_else(|_| std::thread::Builder::new().spawn(serve))?
        .join()
        .map_err(|_| anyhow::anyhow!("the highlighter panicked"))?
}

extern "C" fn quit(_: i32) {
    unsafe { libc::_exit(70) }
}

fn serve() -> Result<()> {
    let (mut input, mut output) = (io::stdin().lock(), io::stdout().lock());
    loop {
        let mut poll = libc::pollfd {
            fd: 0,
            events: libc::POLLIN,
            revents: 0,
        };
        if unsafe { libc::poll(&mut poll, 1, IDLE.as_millis() as i32) } == 0 {
            return Ok(());
        }
        let mut head = [0; 2];
        match input.read_exact(&mut head) {
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(()),
            other => other?,
        }
        if head[0] != FORMAT {
            bail!("another format");
        }
        let mut name = vec![0; head[1] as usize];
        input.read_exact(&mut name)?;
        let mut length = [0; 4];
        input.read_exact(&mut length)?;
        let length = u32::from_le_bytes(length) as usize;
        if length > TEXT_LIMIT {
            bail!("too long");
        }
        let mut text = vec![0; length];
        input.read_exact(&mut text)?;
        // Ends this process though the parser never looks at the clock, and though the
        // runtime that would have killed it is gone.
        unsafe { libc::alarm(DEADLINE.as_secs() as u32 + 1) };
        let found = std::str::from_utf8(&name)
            .ok()
            .and_then(Language::from_name)
            .and_then(|language| highlight::highlight(language, &text).ok())
            .unwrap_or_else(Highlights::incomplete);
        let mut answer = Vec::with_capacity(ANSWER_HEAD + found.spans.len() * SPAN_BYTES);
        answer.extend_from_slice(&[FORMAT, found.truncated as u8]);
        answer.extend_from_slice(&(found.spans.len() as u32).to_le_bytes());
        found.pack(&mut answer);
        output.write_all(&answer)?;
        output.flush()?;
        unsafe { libc::alarm(0) };
        if peak_memory() > MEMORY {
            return Ok(());
        }
    }
}

/// The most memory this process has held, in bytes.
fn peak_memory() -> u64 {
    let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
    if unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) } != 0 {
        return 0;
    }
    // macOS counts bytes, Linux KiB.
    usage.ru_maxrss as u64 * if cfg!(target_os = "macos") { 1 } else { 1024 }
}
