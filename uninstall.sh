#!/usr/bin/env bash
# Undo ./install.sh: fprintd goes back to the distro's libfprint. Your enrolled
# fingerprints and your login (PAM) settings are left as they are.
set -euo pipefail

DST=/usr/local/lib/goodix-fprint
DROPDIR=/etc/systemd/system/fprintd.service.d
DROPIN="$DROPDIR/goodix-5395.conf"
OLD_DROPIN="$DROPDIR/override.conf"

if [ "$(id -u)" = 0 ]; then SUDO=(); else SUDO=(sudo); fi
as_root() { ${SUDO[@]+"${SUDO[@]}"} "$@"; }

as_root rm -f "$DROPIN"
# An override.conf from the old install_fprintd.sh holds only our settings.
if [ -f "$OLD_DROPIN" ] && grep -q "$DST" "$OLD_DROPIN" && ! grep -vE \
     "^(\[Service\]|Environment=LD_LIBRARY_PATH=$DST|Environment=G_MESSAGES_DEBUG=all|#.*|\s*)$" \
     "$OLD_DROPIN" >/dev/null; then
  as_root rm -f "$OLD_DROPIN"
elif [ -f "$OLD_DROPIN" ] && grep -q "$DST" "$OLD_DROPIN"; then
  echo "NOTE: $OLD_DROPIN also has other settings; remove its $DST line yourself." >&2
fi
as_root rmdir "$DROPDIR" 2>/dev/null || true
as_root rm -rf "$DST"
as_root systemctl daemon-reload
as_root systemctl try-restart fprintd 2>/dev/null || true

cat <<MSG
Removed. fprintd uses the distro's libfprint again (which does not support
this sensor, so fingerprint login is skipped and your password is used).

Left in place:
  * your enrolled fingerprints  - delete with: fprintd-delete $(id -un)
  * fingerprint in PAM          - on Ubuntu/Debian turn off with:
                                    sudo pam-auth-update --disable fprintd
MSG
