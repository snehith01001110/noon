//! The C API as the iPhone app uses it: blocking calls from plain threads,
//! against a Mac endpoint and a relay on this machine. Nothing here touches
//! the internet.

mod common;

use std::{
    ffi::{CStr, CString},
    time::{Duration, Instant},
};

use noon_link::{ffi::*, LinkConfig};

struct Fixture {
    rt: tokio::runtime::Runtime,
    relay: CString,
    root: Vec<u8>,
    mac_id: CString,
    _server: iroh_relay::server::Server,
    _mac: iroh::Endpoint,
}

fn fixture(relay_only: bool) -> Fixture {
    let rt = tokio::runtime::Runtime::new().unwrap();
    let (url, root, server, mac) = rt.block_on(async {
        let (url, root, server) = common::local_relay().await.unwrap();
        let config = LinkConfig {
            relay: Some(url.clone().into()),
            relay_only,
            relay_roots_der: vec![root.clone()],
        };
        let mac = common::echo_mac(&config).await.unwrap();
        (url, root, server, mac)
    });
    Fixture {
        relay: CString::new(url.to_string()).unwrap(),
        root,
        mac_id: CString::new(mac.id().to_string()).unwrap(),
        rt,
        _server: server,
        _mac: mac,
    }
}

fn last_error() -> String {
    unsafe { CStr::from_ptr(noon_link_last_error()) }
        .to_string_lossy()
        .into_owned()
}

fn bind(f: &Fixture, flags: u32) -> *mut NoonLink {
    let key: [u8; 32] = rand::random();
    let link = unsafe {
        noon_link_bind(
            key.as_ptr(),
            f.relay.as_ptr(),
            f.root.as_ptr(),
            f.root.len(),
            flags,
        )
    };
    assert!(!link.is_null(), "bind: {}", last_error());
    link
}

fn connect(f: &Fixture, link: *mut NoonLink) -> *const NoonLinkConn {
    let none = CString::new("").unwrap();
    let conn = unsafe {
        noon_link_connect(
            link,
            f.mac_id.as_ptr(),
            f.relay.as_ptr(),
            none.as_ptr(),
            10_000,
        )
    };
    assert!(!conn.is_null(), "connect: {}", last_error());
    conn
}

fn echo(conn: *const NoonLinkConn, data: &[u8]) -> Vec<u8> {
    assert_eq!(
        unsafe { noon_link_write(conn, data.as_ptr(), data.len()) },
        data.len() as isize
    );
    let mut got = Vec::new();
    let mut buf = [0u8; 64];
    while got.len() < data.len() {
        let n = unsafe { noon_link_read(conn, buf.as_mut_ptr(), buf.len()) };
        assert!(n > 0, "read: {}", last_error());
        got.extend_from_slice(&buf[..n as usize]);
    }
    got
}

#[test]
fn a_phone_reaches_the_mac_by_key_through_the_relay() {
    let f = fixture(false);
    let link = bind(&f, 0);
    let conn = connect(&f, link);
    assert_eq!(echo(conn, b"hello, mac"), b"hello, mac");
    let route = unsafe { noon_link_route(conn) };
    assert!(route == 1 || route == 2, "route {route}");
    unsafe {
        noon_link_conn_free(conn);
        noon_link_free(link);
    }
    drop(f.rt);
}

#[test]
fn relay_only_traffic_takes_the_relay() {
    let f = fixture(true);
    let link = bind(&f, NOON_LINK_RELAY_ONLY);
    let conn = connect(&f, link);
    assert_eq!(echo(conn, b"x"), b"x");
    assert_eq!(unsafe { noon_link_route(conn) }, 1);
    unsafe {
        noon_link_conn_free(conn);
        noon_link_free(link);
    }
}

#[test]
fn shutdown_from_another_thread_ends_a_blocked_read() {
    struct Handle(*const NoonLinkConn);
    unsafe impl Send for Handle {}

    let f = fixture(false);
    let link = bind(&f, 0);
    let conn = connect(&f, link);
    let reader = {
        let handle = Handle(conn);
        std::thread::spawn(move || {
            let handle = handle;
            let mut buf = [0u8; 16];
            let started = Instant::now();
            // The Mac echoes only what it gets, so this blocks until shutdown.
            let n = unsafe { noon_link_read(handle.0, buf.as_mut_ptr(), buf.len()) };
            (n, started.elapsed())
        })
    };
    std::thread::sleep(Duration::from_millis(300));
    unsafe { noon_link_conn_shutdown(conn) };
    let (n, waited) = reader.join().unwrap();
    assert_eq!(n, -1);
    assert!(waited < Duration::from_secs(3), "{waited:?}");
    // After shutdown, calls fail with words instead of blocking.
    let byte = 1u8;
    assert_eq!(unsafe { noon_link_write(conn, &byte, 1) }, -1);
    assert!(last_error().contains("closed"), "{}", last_error());
    unsafe {
        noon_link_conn_free(conn);
        noon_link_free(link);
    }
}

#[test]
fn a_mac_that_isnt_there_times_out_in_time() {
    let f = fixture(false);
    let link = bind(&f, 0);
    let stranger: [u8; 32] = rand::random();
    let mut id = [0i8; 80];
    assert!(unsafe { noon_link_public_id(stranger.as_ptr(), id.as_mut_ptr(), id.len()) } > 0);
    let none = CString::new("").unwrap();
    let started = Instant::now();
    let conn =
        unsafe { noon_link_connect(link, id.as_ptr(), f.relay.as_ptr(), none.as_ptr(), 1_500) };
    assert!(conn.is_null());
    assert!(
        started.elapsed() < Duration::from_secs(4),
        "{:?}",
        started.elapsed()
    );
    assert!(
        last_error().contains("timed out") || last_error().contains("reach"),
        "{}",
        last_error()
    );
    // The relay answered; it's the Mac that isn't there (PH12).
    assert_eq!(unsafe { noon_link_relay_connected(link, 5_000) }, 1);
    unsafe { noon_link_free(link) };
}

/// PH20: a dial begun on a network that's gone is given up at once.
#[test]
fn a_dial_is_given_up_from_another_thread() {
    let f = fixture(true);
    let phone = bind(&f, NOON_LINK_RELAY_ONLY);
    let nobody = CString::new(iroh::SecretKey::generate().public().to_string()).unwrap();
    let relay = CString::new(f.relay.clone()).unwrap();
    let address = phone as usize;
    let canceller = std::thread::spawn(move || {
        std::thread::sleep(Duration::from_millis(300));
        unsafe { noon_link_cancel(address as *const NoonLink) };
    });
    let start = Instant::now();
    let conn = unsafe {
        noon_link_connect(
            phone,
            nobody.as_ptr(),
            relay.as_ptr(),
            std::ptr::null(),
            20_000,
        )
    };
    assert!(conn.is_null());
    assert_eq!(last_error(), "given up");
    assert!(start.elapsed() < Duration::from_secs(3));
    canceller.join().unwrap();
    unsafe { noon_link_free(phone) };
}

#[test]
fn a_relay_that_isnt_there_reads_as_not_connected() {
    // A port nothing listens on: the endpoint never reaches its relay.
    let port = std::net::TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap()
        .port();
    let relay = CString::new(format!("https://127.0.0.1:{port}")).unwrap();
    let key: [u8; 32] = rand::random();
    let link = unsafe { noon_link_bind(key.as_ptr(), relay.as_ptr(), std::ptr::null(), 0, 0) };
    assert!(!link.is_null(), "bind: {}", last_error());
    let mac: [u8; 32] = rand::random();
    let mut id = [0i8; 80];
    assert!(unsafe { noon_link_public_id(mac.as_ptr(), id.as_mut_ptr(), id.len()) } > 0);
    let none = CString::new("").unwrap();
    let conn =
        unsafe { noon_link_connect(link, id.as_ptr(), relay.as_ptr(), none.as_ptr(), 1_500) };
    assert!(conn.is_null());
    assert_eq!(unsafe { noon_link_relay_connected(link, 2_000) }, 0);
    assert_eq!(
        unsafe { noon_link_relay_connected(std::ptr::null(), 0) },
        -1
    );
    unsafe { noon_link_free(link) };
}

#[test]
fn bad_input_fails_with_words() {
    let key: [u8; 32] = rand::random();
    let mut small = [0i8; 8];
    assert_eq!(
        unsafe { noon_link_public_id(key.as_ptr(), small.as_mut_ptr(), small.len()) },
        -1
    );
    assert!(last_error().contains("too small"));

    let mut id = [0i8; 80];
    let len = unsafe { noon_link_public_id(key.as_ptr(), id.as_mut_ptr(), id.len()) };
    assert_eq!(len, 64, "an ID is 64 hex digits");

    let bad_relay = CString::new("not a url").unwrap();
    let link = unsafe { noon_link_bind(key.as_ptr(), bad_relay.as_ptr(), std::ptr::null(), 0, 0) };
    assert!(link.is_null());
    assert!(last_error().contains("relay"), "{}", last_error());

    let f = fixture(false);
    let link = bind(&f, 0);
    let bad_id = CString::new("mac").unwrap();
    let conn = unsafe {
        noon_link_connect(
            link,
            bad_id.as_ptr(),
            f.relay.as_ptr(),
            std::ptr::null(),
            1_000,
        )
    };
    assert!(conn.is_null());
    assert!(last_error().contains("not a Noon key"), "{}", last_error());
    unsafe { noon_link_free(link) };
}
