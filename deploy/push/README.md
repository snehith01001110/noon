# Noon's push server

Apple delivers a notification to a closed app only from someone who holds the
app's push key. A Mac running Noon can't hold it: whoever had the app would have
the key. So `noon-push` (`noon-phone/push`) holds it and hands Apple what the Macs
send ([docs/PHONE.md](../../docs/PHONE.md), "Notifications").

It can't read a notification: the Mac seals the words with a key only the phone
and that Mac have. It sees the Mac's IP address, the phone's Apple token, whether
it's an alert or a card, which of three fixed things it calls you for (finished, needs
you, error), and a code that's the same for alerts about one task. It stores none
of it and logs no request; its limits hold the address and the token in memory for
some minutes.

Anyone who builds the iPhone app under their own bundle ID needs their own: the
app published by Noon takes notifications only from Noon's key.

| File | What it is |
| --- | --- |
| `noon-push.service` | The systemd unit: unprivileged, sandboxed, port 8443. |
| `noon-push.env.example` | The key's ID and the team's ID. |
| `noon-push-certificate.sh`, `.service`, `.timer` | Copies the certificate iroh-relay renews on the same server, daily, and restarts noon-push when it changed. |

## Set it up beside the relay

`noon-push` runs on the relay's server ([deploy/relay](../relay/README.md)) and uses its
name and certificate, on port 8443.

1. **An Apple push key.** developer.apple.com → Certificates, Identifiers &
   Profiles → Keys → +, tick Apple Push Notifications service (APNs), and under
   Configure choose Sandbox & Production (a Sandbox key is refused for TestFlight and
   App Store builds: `BadEnvironmentKeyInToken`) and Team Scoped. Download the `.p8` file (Apple lets you once) and note its
   Key ID. Keep a copy offline. It never goes into this repository.
2. **Build** for the server from a Mac with zig and cargo-zigbuild:

   ```sh
   cd noon-phone/push
   cargo zigbuild --release --locked --target x86_64-unknown-linux-musl
   ```

3. **Install**, as root on the server:

   ```sh
   install -m 0755 noon-push /usr/local/bin/noon-push
   install -m 0755 noon-push-certificate.sh /usr/local/bin/noon-push-certificate
   install -d -m 0700 /etc/noon-push
   install -m 0600 AuthKey_XXXXXXXXXX.p8 /etc/noon-push/apns.p8
   install -m 0600 noon-push.env.example /etc/noon-push/noon-push.env   # then fill it in
   install -m 0644 noon-push.service noon-push-certificate.service noon-push-certificate.timer /etc/systemd/system/
   systemctl daemon-reload
   noon-push-certificate
   systemctl enable --now noon-push noon-push-certificate.timer
   ```

   Then delete the uploaded `.p8` file from where you copied it.
4. **Open 8443/tcp** in the server's firewall.
5. **Check** from anywhere: `curl https://relay.example.com:8443/health` answers
   `{"status":"ok"}`.

The Mac app sends to `PhonePushClient.defaultServer`.

To replace the key: make a new one, install it over `apns.p8`, set its ID,
`systemctl restart noon-push`, then revoke the old one at Apple.
