# Video transcript

Read this on camera, in a calm voice. The spoken lines are about 950 words, roughly six to seven minutes, which covers the four-minute minimum. Lines in brackets are what to show. Do not read the brackets aloud.

## Purpose

[Show https://wordpress.multinomial.se/ in a browser. Then show the server name in the README.]

This starts with one server that already works. It is Ubuntu at Hetzner, and WordPress is running on it. Hetzner can snapshot that server, and Hetzner can build a new server from the snapshot. While the new server also lives at Hetzner, the backup does its job.

## Research

[Show the task line that says a Hetzner backup can be restored only inside Hetzner. Then show the approaches table in the README.]

The first thing that breaks is taking the backup home. I want the snapshot as a file on this PC. Hetzner's own backup cannot be downloaded. That limit is the reason for the lab.

The next thing that breaks is copying the files and calling that a server. rsync, Borg, or Restic can copy the WordPress tree and a database dump. This PC would still not be booting that machine. It would be a new install, and I would have to remember every package and every config file. What I want is the machine itself.

The next thing that breaks is imaging only the big partition. One published method copies `/dev/sda1` with `dd`. The files arrive. The partition table and the bootloader stay on the old disk, so the copy does not boot. What I want is every byte from the start of the disk, including the bytes that are not files. That is a whole-disk image.

The last thing that breaks is reading the disk while MySQL is writing. The copy can hold half of a transaction. What I want is a quiet disk for a few minutes, and I want the public site to come back even if the copy fails. That is why Apache and MySQL are stopped for the read, and why a trap starts them again on the way out.

Those four failures picked the method. Root SSH, one read of the whole root disk, compression on the way over, then a normal virtual machine on this PC.

## Implementation

[Show this diagram full screen.]

```
Hetzner                         this PC
/dev/sda --dd--> zstd --SSH--> wordpress.img.zst
   |                               |
   | trap starts                   | zstd -t, same byte count
   | Apache and MySQL              | qemu-img convert
   v                               v
public site is back           hetzner-restore
                              192.168.122.238
```

[Then show the `dd` line in `scripts/backup.sh`, and the `trap restart EXIT` a few lines above it.]

The names are ordinary. `dd` reads the disk. `zstd` compresses the stream. SSH carries it, so the server never has to store a second copy of itself. On this PC the archive is checked, turned into a qcow2 disk, and booted with KVM as a new VM named `hetzner-restore`. The `practicum` and `kali` VMs are left alone. VirtualBox is not installed here. The file is still a normal disk image, so the same bytes can be imported there later.

Walk the diagram once. Root finds the disk that holds `/`. That disk is `/dev/sda`, 40961572864 bytes. `dd` reads it in 4 megabyte blocks. `zstd` compresses it before the bytes leave the server. The trap runs on the way out, so Apache and MySQL start again after a good copy and after a failed one. Here, `zstd -t` checks the archive, and the expanded size has to equal 40961572864. Then `qemu-img` writes the qcow2 disk the VM boots from.

## The one idea

[Show `notes/backup-result.txt`.]

The technical name is a whole-disk image. The idea is simple. A disk is a row of bytes. This row is about 38 gigabytes, and about 6 gigabytes of it is used. Empty space is mostly zeros, so the archive on this PC is 2.8 gigabytes. The read took 306 seconds. The SHA-256 of the archive is in that note.

[Show `notes/restore.txt`, then run or replay this command.]

```bash
curl --resolve wordpress.multinomial.se:443:192.168.122.238 https://wordpress.multinomial.se/
```

Inside the VM, Apache is active and MySQL is active. WordPress still calls itself Website. `siteurl` and `home` are still `http://wordpress.multinomial.se`. There are 8 published posts and 1 published page. The page from the VM and the page from the live server have the same SHA-256. No WordPress setting was changed.

## The same idea, two more times

[Show the netplan MAC in `notes/server-inspect.txt`, then the `--network` lines in `scripts/restore-kvm.sh`.]

The copied netplan configures only the NIC whose MAC is `92:00:06:ba:88:20`. A new random MAC would not match that file, so the guest would not take an address. The VM is given the old MAC, and libvirt's DHCP gives it `192.168.122.238`. Same idea: keep the bytes that already describe the machine, and make the new hardware agree with them.

UEFI is that idea at the start of the disk. The script looks in the image for an EFI partition entry and boots with UEFI when it finds one. The firmware type was already in the bytes.

## Problems

[Show the "Problems and what fixed them" section of the README.]

The SSH keys already on this PC were rejected. The OpenSSH private key from the lab folder, saved as `~/.ssh/hetzner_lab` with mode 600, was accepted. That key is not in the repository.

The server has a second disk, 100 gigabytes, last used for older backup files. It is not mounted, and the site does not use it, so the image is only `/dev/sda`.

The first DHCP check aborted the restore script. `awk` closed the pipe from `virsh` early, and the shell treated that closed pipe as a crash. The VM was already running. The script now ignores that pipe close. The boot was checked with SSH and by fetching the page.

## Closing

[Show `virsh dominfo hetzner-restore`, with state `running`.]

A Hetzner backup stays inside Hetzner. A whole-disk image taken from root does not. This server now exists twice: the original in the cloud, and `hetzner-restore` on this PC, serving the same page.

Two things are worth doing differently later. A filesystem freeze, or a provider snapshot taken before the read, would shorten the five minutes the public site is down. And the task names VirtualBox as the restore target. This PC demonstrated KVM, because VirtualBox is not installed. The file is ready for that import.

One simplification, said out loud: a disk with LVM, or a database that cannot be stopped, needs a freeze or a snapshot before `dd` starts. The check afterwards is the same one used here. The file has to expand to the same number of bytes, and the machine has to boot.
