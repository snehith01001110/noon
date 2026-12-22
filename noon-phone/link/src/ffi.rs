//! The C API the iPhone app calls (`include/noon_link.h`).
//!
//! Every call blocks its calling thread, so the app makes them off the main
//! thread. A call that fails returns NULL or -1, and
//! `noon_link_last_error` then describes the failure on that thread. Panics
//! never cross into Swift: each call catches them and reports an error.
//!
//! Lifetimes: `noon_link_conn_shutdown` may be called from any thread at any
//! time, and it ends a blocked read or write. `noon_link_conn_free` and
//! `noon_link_free` come last, once no other call on that handle is running.

use std::{
    cell::{Cell, RefCell},
    ffi::{c_char, CStr, CString},
    net::SocketAddr,
    panic::{catch_unwind, AssertUnwindSafe},
    sync::{Arc, OnceLock},
    time::Duration,
};

use anyhow::{anyhow, Result};
use iroh::{endpoint::Connection, Endpoint, SecretKey};
use tokio::sync::{watch, Mutex};

use crate::{bind, dial, mac_address, parse_id, route, LinkConfig, Refused, Relay};

/// Traffic goes only through the relay (measurement and tests).
pub const NOON_LINK_RELAY_ONLY: u32 = 1;

fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("noon-link")
            .enable_all()
            .build()
            .expect("the link's runtime starts")
    })
}

thread_local! {
    static LAST_ERROR: RefCell<CString> = RefCell::new(CString::default());
    static LAST_REFUSAL: Cell<i32> = const { Cell::new(0) };
}

fn set_error(message: String) {
    let text = CString::new(message.replace('\0', " ")).unwrap_or_default();
    LAST_ERROR.with(|cell| *cell.borrow_mut() = text);
}

/// Runs `body`, turning an error or a panic into `failed` and a last error.
fn guard<T>(failed: T, body: impl FnOnce() -> Result<T>) -> T {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(Ok(value)) => value,
        Ok(Err(error)) => {
            let refused = error.downcast_ref::<Refused>().map_or(0, |r| r.code);
            LAST_REFUSAL.with(|cell| cell.set(refused));
            set_error(format!("{error:#}"));
            failed
        }
        Err(_) => {
            LAST_REFUSAL.with(|cell| cell.set(0));
            set_error("the link failed unexpectedly".into());
            failed
        }
    }
}

unsafe fn text<'a>(ptr: *const c_char) -> Result<Option<&'a str>> {
    if ptr.is_null() {
        return Ok(None);
    }
    let text = CStr::from_ptr(ptr)
        .to_str()
        .map_err(|_| anyhow!("text isn't UTF-8"))?;
    Ok((!text.is_empty()).then_some(text))
}

unsafe fn secret(ptr: *const u8) -> Result<[u8; 32]> {
    if ptr.is_null() {
        return Err(anyhow!("no key"));
    }
    let mut key = [0u8; 32];
    key.copy_from_slice(std::slice::from_raw_parts(ptr, 32));
    Ok(key)
}

fn relay(text: Option<&str>) -> Result<Option<Relay>> {
    text.map(|t| t.parse::<Relay>()).transpose()
}

/// An endpoint: the phone's identity on the network.
pub struct NoonLink {
    endpoint: Endpoint,
    /// PH20: true once whoever is dialling no longer wants to.
    cancelled: watch::Sender<bool>,
}

/// One connection to the Mac and the stream the phone protocol runs on.
pub struct NoonLinkConn {
    conn: Connection,
    send: Mutex<iroh::endpoint::SendStream>,
    recv: Mutex<iroh::endpoint::RecvStream>,
    stop: watch::Sender<bool>,
}

/// The last error on this thread, or "". Valid until the next call on this
/// thread.
#[no_mangle]
pub extern "C" fn noon_link_last_error() -> *const c_char {
    LAST_ERROR.with(|cell| cell.borrow().as_ptr())
}

/// PH17: the code the Mac turned this phone away with, when that is why the
/// last call on this thread that failed did (`noon_link_connect`; its words are
/// the last error); else 0.
#[no_mangle]
pub extern "C" fn noon_link_last_refusal() -> i32 {
    LAST_REFUSAL.with(|cell| cell.get())
}

/// Writes the public ID of a 32-byte secret key into `out` (NUL-terminated).
/// Returns the ID's length, or -1.
///
/// # Safety
/// `secret_key` points to 32 bytes; `out` to `out_len` writable bytes.
#[no_mangle]
pub unsafe extern "C" fn noon_link_public_id(
    secret_key: *const u8,
    out: *mut c_char,
    out_len: usize,
) -> isize {
    guard(-1, || {
        let id = SecretKey::from_bytes(&secret(secret_key)?)
            .public()
            .to_string();
        if out.is_null() || out_len <= id.len() {
            return Err(anyhow!("the buffer is too small"));
        }
        std::ptr::copy_nonoverlapping(id.as_ptr(), out as *mut u8, id.len());
        *out.add(id.len()) = 0;
        Ok(id.len() as isize)
    })
}

/// Starts the phone's endpoint with its secret key and the Mac's relay.
/// `relay_root_der` (optional) is the only root certificate trusted for the
/// relay's TLS (tests against a local relay). Returns NULL on failure.
///
/// # Safety
/// `secret_key` points to 32 bytes; `relay_url` is NULL or a C string;
/// `relay_root_der` is NULL or points to `relay_root_der_len` bytes.
#[no_mangle]
pub unsafe extern "C" fn noon_link_bind(
    secret_key: *const u8,
    relay_url: *const c_char,
    relay_root_der: *const u8,
    relay_root_der_len: usize,
    flags: u32,
) -> *mut NoonLink {
    guard(std::ptr::null_mut(), || {
        let key = secret(secret_key)?;
        let mut config = LinkConfig {
            relay: relay(text(relay_url)?)?,
            relay_only: flags & NOON_LINK_RELAY_ONLY != 0,
            relay_roots_der: Vec::new(),
        };
        if !relay_root_der.is_null() && relay_root_der_len > 0 {
            config
                .relay_roots_der
                .push(std::slice::from_raw_parts(relay_root_der, relay_root_der_len).to_vec());
        }
        let endpoint = runtime().block_on(bind(key, &config, false))?;
        let (cancelled, _) = watch::channel(false);
        Ok(Box::into_raw(Box::new(NoonLink {
            endpoint,
            cancelled,
        })))
    })
}

/// Closes the endpoint and frees it.
///
/// # Safety
/// `link` came from `noon_link_bind` and no other call on it is running.
#[no_mangle]
pub unsafe extern "C" fn noon_link_free(link: *mut NoonLink) {
    if link.is_null() {
        return;
    }
    let link = Box::from_raw(link);
    guard((), || {
        runtime().block_on(async {
            let _ = tokio::time::timeout(Duration::from_secs(2), link.endpoint.close()).await;
        });
        Ok(())
    });
}

/// PH20: ends a `noon_link_connect` running on another thread (or the next
/// one) at once, with an error: the phone's network changed under it.
///
/// # Safety
/// `link` came from `noon_link_bind` and isn't freed, nor being freed.
#[no_mangle]
pub unsafe extern "C" fn noon_link_cancel(link: *const NoonLink) {
    if let Some(link) = link.as_ref() {
        link.cancelled.send_replace(true);
    }
}

/// 1 once the endpoint is connected to its relay (waiting up to `wait_ms`:
/// iroh settles its home relay a moment after binding), 0 when it isn't by
/// then or it has none, -1 on error. PH12: after a failed connect, the relay
/// unreachable is told apart from the Mac not answering.
///
/// # Safety
/// `link` came from `noon_link_bind` and isn't freed.
#[no_mangle]
pub unsafe extern "C" fn noon_link_relay_connected(link: *const NoonLink, wait_ms: u32) -> i32 {
    guard(-1, || {
        let link = link.as_ref().ok_or_else(|| anyhow!("no link"))?;
        let wait = Duration::from_millis(wait_ms as u64);
        let online =
            runtime().block_on(async { tokio::time::timeout(wait, link.endpoint.online()).await });
        Ok(online.is_ok() as i32)
    })
}

/// Dials the Mac by its ID, through `relay_url` and any of `addrs`
/// (comma-separated `host:port` hints), and opens the protocol's stream.
/// Returns NULL on failure or after `timeout_ms`.
///
/// # Safety
/// `link` came from `noon_link_bind`; the strings are NULL or C strings.
#[no_mangle]
pub unsafe extern "C" fn noon_link_connect(
    link: *const NoonLink,
    mac_id: *const c_char,
    relay_url: *const c_char,
    addrs: *const c_char,
    timeout_ms: u32,
) -> *const NoonLinkConn {
    guard(std::ptr::null(), || {
        let link = link.as_ref().ok_or_else(|| anyhow!("no link"))?;
        let id = parse_id(text(mac_id)?.ok_or_else(|| anyhow!("no Mac ID"))?)?;
        let hints: Vec<SocketAddr> = text(addrs)?
            .unwrap_or("")
            .split(',')
            .filter_map(|a| a.trim().parse().ok())
            .collect();
        let target = mac_address(id, relay(text(relay_url)?)?.map(|r| r.url), &hints);
        let timeout = Duration::from_millis(timeout_ms.max(1) as u64);
        let mut cancelled = link.cancelled.subscribe();
        let (conn, send, recv) = runtime().block_on(async {
            tokio::select! {
                dialled = dial(&link.endpoint, target, timeout) => dialled,
                _ = cancelled.wait_for(|c| *c) => Err(anyhow!("given up")),
            }
        })?;
        let (stop, _) = watch::channel(false);
        Ok(Arc::into_raw(Arc::new(NoonLinkConn {
            conn,
            send: Mutex::new(send),
            recv: Mutex::new(recv),
            stop,
        })))
    })
}

/// Borrows a connection handle for one call.
unsafe fn borrow(conn: *const NoonLinkConn) -> Result<Arc<NoonLinkConn>> {
    if conn.is_null() {
        return Err(anyhow!("no connection"));
    }
    Arc::increment_strong_count(conn);
    Ok(Arc::from_raw(conn))
}

/// Reads up to `len` bytes. Returns the count, 0 when the Mac ended the
/// stream, or -1 on an error or after `noon_link_conn_shutdown`.
///
/// # Safety
/// `conn` came from `noon_link_connect` and isn't freed; `buf` has `len`
/// writable bytes.
#[no_mangle]
pub unsafe extern "C" fn noon_link_read(
    conn: *const NoonLinkConn,
    buf: *mut u8,
    len: usize,
) -> isize {
    guard(-1, || {
        let conn = borrow(conn)?;
        let out = std::slice::from_raw_parts_mut(buf, len);
        let mut stop = conn.stop.subscribe();
        runtime().block_on(async {
            if *stop.borrow() {
                return Err(anyhow!("the link was closed"));
            }
            let mut recv = conn.recv.lock().await;
            tokio::select! {
                read = recv.read(out) => match read {
                    Ok(Some(n)) => Ok(n as isize),
                    Ok(None) => Ok(0),
                    Err(e) => Err(anyhow::Error::new(e).context("the link dropped")),
                },
                _ = stop.changed() => Err(anyhow!("the link was closed")),
            }
        })
    })
}

/// Writes all `len` bytes. Returns `len`, or -1.
///
/// # Safety
/// As for `noon_link_read`, with `buf` holding `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn noon_link_write(
    conn: *const NoonLinkConn,
    buf: *const u8,
    len: usize,
) -> isize {
    guard(-1, || {
        let conn = borrow(conn)?;
        let data = std::slice::from_raw_parts(buf, len);
        let mut stop = conn.stop.subscribe();
        runtime().block_on(async {
            if *stop.borrow() {
                return Err(anyhow!("the link was closed"));
            }
            let mut send = conn.send.lock().await;
            tokio::select! {
                written = send.write_all(data) => written
                    .map(|_| len as isize)
                    .map_err(|e| anyhow::Error::new(e).context("the link dropped")),
                _ = stop.changed() => Err(anyhow!("the link was closed")),
            }
        })
    })
}

/// Why the Mac closed the connection (PH9): writes its words into `out`
/// (NUL-terminated, cut to fit at a character boundary) and returns its code
/// (PHONE.md, "The gateway": 1 not paired, 2 the code used or expired, 3 Noon
/// not ready, 4 removed), or 0 when the Mac hasn't closed it with a code.
///
/// # Safety
/// `conn` came from `noon_link_connect` and isn't freed; `out` has `out_len`
/// writable bytes.
#[no_mangle]
pub unsafe extern "C" fn noon_link_close_reason(
    conn: *const NoonLinkConn,
    out: *mut c_char,
    out_len: usize,
) -> i32 {
    guard(-1, || {
        let conn = borrow(conn)?;
        if out.is_null() || out_len == 0 {
            return Err(anyhow!("the buffer is too small"));
        }
        let (code, words) = match conn.conn.close_reason() {
            Some(iroh::endpoint::ConnectionError::ApplicationClosed(close)) => (
                i32::try_from(close.error_code.into_inner()).unwrap_or(i32::MAX),
                String::from_utf8_lossy(&close.reason).into_owned(),
            ),
            _ => (0, String::new()),
        };
        let mut end = words.len().min(out_len - 1);
        while !words.is_char_boundary(end) {
            end -= 1;
        }
        std::ptr::copy_nonoverlapping(words.as_ptr(), out as *mut u8, end);
        *out.add(end) = 0;
        Ok(code)
    })
}

/// 0 unknown, 1 through the relay, 2 direct.
///
/// # Safety
/// `conn` came from `noon_link_connect` and isn't freed.
#[no_mangle]
pub unsafe extern "C" fn noon_link_route(conn: *const NoonLinkConn) -> i32 {
    guard(0, || Ok(route(&borrow(conn)?.conn) as i32))
}

/// Ends the connection; a blocked read or write returns -1. Any thread.
///
/// # Safety
/// `conn` came from `noon_link_connect` and isn't freed.
#[no_mangle]
pub unsafe extern "C" fn noon_link_conn_shutdown(conn: *const NoonLinkConn) {
    guard((), || {
        let conn = borrow(conn)?;
        conn.stop.send_replace(true);
        conn.conn.close(0u8.into(), b"closed");
        Ok(())
    })
}

/// Frees a connection, closing it first if it's still open.
///
/// # Safety
/// `conn` came from `noon_link_connect` and no other call on it is running.
#[no_mangle]
pub unsafe extern "C" fn noon_link_conn_free(conn: *const NoonLinkConn) {
    if conn.is_null() {
        return;
    }
    noon_link_conn_shutdown(conn);
    drop(Arc::from_raw(conn));
}
