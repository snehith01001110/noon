# The Linux tier's machine (SH0): Debian 12, Git, Python, a C toolchain and Rust.
FROM debian:12@sha256:b67460dbc208490b4a9bc304fbf64bdbba683ac535343686e2fe5639eeffd9e6
RUN apt-get update && apt-get install -y --no-install-recommends \
      ca-certificates curl git python3 openssh-server build-essential procps file \
    && rm -rf /var/lib/apt/lists/*
ARG NOON_TEST_UID=1000
ARG NOON_TEST_GID=1000
RUN mkdir -p /Applications \
    && (getent group "$NOON_TEST_GID" >/dev/null || groupadd --gid "$NOON_TEST_GID" noon-linux) \
    && useradd --uid "$NOON_TEST_UID" --gid "$NOON_TEST_GID" --create-home --shell /bin/bash noon-linux
ENV HOME=/home/noon-linux
USER noon-linux
RUN curl -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal \
      --default-toolchain 1.94.1 -c clippy -c rustfmt \
      -t x86_64-unknown-linux-musl -t aarch64-unknown-linux-musl
ENV PATH="/home/noon-linux/.cargo/bin:${PATH}"
