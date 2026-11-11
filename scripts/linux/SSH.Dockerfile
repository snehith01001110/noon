FROM debian:12
RUN apt-get update && apt-get install -y --no-install-recommends openssh-server git python3 procps iproute2 ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd -m -s /bin/bash noon && usermod -p '*' noon
COPY ssh-host-entrypoint.sh /entrypoint.sh
ENTRYPOINT ["/bin/sh", "/entrypoint.sh"]
