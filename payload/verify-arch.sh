#!/bin/sh
# M2582: post-install criteria check for Arch. Read-only, changes nothing.
#
# Usage: sh /root/arch-bringup/verify-arch.sh (or /usr/local/bin/verify-arch)
# Every item prints the actual value next to what is expected, and anything
# unexpected is marked with !!, so it is obvious at which level the system
# stopped working (README.md: every level needs a number you can read).
set -u

ok() { printf '  [ok] %-22s %s\n' "$1" "$2"; }
bad() { printf '  [!!] %-22s %s\n' "$1" "$2"; }

echo '===== 1. which build is this ====='
stamp=$(tr ' ' '\n' </proc/cmdline 2>/dev/null | sed -n 's/^meizu.build=//p')
echo "  build stamp: ${stamp:-<none>}"
echo "  cmdline    : $(cat /proc/cmdline 2>/dev/null)"

echo '===== 2. root filesystem ====='
root=$(findmnt -no SOURCE,FSTYPE,SIZE,USED,AVAIL / 2>/dev/null || mount | sed -n 's/^\([^ ]*\) on \/ .*/\1/p')
echo "  / = $root"
case "$(findmnt -no FSTYPE / 2>/dev/null)" in
ext4) ok 'root filesystem' 'ext4' ;;
*) bad 'root filesystem' 'not ext4' ;;
esac
if [ -f /etc/os-release ]; then
	. /etc/os-release
	case "$ID" in
	arch* | archarm) ok 'distribution' "$PRETTY_NAME" ;;
	*) bad 'distribution' "$PRETTY_NAME (not Arch)" ;;
	esac
fi

echo '===== 3. PID 1 and systemd ====='
echo "  pid1 = $(cat /proc/1/comm 2>/dev/null)"
case "$(cat /proc/1/comm 2>/dev/null)" in
systemd | init) ok 'PID 1' "$(cat /proc/1/comm)" ;;
*) bad 'PID 1' "$(cat /proc/1/comm) -- still in stage 1 init" ;;
esac
if command -v systemctl >/dev/null 2>&1; then
	state=$(systemctl is-system-running 2>/dev/null)
	echo "  systemd state: ${state:-?} (degraded is normal: this board has no audio codec yet)"
fi
# Whether the root was really pivoted: in a chroot systemd cannot make / a mount
# point.
if [ "$(findmnt -no TARGET / 2>/dev/null)" = '/' ]; then
	ok 'pivot_root' '/ is a real mount point'
else
	bad 'pivot_root' '/ is not a mount point -- still in a chroot'
fi

echo '===== 4. network (usb0 192.168.42.1/24) ====='
if [ -e /sys/class/net/usb0 ]; then
	ok 'usb0' "$(ip -br addr show usb0 2>/dev/null)"
	ping -c1 -W2 192.168.42.2 >/dev/null 2>&1 &&
		ok 'host reachable' '192.168.42.2' || bad 'host reachable' 'no reply (run net-up.sh up on the host)'
else
	bad 'usb0' 'no interface (was the gadget created?)'
fi

echo '===== 5. display and touch ====='
[ -e /dev/dri/card0 ] && ok 'DRM' "$(cat /sys/class/drm/card0/device/uevent 2>/dev/null | sed -n 's/^DRIVER=//p')" ||
	bad 'DRM' 'no /dev/dri/card0'
bl=/sys/class/backlight/ae94000.dsi.0/brightness
if [ -e "$bl" ]; then
	v=$(cat "$bl")
	if [ "$v" -le 320 ]; then ok 'backlight' "$v / $(cat /sys/class/backlight/ae94000.dsi.0/max_brightness)"; else
		bad 'backlight' "$v -- above the 320 limit"
	fi
else
	bad 'backlight' 'no ae94000.dsi.0'
fi
n=$(ls /dev/input/event* 2>/dev/null | wc -l)
[ "$n" -ge 2 ] && ok 'input devices' "$n event nodes" || bad 'input devices' "only $n"
grep -q . /sys/kernel/debug/dri/0/state 2>/dev/null && ok 'debugfs dri' 'readable' ||
	echo '  (debugfs not mounted: mount -t debugfs none /sys/kernel/debug)'

echo '===== 6. GPU (the decisive check: it must not be llvmpipe) ====='
if command -v eglinfo >/dev/null 2>&1; then
	eglinfo -B 2>/dev/null | grep -iE 'renderer|vendor' | head -4
elif [ -x /usr/local/bin/eglprobe ]; then
	/usr/local/bin/eglprobe 2>&1 | grep -E 'GL_VENDOR|GL_RENDERER|VERDICT'
else
	bad 'GPU probe' 'neither eglinfo nor eglprobe is installed'
fi
grep -E '^drm' /proc/interrupts 2>/dev/null | head -3

echo '===== 7. board features ====='
echo "  temperatures: $(for z in /sys/class/thermal/thermal_zone*/temp; do printf '%s ' "$(($(cat "$z" 2>/dev/null || echo 0) / 1000))"; done)C"
for f in /sys/class/power_supply/*/capacity; do [ -e "$f" ] && echo "  battery: $(cat "$f")%"; done
[ -e /sys/class/thermal/cooling_device0/cur_state ] &&
	echo "  thermal cooling devices: $(ls -d /sys/class/thermal/cooling_device* | wc -l)"
[ -e /sys/class/remoteproc/remoteproc0/state ] &&
	echo "  ADSP: $(cat /sys/class/remoteproc/remoteproc0/state)" ||
	echo '  ADSP: no remoteproc (is the adsp feature enabled?)'

echo '===== 8. pacman ====='
if command -v pacman >/dev/null 2>&1; then
	echo "  packages: $(pacman -Q 2>/dev/null | wc -l)"
	echo "  plasma  : $(pacman -Q plasma-desktop plasma-workspace kwin 2>/dev/null | tr '\n' ' ')"
fi
