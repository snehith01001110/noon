# Rust standard library notices

`COPYRIGHT` holds the notices of the standard library that every Rust program in
Noon links: Rust's own, compiler-builtins, LLVM's libunwind (the Linux helpers),
and the crates compiled into the library on macOS, iOS and Linux. No crate graph
of ours names them, and the `COPYRIGHT-library.html` Rust ships leaves some out
(addr2line, object, memchr and others).

`make-copyright.py` writes it and `VERSION` from the installed toolchain (it needs
the `rust-src` component and downloads the crates, each checked against the
library's lock file). `scripts/generate-notices.py` says when `rustc` is another
version: run it then, compare `CRATES` with `library/std/Cargo.toml`, and
regenerate the notices.
