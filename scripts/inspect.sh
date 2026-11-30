#!/usr/bin/env bash
# Read-only look at the Hetzner server. Does not stop WordPress.
set -euo pipefail

HOST="${HOST:-wordpress.multinomial.se}"
SSH_USER="${SSH_USER:-root}"
KEY="${KEY:-$HOME/.ssh/hetzner_lab}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$ROOT/notes/server-inspect.txt}"

if [[ ! -f "$KEY" ]]; then
  echo "Missing SSH private key: $KEY" >&2
  echo "Save the lab key from the Google Drive folder to that path, then: chmod 600 $KEY" >&2
  exit 1
fi
chmod 600 "$KEY"

mkdir -p "$(dirname "$OUT")"

ssh -i "$KEY" \
  -o IdentitiesOnly=yes \
  -o BatchMode=yes \
  -o ConnectTimeout=15 \
  -o StrictHostKeyChecking=accept-new \
  "${SSH_USER}@${HOST}" 'bash -s' > "$OUT" <<'EOF'
set -euo pipefail
echo "hostname: $(hostname -f 2>/dev/null || hostname)"
echo "date: $(date -Is)"
. /etc/os-release
echo "os: ${PRETTY_NAME}"
echo
echo "=== cmdline ==="
cat /proc/cmdline
echo
echo "=== lsblk ==="
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS
echo
echo "=== root mount ==="
findmnt -no SOURCE,FSTYPE,OPTIONS /
echo
echo "=== fstab ==="
cat /etc/fstab
echo
echo "=== df ==="
df -hT
echo
echo "=== netplan ==="
if compgen -G "/etc/netplan/*" > /dev/null; then
  for f in /etc/netplan/*; do
    echo "--- $f ---"
    cat "$f"
  done
else
  echo "(no netplan files)"
fi
echo
echo "=== cloud-init ==="
cloud-init status 2>/dev/null || true
ls -l /etc/cloud/cloud.cfg.d 2>/dev/null || true
echo
echo "=== running web and database units ==="
systemctl list-units --type=service --state=running --no-legend \
  | awk '{print $1}' \
  | grep -E 'apache2|nginx|mysql|mariadb|php.*fpm' || true
echo
echo "=== web root ==="
du -sh /var/www 2>/dev/null || true
ls -ld /var/www/html /var/www/wordpress 2>/dev/null || true
echo
echo "=== listeners ==="
ss -lntup | sed -n '1p;/apache\|nginx\|mysql\|mariadb\|:80\|:443/p'
EOF

echo "Wrote $OUT"
