#!/usr/bin/env bash
# Stream a whole-disk image of the Hetzner server to this PC.
# WordPress is stopped for the copy, then started again.
set -euo pipefail

HOST="${HOST:-wordpress.multinomial.se}"
SSH_USER="${SSH_USER:-root}"
KEY="${KEY:-$HOME/.ssh/hetzner_lab}"
OUT_DIR="${OUT_DIR:-/var/tmp/hetzner-lab}"
ARCHIVE="$OUT_DIR/wordpress.img.zst"
LOG="$OUT_DIR/backup.log"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ ! -f "$KEY" ]]; then
  echo "Missing SSH private key: $KEY" >&2
  echo "Save the lab key from the Google Drive folder to that path, then: chmod 600 $KEY" >&2
  exit 1
fi
chmod 600 "$KEY"

mkdir -p "$OUT_DIR" "$ROOT/notes"
if [[ -e "$ARCHIVE" ]]; then
  echo "Refusing to overwrite $ARCHIVE" >&2
  echo "Move that file aside, or run with a new OUT_DIR." >&2
  exit 1
fi

echo "Inspecting ${SSH_USER}@${HOST} before stopping anything."
"$ROOT/scripts/inspect.sh" "$ROOT/notes/server-inspect.txt"

echo "Stopping Apache and MySQL on ${HOST} for the duration of the disk copy."
echo "They are started again when the copy finishes or if the copy fails."
echo "Compressed image: $ARCHIVE"

# Remote stdout is only the zstd frame. Every message goes to stderr.
if ! ssh -i "$KEY" \
  -o IdentitiesOnly=yes \
  -o BatchMode=yes \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=240 \
  -o StrictHostKeyChecking=accept-new \
  "${SSH_USER}@${HOST}" 'bash -s' > "$ARCHIVE" 2> "$LOG" <<'EOF'
set -euo pipefail
source=$(findmnt -nro SOURCE /)
node="$source"
while :; do
  parent=$(lsblk -nrpo PKNAME "$node" 2>/dev/null | head -1 || true)
  if [[ -z "${parent}" ]]; then
    break
  fi
  node="$parent"
done
disk="$node"
bytes=$(blockdev --getsize64 "$disk")
echo "ROOT_SOURCE=${source}" >&2
echo "DISK=${disk}" >&2
echo "DISK_BYTES=${bytes}" >&2
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS "$disk" >&2

if ! command -v zstd >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq >&2
  apt-get install -y zstd >&2
fi

restart() {
  systemctl start apache2 >/dev/null 2>&1 || true
  systemctl start nginx >/dev/null 2>&1 || true
  systemctl start mysql >/dev/null 2>&1 || true
  systemctl start mariadb >/dev/null 2>&1 || true
  while read -r unit; do
    [[ -z "$unit" ]] && continue
    systemctl start "$unit" >/dev/null 2>&1 || true
  done < <(systemctl list-unit-files --type=service --no-legend | awk '{print $1}' | grep -E '^php.*fpm\.service$' || true)
  echo "SERVICES_RESTARTED" >&2
  systemctl is-active apache2 nginx mysql mariadb >&2 || true
}
trap restart EXIT

systemctl stop apache2 >/dev/null 2>&1 || true
systemctl stop nginx >/dev/null 2>&1 || true
systemctl stop mysql >/dev/null 2>&1 || true
systemctl stop mariadb >/dev/null 2>&1 || true
while read -r unit; do
  [[ -z "$unit" ]] && continue
  systemctl stop "$unit" >/dev/null 2>&1 || true
done < <(systemctl list-unit-files --type=service --no-legend | awk '{print $1}' | grep -E '^php.*fpm\.service$' || true)
sync
echo "SERVICES_STOPPED" >&2

# --stream-size makes a truncated download fail zstd -t later.
dd if="$disk" bs=4M iflag=fullblock status=progress 2>&2 \
  | zstd -1 -T0 --stream-size="$bytes" -c
EOF
then
  echo "Remote copy failed. See $LOG" >&2
  rm -f "$ARCHIVE"
  exit 1
fi

echo "Checking the archive is a complete image of the disk."
zstd -t "$ARCHIVE"
pledged=$(awk -F= '/^DISK_BYTES=/{v=$2} END{print v}' "$LOG")
got=$(zstd -lv "$ARCHIVE" | sed -n 's/.*Decompressed Size: .*(\([0-9][0-9]*\) B).*/\1/p')
if [[ -z "$pledged" || -z "$got" || "$pledged" != "$got" ]]; then
  echo "Size check failed. Disk was ${pledged:-unknown} bytes, archive expands to ${got:-unknown} bytes." >&2
  exit 1
fi

sha256sum "$ARCHIVE" | tee "$OUT_DIR/wordpress.img.zst.sha256"
cp -f "$LOG" "$ROOT/notes/backup.log"
echo "Backup is complete: $ARCHIVE"
echo "Uncompressed disk size: $got bytes"
echo "The public site was started again. Confirm it in a browser: https://${HOST}/"
