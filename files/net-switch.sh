#!/bin/bash
# Started by setup-wyse.sh through systemd-run (unit wyse-net-switch), so it keeps
# running if the SSH session that started it drops. Hands Wi-Fi and Ethernet from
# systemd-networkd to NetworkManager; puts the old settings back if the box was
# online before and is not online again within ROLLBACK_SECS.
# Environment: BACKUP_DIR HAD_NET WIFI_IFACE RESULT ROLLBACK_SECS NP DESIRED_FILE OTHERS ORIGINAL
# (ORIGINAL = pristine copy of /etc/netplan taken before the first switch)
set -u
log() { echo "net-switch: $*"; }
online() {
  curl -fsS --max-time 6 -o /dev/null http://connectivity-check.ubuntu.com./ 2>/dev/null ||
    curl -fsS --max-time 6 -o /dev/null https://pypi.org/simple/pip/ 2>/dev/null
}
moved=$BACKUP_DIR/netplan-moved
mkdir -p "$moved"
log "moving installer netplan files aside: ${OTHERS:-none}"
for f in $OTHERS; do mv -f "$f" "$moved/"; done
install -m 600 "$DESIRED_FILE" "$NP"

release_networkd() {
  # netplan apply does NOT stop the wpa_supplicant it started for networkd, and
  # networkd keeps its address on the interface; NetworkManager then fails with
  # "wpa_supplicant couldn't grab this interface". Release both explicitly.
  local u
  for u in $(systemctl list-units --plain --no-legend 'netplan-wpa*' | awk '{print $1}'); do
    log "stopping $u"; systemctl stop "$u"
  done
  systemctl restart systemd-networkd
  ip addr flush dev "$WIFI_IFACE" 2>/dev/null
}
nm_owns_network() {   # NetworkManager has a real (non-hotspot) connection up
  nmcli -t -f TYPE,STATE,CONNECTION device status |
    awk -F: '($1=="ethernet"||$1=="wifi") && $2=="connected" && $3!="wyse-setup"{f=1} END{exit !f}'
}
nm_manages_wifi() {
  local st; st=$(nmcli -g GENERAL.STATE device show "$WIFI_IFACE" 2>/dev/null)
  [[ -n $st && $st != 10* && $st != 20* ]]
}

log "netplan apply"
# netplan generate leaves the old udev deny-list (NM_UNMANAGED=1 for the installer's
# devices) in /run until reboot; remove it so NM can take Ethernet right away.
rm -f /run/udev/rules.d/90-netplan.rules
netplan generate && netplan apply
udevadm control --reload
udevadm trigger --action=change --subsystem-match=net
udevadm settle --timeout=10
release_networkd
systemctl restart NetworkManager
sleep 5
nmcli device set "$WIFI_IFACE" managed yes 2>/dev/null
for d in $(nmcli -t -f DEVICE,TYPE device status | awk -F: '$2=="ethernet"{print $1}'); do
  nmcli device set "$d" managed yes 2>/dev/null
done
nmcli connection reload

site=$(nmcli -t -f NAME connection show | grep -E '^wyse-site' | head -3)
deadline=$((SECONDS + ROLLBACK_SECS))
while ((SECONDS < deadline)); do
  if nmcli -t -f TYPE,STATE device status | grep -q '^ethernet:connected'; then :;
  elif [[ -n $site && $(nmcli -g GENERAL.STATE device show "$WIFI_IFACE" 2>/dev/null) != 100* ]]; then
    for p in $site; do
      log "activating $p"
      nmcli --wait 40 connection up "$p" ifname "$WIFI_IFACE" && break
    done
  fi
  if { ((HAD_NET == 0)) && nm_manages_wifi; } || { nm_owns_network && online; }; then
    how=$(nmcli -t -f DEVICE,TYPE,STATE,CONNECTION device status | awk -F: '$3=="connected" && ($2=="wifi"||$2=="ethernet"){print $1" ("$4")"}' | paste -sd, -)
    log "online via ${how:-nothing yet}"
    systemctl restart wyse-wifi-portal
    echo "ok: NetworkManager now runs the network; online via ${how:-hotspot/none} ($(hostname -I | tr -s ' '))" >"$RESULT"
    exit 0
  fi
  sleep 5
done

log "NOT online after ${ROLLBACK_SECS}s: rolling back to the original netplan files"
systemctl stop wyse-wifi-portal 2>/dev/null
nmcli device disconnect "$WIFI_IFACE" 2>/dev/null
nmcli device set "$WIFI_IFACE" managed no 2>/dev/null
for f in /etc/netplan/*.yaml; do [[ $(basename "$f") == 90-NM-* ]] || rm -f "$f"; done
cp -a "$ORIGINAL"/*.yaml /etc/netplan/ 2>/dev/null || for f in "$moved"/*; do mv -f "$f" /etc/netplan/; done
netplan generate && netplan apply
systemctl restart systemd-networkd
sleep 20
if online; then state="old settings restored, box back online"; else state="old settings restored, but box still offline"; fi
log "$state"
echo "rolledback: the box did not get online with NetworkManager; $state" >"$RESULT"
exit 1
