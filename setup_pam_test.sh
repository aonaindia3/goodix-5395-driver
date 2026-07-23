#!/usr/bin/env bash
# Set up a ZERO-RISK isolated PAM fingerprint test (does NOT touch login/sudo).
# Installs pamtester and creates a throwaway PAM service 'fptest' that requires
# ONLY the fingerprint (pam_fprintd). Run with: sudo ./setup_pam_test.sh
set -e

if ! command -v pamtester >/dev/null; then
  echo "==> installing pamtester"
  apt-get update -qq || true
  apt-get install -y pamtester
fi

echo "==> creating /etc/pam.d/fptest (fingerprint-only)"
cat > /etc/pam.d/fptest <<'EOF'
auth     required   pam_fprintd.so
account  required   pam_permit.so
EOF

USER_TO_TEST="${SUDO_USER:-$USER}"
echo
echo "Done. Now test as your normal user (NO sudo):"
echo
echo "    pamtester fptest $USER_TO_TEST authenticate     # touch ENROLLED finger -> expect success"
echo "    pamtester fptest $USER_TO_TEST authenticate     # touch DIFFERENT finger -> expect failure"
echo
echo "Remove later with: sudo rm /etc/pam.d/fptest"
