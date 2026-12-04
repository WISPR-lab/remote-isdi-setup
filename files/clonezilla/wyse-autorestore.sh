#!/bin/bash
# Unattended restore of the clinic Wyse golden image onto the box's eMMC.
# Started by the default "AUTO-RESTORE" boot entry on this Clonezilla USB
# (ocs_live_run in boot/grub/grub.cfg and syslinux/syslinux.cfg).
#
# Safety checks before anything is written:
#   - the machine must be a Wyse 3040 (DMI product name),
#   - there must be exactly one eMMC disk,
#   - a 15 s countdown that any key cancels.
# Any failed check drops to a shell without touching the disk.
#
# It also checks for Wi-Fi (the Marvell SDIO card, or a USB adapter) and shows the result, and after a
# successful restore makes the restored system load the eMMC and Wi-Fi drivers at
# boot and records the hardware check in /var/log/wyse-restore.log on the box.

IMG=wyse-golden-remote-clinic-20261129-img
COUNTDOWN=15
MARVELL=0x02df   # SDIO vendor ID of the Wyse 3040's Wi-Fi card

[ "$(id -u)" -eq 0 ] || exec sudo bash "$0" "$@"

REPORT=/tmp/wyse-restore-report.txt
: >"$REPORT"
note() { echo "$*" | tee -a "$REPORT"; }

stop() {
  echo
  echo "=================================================================="
  echo " AUTO-RESTORE STOPPED: $*"
  echo "=================================================================="
  echo " Type 'ocs-live-general' for the normal Clonezilla menu,"
  echo " or 'poweroff' to shut down."
  exec /bin/bash -l
}

# Where live-boot mounted this USB stick.
MED=
for d in /run/live/medium /lib/live/mount/medium; do
  [ -d "$d/$IMG" ] && { MED=$d; break; }
done
[ -n "$MED" ] || stop "image $IMG not found on the USB stick. Nothing was written."

product=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
case "$product" in
  *3040*) ;;
  *) stop "this machine is '$product', not a Wyse 3040. Nothing was written." ;;
esac
serial=$(cat /sys/class/dmi/id/product_serial 2>/dev/null)
bios=$(cat /sys/class/dmi/id/bios_version 2>/dev/null)

# The Cherry Trail SD/eMMC/SDIO controllers (ACPI 80860F14) are not always probed
# by the time this runs. Load the drivers ourselves; harmless if already loaded.
for m in sdhci_acpi mmc_block; do modprobe "$m" 2>/dev/null; done
udevadm settle --timeout=10 2>/dev/null

# The eMMC is an mmcblkN (mmcblkNboot0/boot1/rpmb don't match the glob) that
# is either reported as type MMC (SD cards report SD), or, if the type can't be
# read, is non-removable and larger than 4 GB. Wait up to 60 s for it.
find_emmc() {
  targets=()
  local b n type
  for b in /sys/block/mmcblk[0-9]; do
    [ -e "$b" ] || continue
    n=$(basename "$b")
    type=$(cat "$b/device/type" 2>/dev/null)
    if [ "$type" = MMC ]; then
      targets+=("$n")
    elif [ -z "$type" ] && [ "$(cat "$b/removable" 2>/dev/null)" = 0 ] &&
         [ "$(cat "$b/size" 2>/dev/null || echo 0)" -gt 8388608 ]; then  # 512-byte sectors: 4 GB
      targets+=("$n")
    fi
  done
}
for ((w = 0; w < 60; w++)); do
  find_emmc
  [ "${#targets[@]}" -ge 1 ] && break
  [ "$w" -eq 20 ] && { modprobe -r sdhci_acpi 2>/dev/null; modprobe sdhci_acpi 2>/dev/null; }
  printf '\r Waiting for the eMMC to appear... %2d s ' "$w"
  sleep 1
done
echo
if [ "${#targets[@]}" -ne 1 ]; then
  echo "Disks seen:"; lsblk -d -o NAME,SIZE,TYPE,RM
  for b in /sys/block/mmcblk*; do [ -e "$b" ] && echo "  $b type=$(cat "$b/device/type" 2>&1)"; done
  dmesg | grep -i -E 'mmc|sdhci' | tail -8
  stop "expected one eMMC disk, found: ${targets[*]:-none}. Nothing was written."
fi
TARGET=${targets[0]}
size=$(lsblk -dno SIZE "/dev/$TARGET")

# Wi-Fi card: it sits on its own SDIO controller. Clonezilla has no firmware for it,
# so we can only see whether the card is there, which is what matters: if it isn't,
# no driver or setting in Ubuntu will make the setup hotspot work.
wifi_ok=0 wifi_desc="not found"
modprobe mwifiex_sdio 2>/dev/null
for ((w = 0; w < 10; w++)); do
  for d in /sys/bus/sdio/devices/*; do
    [ -e "$d/vendor" ] || continue
    if [ "$(cat "$d/vendor")" = "$MARVELL" ]; then
      wifi_ok=1; wifi_desc="Marvell SDIO card $(cat "$d/vendor"):$(cat "$d/device") ($(basename "$d"))"
    fi
  done
  [ "$wifi_ok" -eq 1 ] && break
  sleep 1
done
# No built-in card: look for a USB Wi-Fi adapter (boxes without the card use one).
# By the tested chips' USB IDs, or by any USB network interface that is wireless.
if [ "$wifi_ok" -eq 0 ]; then
  usb_ids="0bda:c811 0bda:b82c 0bda:8176"   # RTL8821CU, RTL8822BU, RTL8188CUS
  for d in /sys/bus/usb/devices/*; do
    [ -e "$d/idVendor" ] || continue
    id="$(cat "$d/idVendor"):$(cat "$d/idProduct")"
    case " $usb_ids " in *" $id "*)
      wifi_ok=1; wifi_desc="USB adapter $id ($(cat "$d/product" 2>/dev/null || echo Realtek))"; break ;;
    esac
  done
fi
if [ "$wifi_ok" -eq 0 ]; then
  for n in /sys/class/net/*; do
    [ -d "$n/wireless" ] || [ -d "$n/phy80211" ] || continue
    if readlink -f "$n/device" | grep -q /usb; then
      wifi_ok=1; wifi_desc="USB adapter $(basename "$n") (driver $(basename "$(readlink -f "$n/device/driver")"))"; break
    fi
  done
fi
rfk=$(rfkill list wlan 2>/dev/null | grep -i 'blocked: yes' | tr -s ' \t' ' ' | paste -sd, -)

clear
note "=================================================================="
note " CLINIC WYSE AUTO-RESTORE      $(date -u '+%Y-%m-%d %H:%M UTC')"
note
note " Machine : $product  service tag ${serial:-?}  BIOS ${bios:-?}"
note " Image   : $IMG"
note " Target  : /dev/$TARGET ($size)  -- EVERYTHING ON IT WILL BE ERASED"
if [ "$wifi_ok" -eq 1 ]; then
  note " Wi-Fi   : OK, $wifi_desc${rfk:+  (rfkill: $rfk)}"
else
  note " Wi-Fi   : *** NO WI-FI CARD OR USB WI-FI ADAPTER FOUND ***"
  note "           The box will work on Ethernet only; the Wyse-Setup hotspot"
  note "           cannot start. Plug in a USB Wi-Fi adapter, or check BIOS (F2)"
  note "           > Wireless > WLAN enabled on units with the built-in card."
fi
note "=================================================================="
echo
[ "$wifi_ok" -eq 1 ] || COUNTDOWN=$((COUNTDOWN + 15))   # time to read the warning
for ((i = COUNTDOWN; i > 0; i--)); do
  printf '\r Starting in %2d s. Press any key to CANCEL. ' "$i"
  if read -rsn1 -t 1; then
    echo
    stop "cancelled by keypress. Nothing was written."
  fi
done
echo

mkdir -p /home/partimag
mountpoint -q /home/partimag || mount --bind "$MED" /home/partimag \
  || stop "could not mount the image directory. Nothing was written."

# -b batch (no questions)  -g auto: reinstall grub  -e1 auto -e2: fix geometry
# -r: resize fs to partition  -j2: clone data between MBR and 1st partition
# -k0 (default): partition table as in the image; wyse-firstboot grows root.
# -p true: we handle power-off ourselves so the result stays on screen.
/usr/sbin/ocs-sr -b -g auto -e1 auto -e2 -r -j2 -p true restoredisk "$IMG" "$TARGET"
rc=$?
umount /home/partimag 2>/dev/null
[ "$rc" -eq 0 ] || stop "ocs-sr failed with exit code $rc. The eMMC may be partly written; re-run or restore by hand."

# Post-restore: make the restored Ubuntu load the eMMC and Wi-Fi drivers at boot,
# check it has the Wi-Fi firmware, and leave the report on the box.
echo
note "Post-restore:"
partprobe "/dev/$TARGET" 2>/dev/null; udevadm settle --timeout=10 2>/dev/null
rootp=$(lsblk -lnpo NAME,FSTYPE "/dev/$TARGET" | awk '$2=="ext4"{print $1}' | tail -1)
mnt=/tmp/wyse-root
mkdir -p "$mnt"
if [ -n "$rootp" ] && mount "$rootp" "$mnt"; then
  if [ -d "$mnt/etc" ]; then
    mkdir -p "$mnt/etc/modules-load.d"
    printf '%s\n' '# Wyse 3040: eMMC/SDIO controller and Marvell Wi-Fi (mlan0). Written by wyse-autorestore.' \
      sdhci_acpi mmc_block mwifiex_sdio >"$mnt/etc/modules-load.d/wyse-hw.conf"
    note " - $rootp: drivers sdhci_acpi, mmc_block, mwifiex_sdio set to load at boot"
    fwfiles=$(ls "$mnt"/usr/lib/firmware/mrvl/sd* "$mnt"/lib/firmware/mrvl/sd* 2>/dev/null)
    if [ -n "$fwfiles" ]; then
      note " - Marvell SDIO Wi-Fi firmware present in the image ($(basename -a $fwfiles | sort -u | paste -sd' ' -))"
    else
      note " - WARNING: no Marvell SDIO firmware (/lib/firmware/mrvl/sd*) in the image;"
      note "   Wi-Fi won't start until 'linux-firmware' is installed (use Ethernet)"
    fi
    mkdir -p "$mnt/var/log"
    cp "$REPORT" "$mnt/var/log/wyse-restore.log"
    echo " - report saved on the box as /var/log/wyse-restore.log"
  else
    note " - WARNING: $rootp has no /etc; drivers not configured"
  fi
  umount "$mnt"
else
  note " - WARNING: could not mount the restored root partition; drivers not configured"
fi

echo
echo "=================================================================="
echo " RESTORE FINISHED OK onto /dev/$TARGET."
[ "$wifi_ok" -eq 1 ] || echo " REMEMBER: no Wi-Fi card or USB adapter was found on this box (Ethernet only)."
echo " REMOVE THE USB STICK. Powering off in 30 s (any key = now)."
echo " Next boot runs wyse-firstboot (about 1 minute extra)."
echo "=================================================================="
read -rsn1 -t 30
poweroff
