#!/usr/bin/env bash
# Boot the downloaded Hetzner disk as a new local KVM virtual machine.
# Does not change the existing practicum or kali VMs.
set -euo pipefail

OUT_DIR="${OUT_DIR:-/var/tmp/hetzner-lab}"
ARCHIVE="$OUT_DIR/wordpress.img.zst"
RAW="$OUT_DIR/wordpress.raw"
QCOW="$OUT_DIR/wordpress.qcow2"
LOG="$OUT_DIR/backup.log"
VM="${VM:-hetzner-restore}"
KEY="${KEY:-$HOME/.ssh/hetzner_lab}"
URI="${URI:-qemu:///system}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

if [[ ! -f "$ARCHIVE" || ! -f "$LOG" ]]; then
  echo "Need $ARCHIVE and $LOG. Run scripts/backup.sh first." >&2
  exit 1
fi
if [[ ! -f "$KEY" ]]; then
  echo "Missing SSH private key: $KEY" >&2
  exit 1
fi

pledged=$(awk -F= '/^DISK_BYTES=/{v=$2} END{print v}' "$LOG")
zstd -t "$ARCHIVE"
got=$(zstd -lv "$ARCHIVE" | sed -n 's/.*Decompressed Size: .*(\([0-9][0-9]*\) B).*/\1/p')
if [[ -z "$pledged" || "$pledged" != "$got" ]]; then
  echo "Archive does not match the recorded disk size ($pledged vs ${got:-unknown})." >&2
  exit 1
fi

avail=$(df -B1 --output=avail "$OUT_DIR" | tail -1)
# The raw file is the full disk. qcow2 is written after that and is much smaller.
if (( avail < pledged + 8000000000 )); then
  echo "Not enough free space in $OUT_DIR for a ${pledged}-byte raw disk." >&2
  exit 1
fi

if [[ ! -f "$QCOW" ]]; then
  echo "Decompressing the disk image."
  rm -f "$RAW"
  zstd -d "$ARCHIVE" -o "$RAW"
  python3 - "$RAW" > "$OUT_DIR/firmware.txt" <<'PY'
import sys
path = sys.argv[1]
with open(path, "rb") as fh:
    data = fh.read(2 * 1024 * 1024)
efi = bytes.fromhex("28732ac11ff8d211ba4b00a0c93ec93b")
mode = "bios"
if len(data) > 1024 and data[512:520] == b"EFI PART":
    entry_lba = int.from_bytes(data[512 + 72:512 + 80], "little")
    count = int.from_bytes(data[512 + 80:512 + 84], "little")
    size = int.from_bytes(data[512 + 84:512 + 88], "little")
    if size >= 16 and entry_lba > 0:
        base = entry_lba * 512
        for i in range(min(count, 128)):
            off = base + i * size
            if off + 16 > len(data):
                break
            if data[off:off + 16] == efi:
                mode = "uefi"
                break
print(mode)
PY
  echo "Firmware decision: $(cat "$OUT_DIR/firmware.txt")"
  echo "Converting raw disk to qcow2."
  qemu-img convert -f raw -O qcow2 "$RAW" "$QCOW"
  rm -f "$RAW"
fi
chmod 644 "$QCOW"

if virsh -c "$URI" dominfo "$VM" >/dev/null 2>&1; then
  echo "VM '$VM' already exists. Leave practicum and kali alone, and pick another VM name." >&2
  exit 1
fi

boot=(--boot hd)
if [[ "$(cat "$OUT_DIR/firmware.txt" 2>/dev/null || echo bios)" == "uefi" ]]; then
  boot=(--boot uefi)
fi

# The server's netplan only configures the NIC whose MAC is the Hetzner one.
guest_mac=""
if [[ -f "$ROOT/notes/server-inspect.txt" ]]; then
  guest_mac=$(awk -F'"' '/macaddress:/{print $2; exit}' "$ROOT/notes/server-inspect.txt")
fi
net=(--network network=default,model=virtio)
if [[ -n "$guest_mac" ]]; then
  net=(--network "network=default,model=virtio,mac=${guest_mac}")
fi

echo "Creating VM $VM on $URI."
virt-install \
  --connect "$URI" \
  --name "$VM" \
  --memory 3072 \
  --vcpus 2 \
  --disk "path=${QCOW},format=qcow2,bus=scsi" \
  --controller type=scsi,model=virtio-scsi \
  --import \
  --os-variant ubuntu24.04 \
  "${net[@]}" \
  --graphics none \
  --serial "log.file=${OUT_DIR}/serial.log" \
  --noautoconsole \
  "${boot[@]}" \
  </dev/null

echo "Waiting for a DHCP address."
ip=""
for _ in $(seq 1 90); do
  # awk exits early, which closes virsh's pipe. Without "|| true", pipefail turns that into SIGPIPE and aborts the script.
  mac=$(virsh -c "$URI" domiflist "$VM" | awk 'NR>2 && $2=="network" {print $5; exit}' || true)
  if [[ -n "${mac}" ]]; then
    ip=$(virsh -c "$URI" net-dhcp-leases default | awk -v mac="$mac" 'index($0, mac) {print $5; exit}' || true)
    ip="${ip%%/*}"
  fi
  if [[ -n "${ip}" ]]; then
    break
  fi
  sleep 2
done

if [[ -z "${ip}" ]]; then
  echo "The VM started but no DHCP lease appeared." >&2
  echo "Look at the serial console with: virsh -c $URI console $VM" >&2
  exit 1
fi

echo "VM address: $ip"
mkdir -p "$ROOT/notes"
{
  echo "vm: $VM"
  echo "ip: $ip"
  echo "firmware: $(cat "$OUT_DIR/firmware.txt" 2>/dev/null || echo unknown)"
} > "$ROOT/notes/restore.txt"

echo "Checking SSH and the local WordPress page."
for _ in $(seq 1 30); do
  if ssh -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 \
      -o StrictHostKeyChecking=accept-new "root@${ip}" 'hostname; . /etc/os-release; echo "$PRETTY_NAME"' \
      >> "$ROOT/notes/restore.txt" 2>/dev/null; then
    break
  fi
  sleep 3
done

curl -fsS -o "$ROOT/notes/wordpress-body.html" -w "http_code=%{http_code}\n" \
  --resolve "wordpress.multinomial.se:80:${ip}" \
  --resolve "wordpress.multinomial.se:443:${ip}" \
  --max-time 25 \
  "https://wordpress.multinomial.se/" \
  | tee -a "$ROOT/notes/restore.txt" || {
    echo "HTTPS to the restored name failed. Trying HTTP." | tee -a "$ROOT/notes/restore.txt"
    curl -fsS -o "$ROOT/notes/wordpress-body.html" -w "http_code=%{http_code}\n" \
      --resolve "wordpress.multinomial.se:80:${ip}" \
      --max-time 25 \
      "http://wordpress.multinomial.se/" \
      | tee -a "$ROOT/notes/restore.txt"
  }

echo "Restore notes: $ROOT/notes/restore.txt"
echo "Open the page with this name pointed at ${ip}, or read notes/wordpress-body.html"
