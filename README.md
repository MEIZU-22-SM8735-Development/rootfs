# Meizu 22 (M2582 / SM8735) -- Arch Linux ARM root filesystem

This repository delivers the user space for mainline Linux on the **Meizu 22**
(model M2582, Qualcomm SM8735 "tuna"): the Arch Linux ARM root filesystem as a
newc cpio archive, the two boot images that go with it, and the scripts that
build and install both.

**One system only.** The phone no longer dual-boots. Android is not supported,
its data partition is wiped on purpose (see [wipe-android.sh](wipe-android.sh)),
and the Arch root partition later grows into the freed space. Everything that is
needed to put a phone back to Android is a stock factory image set and is not
part of this project.

Kernel, device tree and driver work lives in the sibling **linux** repository,
build and pack tooling in **tools**, vendor firmware blobs in **firmware**. This
repository only owns the user space: what is installed, how it is installed, and
the two artifacts that carry it (`*.cpio.gz` and the boot images).

## Contents

| Path | What it is |
|---|---|
| `fetch-rootfs.sh` | host: download and sha256-verify the two upstream inputs (ALARM rootfs tarball, Mesa source) |
| `prepare.sh` | host: append `payload/`, the Mesa source and the ADSP firmware, emit `ArchLinuxARM-aarch64-latest.cpio.gz` |
| `build-images.sh` | host: build the rescue and the normal boot image from the kernel tree |
| `repartition.sh` | phone, rescue shell: put the GPT into the layout this project needs (adopt a stock phone, drop the data partition) |
| `install.sh` | phone, rescue shell: format the partition named `linux` and stream the archive into it |
| `wipe-android.sh` | phone, rescue shell: destroy and drop the Android data partition (requires `--yes`) |
| `serve-proxy.py` | host: HTTP forward proxy so the phone can reach package mirrors over USB |
| `pacman-alarm.conf` | host: pacman configuration to *download* aarch64 packages on an x86_64 machine |
| `payload/` | the files installed into the root filesystem under `/root/arch-bringup` |
| `tools/mkcpio.py`, `tools/mkrootfs-cpio.sh` | the tar.gz -> newc cpio conversion |
| `mesa/` | the Adreno 825 patch for Mesa 26.2.6 and the script that generates it |
| `audio/` | DisplayPort audio topology source, UCM and WirePlumber configuration |

`downloads/` (host build products) and `firmware/` are generated or fetched and
are ignored by git; see [.gitignore](.gitignore).

## 1. Requirements

**Host** (x86_64 Linux; the commands below assume an Arch-like system):

* `python3`, `curl`, `gzip`, `xz`, `sha256sum`
* `cpio` and `fakeroot` -- needed to record root-owned files in the archive
* `libarchive` (`bsdtar`) -- only for the informational listing of the tarball
* `android-tools` (`fastboot`) -- to flash the boot images
* about 8 GiB of free disk space in `downloads/` for the unpack and the cpio

**Sibling repositories**, cloned side by side because the scripts refer to them
as `../<name>`:

```
meizu22/
|-- linux/      kernel tree (defconfig, drivers, device trees)
|-- tools/      build-kernel.sh, pack-boot.py, console and file-transfer tools
|-- firmware/   vendor firmware blobs (adsp-fw/ is used by prepare.sh)
|-- initramfs/  /init, build-initramfs.py and the static /sbin/gpt-tool
`-- rootfs/     this repository
```

`build-images.sh` needs `tools/build-kernel.sh` and `tools/pack-boot.py`;
`prepare.sh` needs `firmware/adsp-fw/` (`FIRMWARE_DIR=`) and reads the rescue
shell's applet list and `/init` from `initramfs/` (`INITRAMFS_DIR=`) for an
advisory cross-check. All of them fail with an explicit message when a sibling
is missing. The kernel toolchain requirements (clang/LLD by default) are
documented in that repository.

The GPT helper `gpt-tool` used by `repartition.sh` and `wipe-android.sh` is part
of the initramfs (`/sbin/gpt-tool`); flash a rescue image built from a current
initramfs repository, or point `GPT_TOOL=` at a copy.

**Phone:**

* bootloader unlocked and verification disabled. The images built here keep the
  stock AVB header but cannot carry the vendor signature, so `vbmeta` must have
  `--disable-verity --disable-verification` set.
* USB data cable; the phone exposes one USB port that is either the serial
  console (`/dev/ttyACM0`) or fastboot, never both at once.
* your own stock `boot.img` of the same firmware (`OEM_BOOT=`). It is used only
  as the AVB header/footer donor for `pack-boot.py`.

## 2. Disk layout

After `repartition.sh` (step 5.3) the layout is:

| Partition | GPT name | Contents |
|---|---|---|
| `/dev/sda24` | `linux` | Arch Linux ARM root filesystem (ext4), the target of `install.sh` |
| `/dev/sda25` | `userdata` | the old Android `/data`; deleted by `repartition.sh --wipe-userdata` or wiped by `wipe-android.sh` |

Before any of that there are two possible starting points: a dual layout from a
previous install (`sda24` = `linux`, `sda25` = `userdata`) or a stock phone
(`sda24` = `userdata`, no `sda25`). `repartition.sh` reports which one it is and
performs the one rename or delete that is needed.

The initramfs `/init` finds the root filesystem by looking for the GPT partition
whose *partition name* is `linux`; it never hard-codes a device node. `install.sh`
does the same and **refuses to format anything whose `PARTNAME` is not exactly
`linux`**. Formatting `userdata` by mistake is how the Arch root used to be
destroyed, so that check is a hard requirement, not a warning.

`/etc/fstab` refers to `PARTLABEL=linux` for the same reason: the partition can
be renumbered while its name stays.

## 3. Why the root filesystem is not a disk image

Three measurements, all on this board (details in the development notes):

1. **A 2 GB ext4 image cannot be flashed.** `fastboot flash userdata` reports
   `sparse 1/1 (10252 KB)` and then `Invalid sparse file format at header magic`;
   only the 512 MB image went in whole. The write is silently incomplete.
2. **Large FILL-encoded images stall the bootloader.** ABL answers `OKAY` and then
   writes zeros in the background at tens of MB/s, for hours, while later
   fastboot commands queue up or stop answering.
3. **The initramfs BusyBox has no `tar`.** It has `cpio`, `gzip` and `wget`,
   nothing else.

So the root filesystem is delivered as a **newc cpio.gz** and unpacked on the
phone: `wget | gzip -dc | cpio -i` straight into a filesystem made on the device.
Only the ~96 MB boot partitions go through fastboot.

## 4. Build everything (host)

### 4.1 Fetch the upstream inputs

```sh
sh fetch-rootfs.sh            # downloads what is missing, then verifies both
sh fetch-rootfs.sh --check    # verify only, never opens a socket
```

Both files are pinned by sha256 (`ArchLinuxARM-aarch64-latest.tar.gz` and
`mesa-26.2.6.tar.xz`); a mismatch stops with the expected and the actual digest.
`ROOTFS_URL` / `ROOTFS_SHA256` / `MESA_URL` / `MESA_SHA256` override the pin,
`PROXY=` selects a proxy (default `http://127.0.0.1:20171`, empty means direct)
and `DOWNLOADS=` moves the download directory.

### 4.2 Build the root filesystem archive

```sh
sh prepare.sh                 # about 3 minutes, about 2.1 GB temporary
```

Output in `downloads/`:

* `ArchLinuxARM-aarch64-latest.cpio.gz` -- ~950 MB, the whole root filesystem
  plus `payload/` under `/root/arch-bringup`, plus the Mesa source and the ADSP
  firmware
* `install.sh`, `wipe-android.sh`, `mke2fs.conf`, `verify-arch.sh`,
  `build-mesa.sh`, `m2582-kde` -- the files the rescue shell fetches with `wget`

The archive has to contain one inode per path (BusyBox `cpio` does not restore
hard links) and must end with a single `TRAILER!!!` entry, which is why
`tools/mkrootfs-cpio.sh` and `tools/mkcpio.py` exist instead of a one-line
`bsdtar --format=newc`.

`--skip-firmware` builds without `firmware/adsp-fw/`; the phone then boots but
cannot report battery state or take part in charging.

An advisory step cross-checks the device-side scripts against the sibling
initramfs repository: the rescue shell is BusyBox with a hand-picked applet
list, and a command that is missing there fails silently at install time. Point
`INITRAMFS_DIR=` at that checkout (default `../initramfs`); without it the check
is skipped with a note.

### 4.3 Build the two boot images

```sh
OEM_BOOT=/path/to/your/stock-boot.img sh build-images.sh
```

| Image | Command line difference | Purpose |
|---|---|---|
| `downloads/ARCH-RESCUE.img` | carries `m2582.rootfs=none` | boots into the initramfs rescue shell |
| `downloads/ARCH-NORMAL.img` | does not | mounts the Arch root filesystem |

Both are the same kernel and initramfs; only the baked-in command line differs,
because `CONFIG_CMDLINE_FORCE=y` makes the command line part of `Image`. The
script checks that the flag ended up in the rescue image and *did not* end up in
the normal one -- flashing the wrong one of the two is the classic mistake here.

`--no-kernel` skips the two kernel builds and only re-packs the existing one.

## 5. Install (phone)

### 5.1 Flash the rescue image

```sh
# from the running system: leave for fastboot
python3 ../tools/console.py --password m2582 --timeout 12 \
        --cmd 'sync && /usr/local/bin/m2582-reboot bootloader'
until timeout 3 fastboot devices | grep -q .; do :; done

fastboot flash boot_a downloads/ARCH-RESCUE.img
fastboot flash boot_b downloads/ARCH-RESCUE.img
fastboot reboot
```

**Criterion:** the serial console shows `rescue: no usable distro root on
/dev/sda24` (or `distro root: skipped (m2582.rootfs=none)`), then
`rescue: usb0 is up at 192.168.42.1/24`, then a `#` prompt. Nothing is mounted
in this mode, which is exactly why the wipe and the format happen here. Also
check that the image carries the GPT helper used in step 5.3: `ls -l
/sbin/gpt-tool`.

### 5.2 Host networking and the two services

```sh
sudo sh ../tools/net-up.sh up                    # host usb0 = 192.168.42.2/24
python3 -m http.server 8000 --bind 0.0.0.0 \
        --directory downloads &                  # the phone fetches from :8000
python3 serve-proxy.py &                         # :3128 -> host proxy, for pacman
```

**Criterion:** `ping -c2 192.168.42.1` answers on the host.

### 5.3 Prepare the partition table (once per phone)

Two starting points exist, and they need different repairs:

| Layout | How it looks | What to run |
|---|---|---|
| dual layout (previous installs) | `sda24` = `linux`, `sda25` = `userdata` | `repartition.sh` to check, `--wipe-userdata` to drop `sda25` |
| stock phone (never ran Linux) | `sda24` = `userdata`, no `sda25` | `repartition.sh --adopt-userdata` |

```sh
# in the rescue shell
wget -q http://192.168.42.2:8000/repartition.sh -O /tmp/repartition.sh
sh /tmp/repartition.sh                     # read-only report of the layout
sh /tmp/repartition.sh --adopt-userdata    # stock phone: rename sda24 to linux
sh /tmp/repartition.sh --wipe-userdata     # dual layout: delete sda25
```

The GPT is edited with the static `gpt-tool` that the initramfs carries at
`/sbin/gpt-tool` (`list`, `rename`, `delete`); the rescue shell has no
`sgdisk`. The script prints the table before and after, only ever touches
partitions 24 and 25, and needs an explicit flag for every change. It re-reads
the table afterwards with `blockdev --rereadpt` and tells you if the kernel
still shows the old names (then reboot into the rescue image once and re-run).

`--adopt-userdata` only renames, so the contents of partition 24 survive it;
`install.sh` formats that partition in step 5.5, so a stock phone loses its
Android data there -- which is the whole point of adopting it, since this
project has no Android.

### 5.4 Retire the Android data partition (optional, but it is the single-system decision)

If you also want the old data destroyed rather than merely unreferenced (and to
free the partition slot in the GPT), use the heavier variant:

```sh
# in the rescue shell
wget -q http://192.168.42.2:8000/wipe-android.sh -O /tmp/wipe-android.sh
sh /tmp/wipe-android.sh --dry-run       # show the target and the plan
sh /tmp/wipe-android.sh --yes           # wipefs + zero head/tail 16 MiB + gpt-tool delete
```

| Step | Command | Why |
|---|---|---|
| 1 | `wipefs -a` (when util-linux is around) | drop the filesystem signature |
| 2 | `dd` 16 MiB at the start and at the end | superblock and backup superblocks gone |
| 3 | `gpt-tool delete /dev/sda 25` | frees the space for the linux partition |
| 4 | printed `sgdisk` + `resize2fs` | grow the root filesystem, done later inside Arch (step 5.8) |

The script only accepts the partition whose `PARTNAME` is `userdata` **and whose
number is 25**, refuses a mounted partition, and does nothing without `--yes`.
`repartition.sh --wipe-userdata` is the same GPT change without the data
destruction; pick one of the two, in either order, before `install.sh`.

**This destroys the Android data partition and everything on it. There is no
Android in this project and no rollback that keeps data.**


### 5.5 Create the root filesystem

```sh
# in the rescue shell
wget -q http://192.168.42.2:8000/install.sh -O /tmp/install.sh
sh /tmp/install.sh --dry-run      # resolve the target, print every command
sh /tmp/install.sh                # format and unpack
```

What it does, with the criterion for each step:

| Step | Action | Criterion |
|---|---|---|
| 0 | find the partition named `linux`, refuse anything else, refuse if mounted | prints device, size, label |
| 1 | fetch `mke2fs.conf` from `BASE_URL` (also the network check) | byte count |
| 2 | `mke2fs -t ext4 -L archlinux`, lazy inode-table init | `mke2fs returned 0`; whole-partition format takes seconds |
| 3 | mount at `/mnt/diskroot` | `df` line |
| 4 | `wget \| gzip -dc \| cpio -i` | `cpio rc=0`, used/free space |
| 5 | check systemd, bash and the payload are there | os-release, package count |
| 6 | `chroot ... /root/arch-bringup/setup.sh` | `all checks passed` |
| 7 | `sync`, unmount, `sync` | no error |

`SIZE=all` (the default) formats the whole partition; `--size 16G` formats only
part of it, leaving room to grow later. Unpacking writes about 2.1 GB to UFS and
takes one to three minutes; the console is silent during it because neither
`wget` nor `cpio` prints progress.

### 5.6 Flash the normal image and boot

```sh
# in the rescue shell
/usr/bin/m2582-reboot bootloader
# on the host
fastboot flash boot_a downloads/ARCH-NORMAL.img
fastboot flash boot_b downloads/ARCH-NORMAL.img
fastboot reboot
```

Power the phone off and on again for this first boot: a warm reboot also works
on current builds, but a cold boot reinitialises the bootloader's display stack
and removes one variable from the first-boot check.

**Criterion:** `/init` reports `distro root: using persistent rootfs on
/dev/sda24`, stage 1 prints `arch-init: stage 1 start`, and `m2582 login:`
appears on the serial console (root, password `m2582`).

### 5.7 First boot checks, then hand over to systemd

Stage 1 deliberately boots to a root shell instead of straight to systemd: if
systemd dies as PID 1 there is no second entry point on this board.

```sh
/usr/local/bin/verify-arch       # or sh /root/arch-bringup/verify-arch.sh
dmesg | grep -c 'arch-init'     # stage 1 messages

# once the checks below look sane, enable the real thing
echo systemd > /etc/arch-init-systemd
reboot
```

**Criterion:** `cat /proc/1/comm` is `systemd`, `systemctl is-system-running`
prints something (`degraded` is expected: this board still has no audio codec and
no camera), and `systemctl status serial-getty@ttyGS0` is `active`.

The hand-over is guarded: `/etc/arch-init-state` counts consecutive attempts and
stage 1 returns to the shell after two that never reached multi-user.
`arch-init-ok.service` deletes the counter once systemd is up, so a working
system never trips the guard. To inspect stage 1 again, delete
`/etc/arch-init-systemd` and reboot; nothing has to be reflashed, `/usr/bin/init`
is a symlink.

### 5.8 Network, mirror and full upgrade (before installing anything)

The root filesystem is an ALARM snapshot: the repositories have moved on, so
**run a full upgrade before adding packages**. Installing single packages on
top of the snapshot is a partial upgrade and breaks shared libraries (the
usual symptom is `wpa_supplicant: libssl.so.4: cannot open shared object file`).

Point pacman at the NJU mirror:

```sh
printf 'Server = https://mirrors.nju.edu.cn/archlinuxarm/$arch/$repo\n' \
    > /etc/pacman.d/mirrorlist
```

Then bring up one network path and upgrade:

* USB proxy: `usb0` at 192.168.42.1, `serve-proxy.py` on the host, then
  `export http_proxy=http://192.168.42.2:3128 https_proxy=http://192.168.42.2:3128`
  and `pacman -Syu --noconfirm`.
* WiFi: install `networkmanager wpa_supplicant` through the USB proxy first (the
  base image has neither), `systemctl enable --now NetworkManager`, join the
  network with `nmcli`, then `pacman -Syu --noconfirm` without the proxy.

`kde-install.sh` uses the USB proxy when it answers and otherwise a working
WiFi default route.

### 5.9 Grow the root filesystem into the freed space

After `wipe-android.sh`, inside Arch:

```sh
pacman -S --needed gptfdisk                  # sgdisk
sgdisk -d 25 -d 24 \
       -n 24:<start sector of sda24>:0 -t 24:8300 -c 24:linux /dev/sda
partprobe /dev/sda                           # or reboot
e2fsck -f /dev/sda24                         # the filesystem must be clean
resize2fs /dev/sda24
df -h /
```

`wipe-android.sh` prints the same commands with the actual start sector filled
in. Re-creating the partition at the same start sector keeps the filesystem
intact, and keeping the name `linux` is what makes the initramfs and `fstab`
find it again. Stop at the first command that fails.

### 5.10 Desktop (KDE Plasma)

Prerequisites: systemd is running and one network path works (the USB proxy or
WiFi, see 5.8), with the system already fully upgraded.

```sh
sh /root/arch-bringup/kde-install.sh
```

Installs `plasma-meta`, `konsole`, fonts, PipeWire, NetworkManager and the Mesa
build dependencies: roughly 1.5-2 GB through the USB link, 30-60 minutes.
`setup.sh` has already enabled `plasma-session.service`, so the desktop starts on
the next boot as the ordinary user `M2582` (initial password `123`, `sudo` for
system changes). Change both passwords -- they are documented here, not secret.

**Criterion:** `pacman -Q plasma-desktop plasma-workspace kwin` lists three
versions; `cat /proc/1/comm` is `systemd`; the panel shows a desktop instead of
staying dark.

### 5.11 Mesa: the GPU needs its own build

`build-mesa.sh` installs `llvm` itself: Mesa's llvmpipe fallback needs LLVM
even with `-Dllvm=enabled`, and without it meson stops with `LLVMPipe Gallium
driver requires LLVM`. The same applies if you build by hand.

ALARM's `mesa 1:26.2.6-1` has **no Adreno 825** in its device table (its
`libgallium` only mentions 704/810/829/830/840/X2-85/X2-90). `fd_dev_info()`
rejects this part (chip id `0xffff44030020`) and the loader silently falls back
to llvmpipe: EGL comes up, the frame rate looks plausible, and nothing runs on
the GPU.

```sh
sh /root/arch-bringup/build-mesa.sh           # about 10-20 minutes on 8 cores
sh /root/arch-bringup/build-mesa.sh --check   # only verify the patch applies
```

The patch (`mesa/mesa-a825-26.2.6.patch`, generated by
`mesa/gen-mesa-patch.py`) makes three changes: it adds the A825 device entry
with both of its reported ids, it advertises only `DRM_FORMAT_MOD_LINEAR`
(UBWC/TILED3 render garbled on this board's display path and kwin allocates
whatever is advertised), and it keeps exported buffers consistent with that
list.

**Criterion:** the renderer reports `freedreno` / `Adreno (TM) 825`.
`llvmpipe` means the patch did not take effect. Any later `pacman -Syu` that
updates mesa overwrites this build; re-run the script.

### 5.12 DisplayPort audio (optional)

See [audio/README.md](audio/README.md): the UCM and WirePlumber configuration,
and how to regenerate the topology binary, which is a build product and is not
stored here.

## 6. Criteria at a glance

| Check | Command | Expected |
|---|---|---|
| which build is running | `grep -o 'meizu.build=[0-9-]*' /proc/cmdline` | the stamp printed by the build |
| root partition name | `sed -n 's/^PARTNAME=//p' /sys/block/sda/sda24/uevent` | `linux` |
| rescue shell has the GPT helper | `ls -l /sbin/gpt-tool` (in rescue mode) | present and executable |
| root filesystem | `findmnt -no SOURCE,FSTYPE,SIZE /` | `/dev/sda24 ext4`, the size you formatted |
| distribution | `. /etc/os-release; echo $PRETTY_NAME` | `Arch Linux ARM` |
| PID 1 | `cat /proc/1/comm` | stage 1 script first, `systemd` after the hand-over |
| pivot | `findmnt -no TARGET /` | `/` |
| systemd | `systemctl is-system-running` | `running` or `degraded` |
| serial getty | `systemctl status serial-getty@ttyGS0` | `active` |
| USB network | `ip -br addr show usb0` | `192.168.42.1/24` |
| boot slot marker | `systemctl status m2582-boot-success` | `active`; ABL's retry counter stays reset |
| GPU | renderer string | `Adreno (TM) 825`, never llvmpipe |
| packages | `pacman -Q \| wc -l` | ~140 before KDE, ~1200 after |
| backlight | `cat /sys/class/backlight/ae94000.dsi.0/brightness` | at most 320 |

## 7. Troubleshooting

| Symptom | First thing to check |
|---|---|
| no `m2582 login:` after flashing the normal image | was `ARCH-NORMAL.img` flashed to both slots, and does it *not* contain `m2582.rootfs=none`? |
| rescue image lands in a normal boot | `strings downloads/ARCH-RESCUE.img \| grep m2582.rootfs=none` |
| `install.sh` refuses | `PARTNAME` is not `linux`; on a stock phone run `repartition.sh --adopt-userdata` first |
| `repartition.sh` says the GPT helper is missing | flash the rescue image built from a current initramfs repository (`/sbin/gpt-tool`), or set `GPT_TOOL=` |
| after `repartition.sh` the old name is still there | the kernel kept the old table: `blockdev --rereadpt /dev/sda`, or reboot into the rescue image and re-run |
| `wget` fails in the rescue shell | host `http.server` on `:8000`, `usb0` up on both sides |
| unpack fails with `cpio rc != 0` | the archive was not built by `prepare.sh` (hard links or a missing payload) |
| systemd never comes up | stage 1 falls back to the shell after two attempts; delete `/etc/arch-init-systemd` to stay there |
| black panel after a reboot | cold-boot once; check `card0-DSI-1/enabled` and the backlight before suspecting the panel |
| GPU reports llvmpipe | `build-mesa.sh` was not run, or a later `pacman -Syu` replaced it |
| Bluetooth reports a random address | `m2582-factory-address` reads the factory record; a missing `mzkv` partition means the vendor record is gone |

## 8. What this repository does not contain

* **No kernel.** The kernel, drivers and device trees are in the sibling **linux**
  repository; `build-images.sh` only calls its tooling.
* **No firmware blobs.** Vendor firmware lives in the sibling **firmware**
  repository (and the blobs belong to their owners, see its `NOTICE.md`).
  `prepare.sh` copies `firmware/adsp-fw/` into the archive.
* **No pre-built images or archives.** Everything in `downloads/` is generated
  by the three host scripts and ignored by git.
* **No Android support.** See section 5.4.
