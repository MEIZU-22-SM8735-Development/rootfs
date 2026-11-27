#!/bin/sh
set -eu
R=${1:-/root/arch-bringup}
getent passwd M2582 >/dev/null || useradd -m -U -s /bin/bash -G wheel M2582
usermod -aG wheel M2582
USER_HASH='$6$pttAFmftAwZUjf.G$CWT6ramCM5n/t3MJblNSouXQjQ2mVj2YFv6BVASqwP23pP6X8WdSvuHq.rnwCQteRLQO6Sh5KHBzgr6zDSjBc.'
# Set the initial password only once; preserve subsequent user changes.
if [ ! -e /var/lib/m2582-user-created ]; then
    usermod -p "$USER_HASH" M2582
    touch /var/lib/m2582-user-created
fi
install -d -m 750 /etc/sudoers.d
uid=$(id -u M2582)
# Uppercase names are parsed as aliases by sudoers; use the resolved user ID.
printf '#%s ALL=(ALL:ALL) ALL\n' "$uid" > /etc/sudoers.d/90-m2582
chmod 440 /etc/sudoers.d/90-m2582
visudo -cf /etc/sudoers.d/90-m2582
install -d -o M2582 -g M2582 /home/M2582/.config
for config in kwinrc kdeglobals powerdevilrc plasma-org.kde.plasma.desktop-appletsrc kscreenlockerrc; do
    if [ -f "/root/.config/$config" ] && [ ! -e "/home/M2582/.config/$config" ]; then
        install -o M2582 -g M2582 -m 600 "/root/.config/$config" "/home/M2582/.config/$config"
    fi
done
sed "s/@SESSION_UID@/$uid/g" "$R/plasma-session.service" > /etc/systemd/system/plasma-session.service
systemctl --global enable pipewire.socket pipewire-pulse.socket wireplumber.service
if [ -d /run/systemd/system ]; then
    systemctl daemon-reload
fi
