# Hetzner backup that can leave Hetzner

Hetzner can snapshot `wordpress.multinomial.se`, and it can rebuild a server only inside Hetzner. This lab makes a file from the whole server disk, downloads that file, and boots it on this PC.

The server is Ubuntu 24.04 with WordPress on Apache. The restore target on this PC is a new KVM virtual machine. The existing `practicum` and `kali` VMs are not modified. VirtualBox is not installed here. The image is a normal disk file, so the same file can be imported into VirtualBox with `VBoxManage convertfromraw` if a VirtualBox demo is required later.

## Ways to do it

| Approach | What it produces | Why it is or is not the one used here |
|---|---|---|
| Hetzner snapshot or backup | A restore point inside Hetzner | Cannot be downloaded. This is the limitation the lab exists to get around. |
| Snapshot, second server, rescue mode, `dd` | A partition image | The method in the Hannes blog. It needs the Hetzner console and a second server. It also imaged only `/dev/sda1`, which leaves the bootloader behind. |
| `rsync`, Borg, or Restic | A copy of the files | WordPress files can be copied, but this PC would not be booting that server. |
| Clonezilla, fsarchiver, or commercial imaging | A restorable image | Works. More moving parts than this server needs. |
| Whole-disk `dd` from root, streamed here | One compressed file of `/dev/sda` (or whatever disk holds `/`) | Chosen. It runs from the root account, the bootloader and partition table are in the file, and nothing extra has to be stored on the small cloud disk. |

## What the copy does

1. Log in as root and record the disk layout, fstab, and network config.
2. Stop Apache and MySQL so the WordPress database is quiet.
3. Read the whole root disk once and compress it with `zstd` while it travels over SSH.
4. Start Apache and MySQL again, including when the copy fails.
5. Check that the archive expands to the same number of bytes as the disk.
6. Turn the archive into a qcow2 disk and boot it as a new VM named `hetzner-restore`.
7. Open `https://wordpress.multinomial.se/` against that VM's address, without changing this PC's DNS.

The public site is down only while step 3 runs. A mostly empty cloud disk compresses to a small file because unused space is zeros. The archive is stored in `/var/tmp/hetzner-lab/`, outside this folder, so it is not committed.

## Run it

Put the lab private key at `~/.ssh/hetzner_lab` and run `chmod 600` on it. The key is the one in the Google Drive folder from the assignment.

```bash
scripts/inspect.sh
scripts/backup.sh
scripts/restore-kvm.sh
```

`inspect.sh` only reads. `backup.sh` stops the site, copies the disk, and starts the site again. `restore-kvm.sh` creates `hetzner-restore` and does not touch `practicum`.

## GitHub

Assignment PDFs, the disk image, the SSH key, and video transcripts are listed in `.gitignore`. Push the procedure and the notes, not those files.

## Adjustments after boot

The restored machine is allowed a small identity change. Expected ones:

- The VM gets an address on `192.168.122.0/24` from the local libvirt network. The Hetzner address stays in the old config.
- Cloud-init on the image may spend a couple of minutes looking for the Hetzner metadata service. That service does not exist on this PC.
- If WordPress redirects or the database still names the old address, change `siteurl` and `home` in `wp_options`. That is the "domain name" adjustment the lab allows.

## What is on the server

The login key is the OpenSSH private key from the lab folder (`private_openssh`). It is installed only as `~/.ssh/hetzner_lab`. The PuTTY `.ppk` is the same key in another format. Neither key is stored in this project.

The machine is `komvux-ubuntu-4gb-hel1-2`, Ubuntu 24.04.4. WordPress is on the root disk:

| Disk | Size | Role |
|---|---|---|
| `/dev/sda` | 38.1 GB, about 6.1 GB used | Boot disk. `sda1` is `/`, `sda15` is the EFI partition. This is the image. |
| `/dev/sdb` | 100 GB, not mounted | Old backup files from earlier attempts, last mounted on `/mnt`. The running site does not use it, so it is not part of the image. |

The image is a UEFI disk. Netplan configures only the NIC with MAC `92:00:06:ba:88:20`, and that same MAC is given to the local VM so DHCP still matches the existing config.

## Result

The copy finished and the public site answered `HTTP 200` again. The archive expands to the same 40961572864 bytes as `/dev/sda`.

| Item | Value |
|---|---|
| Archive | `/var/tmp/hetzner-lab/wordpress.img.zst` (2.8 GB) |
| SHA-256 | `98054cc23a075a5dd05b76018a8fbeb0d602a463e7e7279be67846c53a7540a3` |
| Read time | 306 seconds |
| Local VM | `hetzner-restore` at `192.168.122.238` |
| Page check | `https://wordpress.multinomial.se/` served by the VM is byte-for-byte the same page as the live server. SHA-256 `9f3d7e05d055614c9bd08188292288034078e74ff947ad896718b70827947e4a` |

Inside the VM, Apache and MySQL are active. WordPress still calls itself `Website`, with `siteurl` and `home` set to `http://wordpress.multinomial.se`. The database has 8 published posts and 1 published page. No WordPress setting was changed.

See it without changing this PC's DNS:

```bash
curl --resolve wordpress.multinomial.se:443:192.168.122.238 https://wordpress.multinomial.se/
```

## Problems and what fixed them

- A Hetzner snapshot cannot be downloaded. Reading `/dev/sda` from root and compressing the stream produces a normal file.
- The server also has a 100 GB disk of older backup files. It is not mounted and WordPress does not use it, so it is not in the image.
- Netplan configures only MAC `92:00:06:ba:88:20`. The local VM uses that MAC, so the copied network config takes a DHCP address on `192.168.122.0/24`.
- The first DHCP check in `scripts/restore-kvm.sh` aborted with SIGPIPE because `awk` closed `virsh`'s pipe early. The VM was already running. The script now ignores that pipe close. The boot itself was checked by SSH and by fetching the page.
- VirtualBox is not installed on this PC. The same disk file boots under KVM. `practicum` was not modified.

## Conclusion

The Hetzner snapshot of this server can rebuild another server only inside Hetzner. Reading `/dev/sda` from root produced a file that left. That file boots on this PC as `hetzner-restore` and serves the same WordPress page as the live site. Apache and MySQL came up on their own. No WordPress setting was changed. The archive, the SSH key, and the assignment PDFs stay out of git.

What the run showed:

- A provider snapshot and a disk image solve different problems. The snapshot is a restore point Hetzner keeps. The image is the bytes of the disk, so another machine can boot them.
- The partition table and the EFI system partition have to be in the file. Imaging only `/dev/sda1` would have left the bootloader behind.
- The copied netplan configures one MAC address, `92:00:06:ba:88:20`. Giving the local VM that MAC was enough for DHCP on `192.168.122.0/24`.
- Stopping Apache and MySQL, and starting them again from a trap, kept MySQL quiet during the read and brought the public site back when the copy ended. The site was down for the 306 seconds the read took.

What could be better next time:

- A provider snapshot, or a filesystem freeze, would shorten the time the public site is down. This lab used only root and SSH.
- The restore target in the task is VirtualBox. VirtualBox is not installed here, so the boot was demonstrated on KVM. The same bytes import with `VBoxManage convertfromraw`.
- `/dev/sdb` holds older backup files and is not mounted. A backup of every disk on the machine would include it. A backup of the running system does not need it.
- Cloud-init still spends time looking for the Hetzner metadata service. Turning that off on the image would make the local boot quieter.

## Screenshots/Proof
<img width="950" height="294" alt="screenshot-2026-12-01_10-41-02-ghostty" src="https://github.com/user-attachments/assets/8d7165d0-6f3c-4ab9-8673-b14a3d33af67" />
<img width="867" height="569" alt="screenshot-2026-12-01_10-41-36-ghostty" src="https://github.com/user-attachments/assets/9bf07ec9-6fd5-4c77-918a-e0999444a9a1" />
