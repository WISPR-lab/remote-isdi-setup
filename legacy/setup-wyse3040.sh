#!/usr/bin/env bash
set -Eeuo pipefail
trap 'echo "ERROR at line $LINENO. Check output; do not reboot if dracut failed." >&2' ERR
export DEBIAN_FRONTEND=noninteractive
if (( EUID != 0 )); then echo 'Run: sudo bash setup-wyse3040.sh' >&2; exit 1; fi
LOG=/var/log/wyse3040-setup.log
exec > >(tee -a "$LOG") 2>&1
printf '\n=== Wyse 3040 setup: %s ===\n' "$(date -Is)"

# Never switch the renderer for an active Wi-Fi SSH connection.
apt-get update
apt-get install -y --no-install-recommends \
 ca-certificates curl wget git nano openssh-server \
 python3 python3-venv python3-pip \
 usbmuxd libimobiledevice-utils usbutils adb \
 network-manager dnsmasq-base iw \
 iproute2 iputils-ping iperf3 file jq rsync parted e2fsprogs openssl
systemctl enable --now ssh
systemctl enable --now NetworkManager
systemctl start usbmuxd || true  # usbmuxd is usually socket/device activated

mkdir -p /opt/phone-gateway
if [[ ! -x /opt/phone-gateway/venv/bin/python ]]; then
 python3 -m venv /opt/phone-gateway/venv
fi
/opt/phone-gateway/venv/bin/python -m pip install --no-cache-dir \
 pymobiledevice3 fastapi 'uvicorn[standard]' pillow websockets

if ! command -v tailscale >/dev/null 2>&1; then
 curl -fsSL https://tailscale.com/install.sh | sh
fi
systemctl enable --now tailscaled
# Do not enroll this golden image in a tailnet.

printf 'blacklist ipheth\n' > /etc/modprobe.d/blacklist-ipheth.conf
mkdir -p /etc/dracut.conf.d
printf 'force_drivers+=" mmc_block sdhci sdhci_pci sdhci_acpi "\n' > /etc/dracut.conf.d/wyse-emmc.conf
# Ensure both config changes are reflected in the boot image.
if ! command -v dracut >/dev/null 2>&1; then
 echo 'ERROR: dracut not found. Aborting before cleanup.' >&2; exit 1
fi
dracut --force
if ! lsinitrd | grep -Eq 'mmc_block|sdhci'; then
 echo 'ERROR: eMMC modules not found in initramfs. Do not reboot.' >&2; exit 1
fi

# Optional storage stacks: simulate only, to avoid dangerous removals.
echo '=== OPTIONAL PACKAGE REMOVAL PREVIEW (not applied) ==='
apt-get -s purge bcache-tools btrfs-progs lvm2 mdadm multipath-tools open-iscsi snapd xfsprogs || true
echo '=== AUTOREMOVE PREVIEW (not applied) ==='
apt-get -s autoremove --purge || true

apt-get clean
journalctl --vacuum-size=50M || true

echo '=== STORAGE ==='
df -h /
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS
echo '=== MEMORY / SWAP ==='
free -h
swapon --show || true
echo '=== NETWORK ==='
nmcli device status || true
echo '=== SERVICES ==='
systemctl is-active ssh tailscaled NetworkManager || true
echo '=== PYTHON ==='
/opt/phone-gateway/venv/bin/python -m pip show pymobiledevice3 fastapi uvicorn | grep -E '^(Name|Version):' || true
echo '=== EMMC CONFIG ==='
cat /etc/dracut.conf.d/wyse-emmc.conf
echo '=== DONE ==='
echo "Log: $LOG"
echo 'Reboot only after reviewing the output. Wi-Fi renderer and Tailscale enrollment unchanged.'
