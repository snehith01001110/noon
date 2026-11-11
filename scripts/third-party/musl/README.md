# musl notice provenance

COPYRIGHT is retained verbatim from Zig 0.17.1's bundled musl source:
`lib/zig/libc/musl/COPYRIGHT` in the Homebrew toolchain used for RC14.
Its SHA-256 is `f9bc4423732350eb0b3f7ed7e91d530298476f8fec0c6c427a1c04ade22655af`.

Primary upstream: https://git.musl-libc.org/cgit/musl/tree/COPYRIGHT
Zig source: https://github.com/ziglang/zig/blob/0.17.1/lib/libc/musl/COPYRIGHT

The two shipped Linux helper targets are statically linked musl executables.
Their toolchain libc is outside Cargo's crate metadata; Rust's musl target
sysroots also contain static libc. The component label deliberately does
not assert a libc version inferred from a compiler version. Keep the full
notice, including the architecture/component attributions, in generated
THIRD_PARTY_NOTICES.md. When updating the Rust/Zig toolchains, compare their
musl notices and update this retained material and provenance if needed.
