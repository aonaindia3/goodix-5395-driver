#!/usr/bin/env bash
# Point the system fprintd at our patched libfprint (adds the goodixtls53x5
# driver + the fixed SIGFM matcher) WITHOUT overwriting the distro libfprint.
#
# Mechanism: stage our .so in /usr/local/lib/goodix-fprint (readable under the
# fprintd systemd sandbox, unlike /home which ProtectHome=true hides), then a
# systemd drop-in prepends it to the daemon's LD_LIBRARY_PATH so it loads first.
#
# Run:      sudo ./install_fprintd.sh
# Undo:     sudo ./uninstall_fprintd.sh
set -euo pipefail

SRC=/home/ander/goodix-5395-driver/libfprint-goodix/build/libfprint
DST=/usr/local/lib/goodix-fprint
DROP=/etc/systemd/system/fprintd.service.d

[ -f "$SRC/libfprint-2.so.2.0.0" ] || { echo "build not found at $SRC — run ninja/meson compile first"; exit 1; }

echo "==> staging our libfprint in $DST"
install -d "$DST"
install -m0644 "$SRC/libfprint-2.so.2.0.0" "$DST/libfprint-2.so.2.0.0"
ln -sf libfprint-2.so.2.0.0 "$DST/libfprint-2.so.2"

echo "==> writing systemd drop-in $DROP/override.conf"
install -d "$DROP"
cat > "$DROP/override.conf" <<EOF
[Service]
# Load our patched libfprint (goodixtls53x5) ahead of the distro one.
Environment=LD_LIBRARY_PATH=$DST
# Verbose logging so we can confirm the right lib + watch the driver. Remove
# this line later to quiet the journal.
Environment=G_MESSAGES_DEBUG=all
EOF

echo "==> reloading systemd + restarting fprintd"
systemctl daemon-reload
systemctl stop fprintd 2>/dev/null || true
systemctl start fprintd
sleep 1

echo "==> which libfprint did fprintd load? (want version 1.94.5 = ours)"
journalctl -u fprintd -n 40 --no-pager | grep -iE 'libfprint version|goodix|53x5|error|failed' || true
echo
echo "==> fprintd version / device visibility"
systemctl is-active fprintd
echo "Done. Now (as your normal user, no sudo): fprintd-enroll"
