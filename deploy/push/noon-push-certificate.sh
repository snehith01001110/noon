#!/bin/sh
# Gives noon-push the certificate iroh-relay keeps on the same server (README.md): copies
# the newest one Let's Encrypt gave it, and restarts noon-push only when it changed.
# Install: /usr/local/bin/noon-push-certificate, run as root by noon-push-certificate.timer.
set -eu
umask 077
from=${1:-/var/lib/iroh-relay/certs}
to=${2:-/etc/noon-push/certificate.pem}
newest=$(find "$from" -maxdepth 1 -type f -name 'cached_cert_*' -exec ls -t {} + 2>/dev/null | head -n 1)
if [ -z "$newest" ]; then
  echo "noon-push-certificate: no certificate in $from yet" >&2
  exit 1
fi
# A file caught half written is left for the next run.
if ! grep -q 'PRIVATE KEY' "$newest" || ! grep -q 'END CERTIFICATE' "$newest"; then
  echo "noon-push-certificate: $newest isn't a key and a certificate" >&2
  exit 1
fi
if cmp -s "$newest" "$to"; then exit 0; fi
cp "$newest" "$to.part"
mv "$to.part" "$to"
if [ "$#" -lt 2 ]; then systemctl try-restart noon-push.service; fi
echo "noon-push-certificate: updated"
