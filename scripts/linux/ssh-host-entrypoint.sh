#!/bin/sh
# Only inside a disposable container. /fixture contains throwaway keys.
set -eu
umask 077
mkdir -p /run/sshd /home/noon/.ssh
cp /fixture/id_ed25519.pub /home/noon/.ssh/authorized_keys
chown -R noon:noon /home/noon/.ssh
cp /fixture/host_ed25519 /etc/ssh/noon_fixture_key
chmod 600 /etc/ssh/noon_fixture_key
cat > /etc/ssh/noon_fixture_config <<'CONFIG'
Port 2222
ListenAddress 0.0.0.0
HostKey /etc/ssh/noon_fixture_key
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
AllowUsers noon
AuthorizedKeysFile .ssh/authorized_keys
AllowAgentForwarding yes
Subsystem sftp internal-sftp
LogLevel VERBOSE
CONFIG
exec /usr/sbin/sshd -D -e -f /etc/ssh/noon_fixture_config
