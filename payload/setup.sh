#!/bin/bash
# M2582: one-time configuration of a freshly unpacked Arch root, run in a chroot.
#
# Usage (from the initramfs rescue shell, with the root unpacked and mounted at
# /mnt/diskroot -- install.sh does this):
#     chroot /mnt/diskroot /usr/bin/bash /root/arch-bringup/setup.sh
#
# It only edits configuration; nothing is installed, because the phone has no
# usable network at this point and pacman has no repository to talk to. Re-running
# it is safe: every step overwrites what it owns.
set -u

R=/root/arch-bringup
# Same console password as always: m2582
# (openssl passwd -6 -salt m2582arch m2582)
ROOT_HASH='$6$m2582arch$WJjEHuLIi6Ol66rE7TUvD2y8225.YBWBIPGTU9D2fsfZd.4ioE5Ez4xw/Dd2goexzs9OnWigxhUYuWSSuiPn6/'

say() { echo "  $*"; }

echo '== setup: identity and mounts'
echo m2582 >/etc/hostname
install -m 644 "$R/fstab" /etc/fstab
ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime

echo '== setup: root password'
before=$(awk -F: '$1 == "root" { print $2 }' /etc/shadow)
if [ "$before" = "$ROOT_HASH" ]; then
	say 'already the intended password, skipping'
else
	# Write back with cat, not mv: mv would replace the inode and lose /etc/shadow's
	# 0600 mode and root ownership.
	awk -F: -v h="$ROOT_HASH" 'BEGIN { OFS = ":" }
		$1 == "root" { $2 = h } { print }' /etc/shadow >/etc/shadow.new &&
		cat /etc/shadow.new >/etc/shadow && rm -f /etc/shadow.new
	chown root:root /etc/shadow && chmod 600 /etc/shadow
	say "rewritten: $(awk -F: '$1 == "root" { print $2 }' /etc/shadow | cut -c1-12)..."
fi

echo '== setup: serial console login (ttyGS0 = the USB gadget CDC ACM port)'
mkdir -p /etc/systemd/system/getty.target.wants
ln -sf /usr/lib/systemd/system/serial-getty@.service \
	/etc/systemd/system/getty.target.wants/serial-getty@ttyGS0.service

echo '== setup: USB gadget network (usb0 = 192.168.42.1/24)'
install -m 755 "$R/m2582-usb-net.sh" /usr/local/sbin/m2582-usb-net
install -m 644 "$R/m2582-usb-net.service" /etc/systemd/system/m2582-usb-net.service
mkdir -p /etc/systemd/system/multi-user.target.wants
ln -sf /etc/systemd/system/m2582-usb-net.service \
	/etc/systemd/system/multi-user.target.wants/m2582-usb-net.service

echo '== setup: system D-Bus (reuse systemd sockets and service activation)'
install -m 644 "$R/dbus.service" /etc/systemd/system/dbus.service
install -d -m 755 /etc/systemd/user
install -m 644 "$R/dbus-user.service" /etc/systemd/user/dbus.service
ln -sf /etc/systemd/system/dbus.service \
	/etc/systemd/system/multi-user.target.wants/dbus.service

# Boot straight into KDE through proper units, not an ad-hoc script.
# plasma-brightness sets the backlight to 150 (user limit is 320) after the
# session starts, because a brightness write before the panel has been prepared
# fails with -EINVAL.
sh "$R/m2582-user-setup.sh" "$R"
install -m 644 "$R/plasma-session.service" /etc/systemd/system/plasma-session.service
install -m 644 "$R/plasma-brightness.service" /etc/systemd/system/plasma-brightness.service
ln -sf /etc/systemd/system/plasma-session.service \
	/etc/systemd/system/multi-user.target.wants/plasma-session.service
ln -sf /etc/systemd/system/plasma-brightness.service \
	/etc/systemd/system/multi-user.target.wants/plasma-brightness.service
say 'plasma-session (KDE at boot) and plasma-brightness (backlight 150) enabled'

echo '== setup: stage 1 failure guard and boot-slot marking'
# arch-init-ok deletes /etc/arch-init-state once systemd reaches multi-user;
# without it stage 1 falls back to the login shell on the third boot.
install -m 644 "$R/arch-init-ok.service" /etc/systemd/system/arch-init-ok.service
ln -sf /etc/systemd/system/arch-init-ok.service \
	/etc/systemd/system/multi-user.target.wants/arch-init-ok.service
# m2582-boot-success runs qbootctl -m (installed by the initramfs) so ABL keeps
# the slot bootable instead of exhausting its retry counter.
install -m 644 "$R/m2582-boot-success.service" /etc/systemd/system/m2582-boot-success.service
ln -sf /etc/systemd/system/m2582-boot-success.service \
	/etc/systemd/system/multi-user.target.wants/m2582-boot-success.service
say 'arch-init-ok and m2582-boot-success enabled'

echo '== setup: Bluetooth factory address (read-only MZKV, no substitute address)'
install -m 755 "$R/m2582-factory-address.py" /usr/local/sbin/m2582-factory-address
install -d -m 755 /etc/systemd/system/bluetooth.service.d
install -m 644 "$R/bluetooth-factory-address.conf" \
	/etc/systemd/system/bluetooth.service.d/m2582-factory-address.conf

echo '== setup: pacman uses the system network directly (pass a proxy when needed)'
cp /etc/pacman.conf "/etc/pacman.conf.orig-$(date +%Y%m%d 2>/dev/null || echo bak)"
install -m 644 "$R/pacman.conf" /etc/pacman.conf
say 'the previous configuration is kept as /etc/pacman.conf.orig-*'

echo '== setup: pacman mirror (NJU)'
cat >/etc/pacman.d/mirrorlist <<'EOF'
Server = https://mirrors.nju.edu.cn/archlinuxarm/$arch/$repo
EOF
say 'mirror set to https://mirrors.nju.edu.cn/archlinuxarm/$arch/$repo'

echo '== setup: SSH for the ordinary desktop account (client keys installed per device)'
install -d -m 755 /etc/ssh/sshd_config.d
install -m 644 "$R/sshd-m2582.conf" /etc/ssh/sshd_config.d/10-m2582.conf
if command -v sshd >/dev/null 2>&1; then
	ssh-keygen -A
	sshd -t
	systemctl enable sshd.service
fi

echo '== setup: ADSP firmware (the backend of battery and charging)'
# It lives in the root filesystem, not the initramfs: 20 MB would not fit the
# boot partition, and it must not travel with the kernel. /init bind-mounts
# this directory on every boot before starting m2582-adsp.
if [ -d "$R/firmware/qcom/tuna" ]; then
	install -d -m 755 /lib/firmware/qcom/tuna
	cp -a "$R/firmware/qcom/tuna/." /lib/firmware/qcom/tuna/
	say "installed $(ls /lib/firmware/qcom/tuna | grep -c .) firmware files"
else
	say 'no ADSP firmware in the payload: battery and charging will not work'
fi

echo '== setup: stage 1 init'
# /sbin is a symlink to usr/bin in Arch, and /sbin/init really is
# /usr/bin/init -> ../lib/systemd/systemd, so that is the entry to replace.
# init-firstboot selects systemd or a login shell (see payload/init-firstboot).
# To go back to plain systemd (no fallback shell):
#   ln -sf ../lib/systemd/systemd /usr/bin/init
# which is only safe once systemd has been proven on this board.
chmod 755 "$R/init-firstboot"
ln -sf "$R/init-firstboot" /usr/bin/init
say "/usr/bin/init -> $(readlink /usr/bin/init)"

echo '== setup: machine-id'
if [ ! -s /etc/machine-id ]; then
	: >/etc/machine-id
	say 'empty machine-id in place, systemd fills it on first boot'
fi

echo '== setup: self-check'
fail=0
for p in /usr/lib/systemd/systemd /usr/bin/bash /usr/bin/agetty /usr/bin/pivot_root \
	/usr/bin/mount /usr/bin/umount /etc/passwd /etc/shadow /usr/bin/pacman \
	/usr/lib/systemd/system/serial-getty@.service \
	/etc/systemd/system/arch-init-ok.service \
	/etc/systemd/system/m2582-boot-success.service; do
	[ -e "$p" ] || { say "missing: $p"; fail=1; }
done
[ "$(readlink -f /usr/bin/init)" = "$R/init-firstboot" ] || { say '/usr/bin/init does not point at init-firstboot'; fail=1; }
say "os-release: $(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME")"
say "packages: $(ls /var/lib/pacman/local 2>/dev/null | wc -l)"
say "files: $(find / -xdev 2>/dev/null | wc -l)"
[ "$fail" = 0 ] && say 'all checks passed' || { echo '== setup: items missing, see above'; exit 1; }
