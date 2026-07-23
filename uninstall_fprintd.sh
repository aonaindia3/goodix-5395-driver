#!/usr/bin/env bash
# Revert install_fprintd.sh: remove the drop-in and our staged libfprint so the
# system falls back to the distro libfprint. Run: sudo ./uninstall_fprintd.sh
set -euo pipefail
rm -f /etc/systemd/system/fprintd.service.d/override.conf
rmdir --ignore-fail-on-non-empty /etc/systemd/system/fprintd.service.d 2>/dev/null || true
rm -rf /usr/local/lib/goodix-fprint
systemctl daemon-reload
systemctl stop fprintd 2>/dev/null || true
echo "Reverted. fprintd will use the distro libfprint again on next activation."
echo "(Enrolled prints in /var/lib/fprint are left intact; delete with fprintd-delete \$USER if desired.)"
