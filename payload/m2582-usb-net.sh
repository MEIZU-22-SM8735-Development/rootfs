#!/bin/sh
# M2582: give the gadget network interface an address under Arch.
#
# The gadget itself is created by the initramfs (/init runs
# /sbin/m2582-usb-gadget --ncm before handing over), so the interface already
# exists when systemd starts and only the address is missing. --net-up-only
# touches the netdevice alone, which is what is needed here: the configfs
# mount that created the gadget went away with the initramfs.
#
# Address 192.168.42.1/24; the host side is always 192.168.42.2
# (tools/net-up.sh). Use the network, not the serial console, to move files:
# the console does 5-10 KB/s, the gadget interface 35-42 MB/s.
exec /usr/local/sbin/m2582-usb-gadget --net-up-only
