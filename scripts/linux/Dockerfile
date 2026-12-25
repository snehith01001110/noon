# The Linux tier's machine (SH0) and the SSH fixture's host (SH2): Debian 12,
# Git, Python, OpenSSH's server, a C toolchain and the repository's Rust.
FROM debian:12@sha256:b67460dbc208490b4a9bc304fbf64bdbba683ac535343686e2fe5639eeffd9e6
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git python3 openssh-server build-essential procps file \
    && rm -rf /var/lib/apt/lists/*
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal \
      --default-toolchain 1.94.1 -c clippy -c rustfmt \
      -t x86_64-unknown-linux-musl -t aarch64-unknown-linux-musl
ENV PATH="/root/.cargo/bin:${PATH}"
