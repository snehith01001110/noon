// NoonLink's C API: how Noon for iPhone reaches the Mac (src/ffi.rs has the
// details). Every call blocks its thread: call them off the main thread.
// A call that fails returns NULL or -1; noon_link_last_error() then says why.
#ifndef NOON_LINK_H
#define NOON_LINK_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct NoonLink NoonLink;
typedef struct NoonLinkConn NoonLinkConn;

// Traffic goes only through the relay (measurement and tests).
#define NOON_LINK_RELAY_ONLY 1u

// The last error on this thread, or "". Valid until the next call on it.
const char *noon_link_last_error(void);
// The code the Mac turned this phone away with (as noon_link_close_reason's),
// when that is why the last call that failed on this thread did
// (noon_link_connect); else 0.
int32_t noon_link_last_refusal(void);

// Writes the public ID of a 32-byte secret key into out (NUL-terminated).
// Returns its length, or -1.
ssize_t noon_link_public_id(const uint8_t *secret_key, char *out, size_t out_len);

// Starts the phone's endpoint. relay_root_der (optional) is the only root
// trusted for the relay's TLS (tests against a local relay).
NoonLink *noon_link_bind(const uint8_t *secret_key, const char *relay_url,
                         const uint8_t *relay_root_der, size_t relay_root_der_len,
                         uint32_t flags);
void noon_link_free(NoonLink *link);
// PH20: ends a noon_link_connect running on another thread (or the next one)
// at once, with an error. Not while the link is being freed.
void noon_link_cancel(const NoonLink *link);
// PH12: 1 once the endpoint is connected to its relay (waiting up to
// wait_ms for it), 0 when it isn't by then or it has none, -1 on error.
// After a failed connect it tells "the relay can't be reached" apart from
// "the Mac didn't answer".
int32_t noon_link_relay_connected(const NoonLink *link, uint32_t wait_ms);

// Dials the Mac by its ID through relay_url and any addrs (comma-separated
// host:port hints) and opens the protocol's stream.
const NoonLinkConn *noon_link_connect(const NoonLink *link, const char *mac_id,
                                      const char *relay_url, const char *addrs,
                                      uint32_t timeout_ms);

// > 0 bytes read, 0 when the Mac ended the stream, -1 on error or shutdown.
ssize_t noon_link_read(const NoonLinkConn *conn, uint8_t *buf, size_t len);
// len, or -1.
ssize_t noon_link_write(const NoonLinkConn *conn, const uint8_t *buf, size_t len);
// Why the Mac closed the connection: its words in out (NUL-terminated) and
// its code (1 not paired, 2 code used or expired, 3 Noon not ready, 4
// removed), or 0 when it hasn't closed it with a code. -1 on error.
int32_t noon_link_close_reason(const NoonLinkConn *conn, char *out, size_t out_len);
// 0 unknown, 1 through the relay, 2 direct.
int32_t noon_link_route(const NoonLinkConn *conn);
// Ends the connection from any thread; a blocked read or write returns -1.
void noon_link_conn_shutdown(const NoonLinkConn *conn);
// Last: once no other call on conn is running.
void noon_link_conn_free(const NoonLinkConn *conn);

#ifdef __cplusplus
}
#endif

#endif
