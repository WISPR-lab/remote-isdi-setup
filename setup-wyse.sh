#!/usr/bin/env bash
# setup-wyse.sh: turn a Dell Wyse 3040 (Ubuntu Server 26.04) into a remote ISDi /
# PhoneView clinic box. Safe to re-run: every step checks before it changes things.
#
#   sudo ./setup-wyse.sh --hostname wyse-03            # first run on a new box
#   sudo ./setup-wyse.sh                               # re-apply (settings remembered)
#   sudo ./setup-wyse.sh --only apps                   # just upgrade ISDi/PhoneView
#   sudo ./setup-wyse.sh --help
#
# See docs/technical-guide.md for the full procedure and troubleshooting.
set -Eeuo pipefail
shopt -s nullglob

SETUP_VERSION=2026.12.04
SRC_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CONF_DIR=/etc/wyse
CONF_FILE=$CONF_DIR/wyse.conf
GATEWAY_DIR=/opt/phone-gateway
VENV=$GATEWAY_DIR/venv
INSTALL_COPY=/opt/wyse-setup
BACKUP_ROOT=/var/backups/wyse-setup
LOG=/var/log/wyse-setup.log
NM_CONN_DIR=/etc/NetworkManager/system-connections
ALL_PHASES=(preflight base boot users ssh apps tailscale tools schedule portal network verify)

# ---------------------------------------------------------------- defaults
# Every setting can be given as an option, an environment variable, or (on re-runs)
# comes from /etc/wyse/wyse.conf, in that order of preference.
WYSE_HOSTNAME=${WYSE_HOSTNAME:-}
ADMIN_USER=${ADMIN_USER:-${SUDO_USER:-}}
CLINIC_USER=${CLINIC_USER:-}
HOTSPOT_SSID=${HOTSPOT_SSID:-}
HOTSPOT_PASSWORD=${HOTSPOT_PASSWORD-__unset__}   # empty = open hotspot
TIMEZONE=${TIMEZONE:-}
SSH_PASSWORD_FROM=${SSH_PASSWORD_FROM:-}        # extra CIDRs, comma separated
ISDI_SPEC=${ISDI_SPEC:-}                         # e.g. "==1.1.0"; empty = latest
TS_AUTHKEY=${TS_AUTHKEY:-}
TS_WAIT=${TS_WAIT:-600}
WIFI_IFACE=${WIFI_IFACE:-}                       # empty/auto = any Wi-Fi interface
COORDINATOR_URL=${COORDINATOR_URL-__unset__}     # web app address of the coordinator-program
ONLY=() ; SKIP=() ; ASSUME_YES=0 ; NET_ROLLBACK_SECS=${NET_ROLLBACK_SECS:-150}

usage() {
  cat <<EOF
Usage: sudo $0 [options]

  --hostname NAME          box name, e.g. wyse-03 (also the Tailscale name)
  --admin-user USER        existing sudo account (default: the user running sudo)
  --clinic-user USER       regular, non-admin account for consultants (default: clinic)
  --hotspot-ssid SSID      setup hotspot name (default: Wyse-Setup-NN from the hostname)
  --hotspot-password PW    WPA2 password for the setup hotspot; "" = open (default: open)
  --timezone TZ            default: America/Chicago
  --ssh-password-from LIST extra networks (CIDR, comma separated) allowed to log in
                           with a password; Tailscale is always allowed
  --isdi-version SPEC      pip version spec for isdi-scanner, e.g. "==1.1.0"
  --tailscale-authkey KEY  enroll without a browser (tagged, pre-approved key)
  --coordinator-url URL    the coordinator-program's web app address (scheduled
                           sessions); "" turns scheduled sessions off
  --only PHASES            comma separated subset of: ${ALL_PHASES[*]}
  --skip PHASES            phases to leave out
  --yes                    don't ask before the network switch
  --help

Passwords for new accounts are asked for on the terminal, or taken from
WYSE_ADMIN_PASSWORD / WYSE_CLINIC_PASSWORD (environment, never the command line).
EOF
}

while (($#)); do
  case $1 in
    --hostname) WYSE_HOSTNAME=$2; shift ;;
    --admin-user) ADMIN_USER=$2; shift ;;
    --clinic-user) CLINIC_USER=$2; shift ;;
    --hotspot-ssid) HOTSPOT_SSID=$2; shift ;;
    --hotspot-password) HOTSPOT_PASSWORD=$2; shift ;;
    --timezone) TIMEZONE=$2; shift ;;
    --ssh-password-from) SSH_PASSWORD_FROM=$2; shift ;;
    --isdi-version) ISDI_SPEC=$2; shift ;;
    --tailscale-authkey) TS_AUTHKEY=$2; shift ;;
    --coordinator-url) COORDINATOR_URL=$2; shift ;;
    --only) IFS=, read -ra ONLY <<<"$2"; shift ;;
    --skip) IFS=, read -ra SKIP <<<"$2"; shift ;;
    --yes|-y) ASSUME_YES=1 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

# ---------------------------------------------------------------- helpers
if ((EUID != 0)); then echo "Run as root: sudo $0 $*" >&2; exit 1; fi
umask 022
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8
mkdir -p "$(dirname "$LOG")"; touch "$LOG"; chmod 600 "$LOG"
# Keep going (and keep logging) if the SSH session that started us drops.
trap '' HUP
exec > >(trap '' HUP INT; tee --output-error=warn -a "$LOG") 2>&1
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_DIR=$BACKUP_ROOT/$STAMP
WARNINGS=()
CURRENT_PHASE=startup

if [[ -t 1 || -t 0 ]]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'
else B='' G='' Y='' R='' N=''; fi
say()  { printf '%s\n' "$*"; }
step() { printf '\n%s==> [%s] %s%s\n' "$B" "$CURRENT_PHASE" "$*" "$N"; }
ok()   { printf '   %s✓%s %s\n' "$G" "$N" "$*"; }
warn() { printf '   %s! %s%s\n' "$Y" "$*" "$N"; WARNINGS+=("[$CURRENT_PHASE] $*"); }
die()  { printf '\n%sFAILED in phase "%s": %s%s\n' "$R" "$CURRENT_PHASE" "$*" "$N" >&2
         printf 'Fix the problem and re-run; finished steps are skipped. Log: %s\n' "$LOG" >&2
         exit 1; }
trap 'die "command failed at line $LINENO: $BASH_COMMAND"' ERR

backup() {   # backup FILE...  (copies into this run's backup folder, keeping the path)
  local f
  for f; do [[ -e $f ]] || continue
    mkdir -p "$BACKUP_DIR$(dirname "$f")"; cp -a "$f" "$BACKUP_DIR$f"; done
}
# install_file MODE DEST < content ; returns 0 if changed, 1 if already identical
install_file() {
  local mode=$1 dest=$2 tmp; tmp=$(mktemp)
  cat >"$tmp"
  if [[ -f $dest ]] && cmp -s "$tmp" "$dest"; then
    rm -f "$tmp"; chmod "$mode" "$dest"; return 1
  fi
  backup "$dest"; mkdir -p "$(dirname "$dest")"
  install -m "$mode" -o root -g root "$tmp" "$dest"; rm -f "$tmp"; return 0
}
wanted() {
  local p=$1 x
  for x in "${SKIP[@]}"; do [[ $x == "$p" ]] && return 1; done
  ((${#ONLY[@]} == 0)) && return 0
  for x in "${ONLY[@]}"; do [[ $x == "$p" ]] && return 0; done
  return 1
}
have_internet() { curl -fsS --max-time 8 -o /dev/null http://connectivity-check.ubuntu.com./ 2>/dev/null \
                  || curl -fsS --max-time 8 -o /dev/null https://pypi.org/simple/pip/ 2>/dev/null; }
ask_password() {  # ask_password VAR "prompt"
  local __v=$1 p1 p2
  [[ -r /dev/tty ]] && { : </dev/tty; } 2>/dev/null || return 1
  while true; do
    read -rsp "$2: " p1 </dev/tty; echo >/dev/tty
    read -rsp "Again: " p2 </dev/tty; echo >/dev/tty
    [[ $p1 == "$p2" && ${#p1} -ge 8 ]] && break
    echo "Passwords differ or are shorter than 8 characters; try again." >/dev/tty
  done
  printf -v "$__v" '%s' "$p1"
}
has_password() { [[ $(passwd -S "$1" 2>/dev/null | awk '{print $2}') == P ]]; }

save_config() {
  mkdir -p "$CONF_DIR"; chmod 755 "$CONF_DIR"
  # No secrets here except the hotspot password, which is also on the box's label.
  {
    echo "# Written by setup-wyse.sh $SETUP_VERSION on $(date -Is). Re-runs read this."
    printf 'WYSE_HOSTNAME=%q\nADMIN_USER=%q\nCLINIC_USER=%q\n' "$WYSE_HOSTNAME" "$ADMIN_USER" "$CLINIC_USER"
    printf 'HOTSPOT_SSID=%q\nHOTSPOT_PASSWORD=%q\nTIMEZONE=%q\n' "$HOTSPOT_SSID" "$HOTSPOT_PASSWORD" "$TIMEZONE"
    printf 'SSH_PASSWORD_FROM=%q\nISDI_SPEC=%q\nWIFI_IFACE=%q\n' "$SSH_PASSWORD_FROM" "$ISDI_SPEC" "$WIFI_IFACE"
    printf 'COORDINATOR_URL=%q\n' "$( [[ $COORDINATOR_URL == __unset__ ]] || printf '%s' "$COORDINATOR_URL")"
  } | install_file 600 "$CONF_FILE" || true
}

load_config() {
  [[ -r $CONF_FILE ]] || return 0
  local saved_vars
  # shellcheck disable=SC1090
  saved_vars=$(set +u; source "$CONF_FILE"; declare -p WYSE_HOSTNAME ADMIN_USER CLINIC_USER \
     HOTSPOT_SSID HOTSPOT_PASSWORD TIMEZONE SSH_PASSWORD_FROM ISDI_SPEC WIFI_IFACE COORDINATOR_URL 2>/dev/null \
     | sed 's/^declare -[a-z-]* /SAVED_/')
  eval "$saved_vars"
  : "${WYSE_HOSTNAME:=${SAVED_WYSE_HOSTNAME:-}}" "${CLINIC_USER:=${SAVED_CLINIC_USER:-}}"
  # A new --hostname also means a new hotspot name, unless one was given explicitly.
  if [[ -z $HOTSPOT_SSID && ( -z $WYSE_HOSTNAME || $WYSE_HOSTNAME == "${SAVED_WYSE_HOSTNAME:-}" ) ]]; then
    HOTSPOT_SSID=${SAVED_HOTSPOT_SSID:-}
  fi
  : "${TIMEZONE:=${SAVED_TIMEZONE:-}}"
  : "${SSH_PASSWORD_FROM:=${SAVED_SSH_PASSWORD_FROM:-}}" "${ISDI_SPEC:=${SAVED_ISDI_SPEC:-}}"
  # WIFI_IFACE is not taken from the saved settings: "auto" finds mlan0 or a USB adapter.
  [[ -n ${SAVED_ADMIN_USER:-} && ( -z $ADMIN_USER || $ADMIN_USER == root ) ]] && ADMIN_USER=$SAVED_ADMIN_USER
  [[ $HOTSPOT_PASSWORD == __unset__ && -n ${SAVED_HOTSPOT_PASSWORD+x} ]] && HOTSPOT_PASSWORD=$SAVED_HOTSPOT_PASSWORD
  [[ $COORDINATOR_URL == __unset__ && -n ${SAVED_COORDINATOR_URL+x} ]] && COORDINATOR_URL=$SAVED_COORDINATOR_URL
  return 0
}

# Wi-Fi interfaces present right now (built-in mlan0 and/or USB adapters).
wifi_ifaces() {
  local d
  for d in /sys/class/net/*/wireless; do [[ -e $d ]] && basename "$(dirname "$d")"; done
}
wifi_desc() {   # "driver rtw88_8821cu, USB, hotspot capable"
  local dev=$1 drv phy bus=built-in ap="NO hotspot (AP) mode"
  drv=$(basename "$(readlink -f "/sys/class/net/$dev/device/driver" 2>/dev/null)" 2>/dev/null)
  [[ $(readlink -f "/sys/class/net/$dev/device" 2>/dev/null) == */usb* ]] && bus=USB
  phy=$(cat "/sys/class/net/$dev/phy80211/name" 2>/dev/null)
  if [[ -n $phy ]] && iw phy "$phy" info 2>/dev/null \
       | awk '/Supported interface modes/{f=1;next} f&&!/^[[:space:]]*\*/{f=0} f' | grep -q '\* AP$'; then
    ap="hotspot capable"
  fi
  echo "driver ${drv:-?}, $bus, $ap"
}

# ================================================================ phases
phase_preflight() {
  step "Checking this machine"
  . /etc/os-release
  say "   $PRETTY_NAME, kernel $(uname -r), $(cat /sys/class/dmi/id/product_name 2>/dev/null || echo unknown hardware)"
  [[ $ID == ubuntu ]] || warn "Tested on Ubuntu Server 26.04 only; this is $PRETTY_NAME"
  [[ $(uname -m) == x86_64 ]] || warn "Tested on x86_64 only"

  [[ -n $WYSE_HOSTNAME ]] || WYSE_HOSTNAME=$(hostnamectl --static 2>/dev/null || hostname)
  [[ $WYSE_HOSTNAME =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]] \
    || die "Hostname '$WYSE_HOSTNAME' must be lowercase letters, digits and dashes (e.g. wyse-03)"
  [[ -n $ADMIN_USER && $ADMIN_USER != root ]] || die "Give --admin-user (the existing account with sudo)"
  id "$ADMIN_USER" &>/dev/null || die "Admin account '$ADMIN_USER' does not exist"
  : "${CLINIC_USER:=clinic}" "${TIMEZONE:=America/Chicago}"
  [[ $CLINIC_USER != "$ADMIN_USER" ]] || die "The clinic account must differ from the admin account"
  if [[ -z $HOTSPOT_SSID ]]; then
    if [[ $WYSE_HOSTNAME =~ ^wyse-([0-9]+)$ ]]; then HOTSPOT_SSID="Wyse-Setup-${BASH_REMATCH[1]}"
    elif [[ $WYSE_HOSTNAME =~ ^wyse-(.+)$ ]]; then HOTSPOT_SSID="Wyse-Setup-${BASH_REMATCH[1]^^}"
    else HOTSPOT_SSID="Wyse-Setup-$WYSE_HOSTNAME"; fi
  fi
  [[ $HOTSPOT_PASSWORD == __unset__ ]] && HOTSPOT_PASSWORD=
  if [[ -n $HOTSPOT_PASSWORD ]] && (( ${#HOTSPOT_PASSWORD} < 8 || ${#HOTSPOT_PASSWORD} > 63 )); then
    die "--hotspot-password must be 8-63 characters, or empty for an open hotspot"
  fi
  [[ -n $WIFI_IFACE ]] || WIFI_IFACE=auto
  [[ $COORDINATOR_URL == __unset__ ]] && COORDINATOR_URL=
  [[ -z $COORDINATOR_URL || $COORDINATOR_URL =~ ^(https://[A-Za-z0-9.-]+|http://127\.0\.0\.1:[0-9]+)/[^[:space:]]*$ ]] \
    || die "--coordinator-url must be an https:// address (the web app URL from the Clinic boxes sheet)"
  local w found=0
  for w in $(wifi_ifaces); do
    found=1
    say "   Wi-Fi interface $w: $(wifi_desc "$w")"
  done
  if ((!found)); then
    warn "No Wi-Fi interface: the box works over Ethernet, but has no setup hotspot. Plug in a supported USB Wi-Fi adapter (see the technical guide)"
  elif [[ $WIFI_IFACE != auto && ! -e /sys/class/net/$WIFI_IFACE ]]; then
    warn "Configured Wi-Fi interface $WIFI_IFACE not present; using auto"; WIFI_IFACE=auto
  fi

  local root_free; root_free=$(df -Pm / | awk 'NR==2{print $4}')
  ((root_free > 1200)) || warn "Only ${root_free} MB free on /; the Python apps need ~450 MB"
  if have_internet; then ok "Internet reachable"
  else
    local needs=0 p
    for p in base apps tailscale; do wanted $p && needs=1; done
    ((needs)) && die "No Internet: apt, pip and Tailscale need it. Connect Ethernet or Wi-Fi first."
    warn "No Internet (not needed for the selected phases)"
  fi
  if [[ -n ${SSH_CONNECTION:-} ]]; then
    local via; via=$(ip -o route get "${SSH_CONNECTION%% *}" 2>/dev/null | grep -o 'dev [^ ]*' | cut -d' ' -f2)
    say "   You are connected over SSH via ${via:-?}."
    [[ -e /sys/class/net/$via/wireless ]] && say "   The network phase changes Wi-Fi; it rolls back by itself if the box loses its connection."
  fi
  say "   Settings: hostname=$WYSE_HOSTNAME admin=$ADMIN_USER clinic=$CLINIC_USER wifi=$WIFI_IFACE"
  say "             hotspot='$HOTSPOT_SSID' ($([[ -n $HOTSPOT_PASSWORD ]] && echo WPA2 || echo open)) timezone=$TIMEZONE"
  save_config
  ok "Settings saved to $CONF_FILE"
}

phase_base() {
  step "Packages"
  local pkgs=(ca-certificates curl wget git nano less tmux htop openssh-server
    python3 python3-venv python3-pip python3-yaml
    usbmuxd libimobiledevice-utils usbutils adb
    network-manager dnsmasq-base iw wireless-regdb rfkill iproute2 iputils-ping
    file jq rsync openssl dracut unattended-upgrades cloud-guest-utils)
  local missing=() p
  for p in "${pkgs[@]}"; do dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q 'ok installed' || missing+=("$p"); done
  if ((${#missing[@]})); then
    apt-get update -qq
    apt-get install -y -qq --no-install-recommends "${missing[@]}" >/dev/null
    ok "Installed: ${missing[*]}"
  else ok "All packages present"; fi

  step "Hostname and time zone"
  if [[ $(hostnamectl --static) != "$WYSE_HOSTNAME" ]]; then
    hostnamectl set-hostname "$WYSE_HOSTNAME"; ok "Hostname set to $WYSE_HOSTNAME"
  else ok "Hostname $WYSE_HOSTNAME"; fi
  if grep -q '^127\.0\.1\.1' /etc/hosts; then
    sed -i "s/^127\.0\.1\.1.*/127.0.1.1 $WYSE_HOSTNAME/" /etc/hosts
  else echo "127.0.1.1 $WYSE_HOSTNAME" >>/etc/hosts; fi
  if [[ $(timedatectl show -p Timezone --value) != "$TIMEZONE" ]]; then
    timedatectl set-timezone "$TIMEZONE"; fi
  timedatectl set-ntp true || true
  ok "Time zone $TIMEZONE"

  step "Appliance settings"
  # cloud-init can rewrite network and SSH settings at boot; this box doesn't use it.
  [[ -e /etc/cloud ]] && touch /etc/cloud/cloud-init.disabled
  install_file 644 /etc/systemd/journald.conf.d/50-wyse.conf <<'EOF' && systemctl restart systemd-journald || true
# Small eMMC: cap logs, keep them across reboots for troubleshooting.
[Journal]
Storage=persistent
SystemMaxUse=80M
MaxRetentionSec=2month
EOF
  install_file 644 /etc/sysctl.d/60-wyse.conf <<'EOF' && sysctl -q --system || true
# Nobody can press reset at a remote clinic: reboot 10 s after a kernel panic or oops.
kernel.panic = 10
kernel.panic_on_oops = 1
EOF
  # No desktop is installed; don't wait for one.
  [[ $(systemctl get-default) == multi-user.target ]] || systemctl set-default multi-user.target
  # Security updates only, never an automatic reboot (a reboot can strand a remote box).
  install_file 644 /etc/apt/apt.conf.d/20auto-upgrades <<'EOF' || true
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
  install_file 644 /etc/apt/apt.conf.d/52wyse-unattended <<'EOF' || true
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
EOF
  systemctl enable -q unattended-upgrades 2>/dev/null || true
  ok "cloud-init off, journal capped at 80 MB, reboot on panic, auto security updates (no auto reboot)"

  # A phone plugged in for a scan must never become this box's Internet connection
  # (iPhone/Android USB tethering). PhoneView/ISDi talk to phones via usbmuxd/adb only.
  install_file 644 /etc/modprobe.d/blacklist-ipheth.conf <<'EOF' || true
# iPhone USB tethering: a client's phone must not become the box's network.
blacklist ipheth
EOF

  step "Disk space"
  apt-get autoremove -y -q --purge >/dev/null || warn "apt autoremove failed"
  apt-get clean
  local swap; swap=$(swapon --show=SIZE --bytes --noheadings 2>/dev/null | head -1)
  [[ -n $swap ]] || warn "No swap; the 2 GB Wyse may run out of memory during pip installs"
  ok "$(df -h / | awk 'NR==2{print $4" free of "$2" on /"}')"
}

phase_boot() {
  step "eMMC drivers in the initramfs (the Wyse won't boot from eMMC without them)"
  command -v dracut >/dev/null || die "dracut not found"
  local changed=0
  install_file 644 /etc/dracut.conf.d/wyse-emmc.conf <<'EOF' && changed=1 || true
force_drivers+=" mmc_block sdhci sdhci_pci sdhci_acpi "
EOF
  # Count matches instead of grep -q: with pipefail, grep -q exiting early kills
  # lsinitrd with SIGPIPE and the check would report a false failure.
  has_emmc() { local n; n=$(lsinitrd "$1" 2>/dev/null | grep -cE 'mmc_block|sdhci'); ((n > 0)); }
  local k img missing_any=0
  for k in /lib/modules/*/; do
    k=$(basename "$k"); img=/boot/initrd.img-$k
    [[ -e /boot/vmlinuz-$k ]] || continue
    if ((changed)) || [[ ! -e $img ]] || ! has_emmc "$img"; then
      say "   rebuilding $img"
      dracut --force "$img" "$k"
    fi
    has_emmc "$img" || { missing_any=1; warn "$img still lacks eMMC drivers"; }
  done
  ((missing_any)) && die "An initramfs lacks the eMMC drivers. DO NOT REBOOT until this is fixed."
  ok "Every installed kernel's initramfs has mmc_block/sdhci"

  # The Cherry Trail SDIO controller (Wi-Fi) is not always probed on its own, and then
  # mlan0 never appears and the setup hotspot can't start. Load the drivers explicitly.
  step "Wi-Fi drivers loaded at boot"
  install_file 644 /etc/modules-load.d/wyse-hw.conf <<'EOF' || true
# Wyse 3040: eMMC/SDIO controller and Marvell Wi-Fi (mlan0).
sdhci_acpi
mmc_block
mwifiex_sdio
EOF
  modprobe mwifiex_sdio 2>/dev/null || true
  if compgen -G '/lib/firmware/mrvl/sd*' >/dev/null; then ok "Marvell SDIO Wi-Fi firmware present"
  else warn "No Marvell SDIO Wi-Fi firmware in /lib/firmware/mrvl: install linux-firmware"; fi
}

phase_users() {
  step "Accounts: '$ADMIN_USER' (admin) and '$CLINIC_USER' (regular)"
  getent group wyse-ssh >/dev/null || groupadd --system wyse-ssh
  usermod -aG sudo,wyse-ssh "$ADMIN_USER"
  if ! has_password "$ADMIN_USER"; then
    local pw=${WYSE_ADMIN_PASSWORD:-}
    [[ -n $pw ]] || ask_password pw "New password for admin '$ADMIN_USER'" || true
    if [[ -n $pw ]]; then printf '%s:%s\n' "$ADMIN_USER" "$pw" | chpasswd; ok "Admin password set"
    else warn "Admin '$ADMIN_USER' has no password: sudo and password SSH login won't work for it"; fi
  fi
  ok "$ADMIN_USER: groups $(id -nG "$ADMIN_USER" | tr ' ' ,)"

  if ! id "$CLINIC_USER" &>/dev/null; then
    useradd --create-home --shell /bin/bash --comment "Clinic consultant (no admin rights)" "$CLINIC_USER"
    ok "Created $CLINIC_USER"
  fi
  usermod -aG plugdev,wyse-ssh "$CLINIC_USER"
  # A regular account: make sure it never picked up admin groups.
  local g
  for g in sudo adm lxd admin wheel; do
    id -nG "$CLINIC_USER" | tr ' ' '\n' | grep -qx "$g" && gpasswd -d "$CLINIC_USER" "$g" >/dev/null
  done
  if ! has_password "$CLINIC_USER"; then
    local pw=${WYSE_CLINIC_PASSWORD:-}
    [[ -n $pw ]] || ask_password pw "New password for regular account '$CLINIC_USER'" || true
    if [[ -z $pw ]]; then
      pw=$(python3 -c 'import secrets,string;a=string.ascii_lowercase+string.digits;print("-".join("".join(secrets.choice(a) for _ in range(4)) for _ in range(4)))')
      install -m 600 /dev/null /root/clinic-password.txt
      printf '%s\n' "$pw" >/root/clinic-password.txt
      warn "Generated a password for '$CLINIC_USER'; read it with: sudo cat /root/clinic-password.txt (then delete the file)"
    fi
    printf '%s:%s\n' "$CLINIC_USER" "$pw" | chpasswd
    ok "Password set for $CLINIC_USER"
  fi
  chmod 750 "/home/$CLINIC_USER" "/home/$ADMIN_USER" 2>/dev/null || true
  ok "$CLINIC_USER: groups $(id -nG "$CLINIC_USER" | tr ' ' ,) (no sudo)"
  passwd -S root | grep -q ' L ' || { passwd -l root >/dev/null; ok "root password locked"; }
}

phase_ssh() {
  step "SSH: keys from anywhere, passwords only over Tailscale"
  local nets="100.64.0.0/10,fd7a:115c:a1e0::/48"
  [[ -n $SSH_PASSWORD_FROM ]] && nets+=",$SSH_PASSWORD_FROM"
  local f=/etc/ssh/sshd_config.d/10-wyse.conf changed=0
  install_file 644 $f <<EOF && changed=1 || true
# Written by setup-wyse.sh. sshd uses the FIRST value it sees for each setting, so
# this file (10-) wins over 50-cloud-init.conf and the main sshd_config.
PermitRootLogin no
PubkeyAuthentication yes
KbdInteractiveAuthentication no
PermitEmptyPasswords no
# Only the admin account(s) and the clinic account may log in.
AllowGroups wyse-ssh
MaxAuthTries 4
LoginGraceTime 30
X11Forwarding no
ClientAliveInterval 30
ClientAliveCountMax 6
# Password logins only from the tailnet (WireGuard-authenticated devices)$( [[ -n $SSH_PASSWORD_FROM ]] && echo " and $SSH_PASSWORD_FROM").
# Everywhere else (clinic LAN, open setup hotspot): SSH keys only.
PasswordAuthentication no
Match Address $nets
    PasswordAuthentication yes
EOF
  if ! sshd -t 2>/tmp/sshd-t.err; then
    cat /tmp/sshd-t.err; [[ -e $BACKUP_DIR$f ]] && cp -a "$BACKUP_DIR$f" $f || rm -f $f
    die "New SSH configuration rejected by sshd -t; restored the old one"
  fi
  # Prove the policy before relying on it.
  local u expect addr got bad=0
  for u in "$ADMIN_USER" "$CLINIC_USER"; do
    for addr in 100.100.1.1:yes 192.168.1.50:no 10.42.0.10:no; do
      expect=${addr#*:}; addr=${addr%:*}
      [[ -n $SSH_PASSWORD_FROM && $expect == no ]] && continue
      got=$(sshd -T -C "user=$u,host=x,addr=$addr" 2>/dev/null | awk '$1=="passwordauthentication"{print $2}')
      [[ $got == "$expect" ]] || { bad=1; warn "password auth for $u from $addr is '$got', expected '$expect'"; }
    done
    [[ $(sshd -T -C "user=$u,host=x,addr=100.100.1.1" | awk '$1=="allowgroups"{print $2}') == wyse-ssh ]] || bad=1
  done
  ((bad)) && { cp -a "$BACKUP_DIR$f" $f 2>/dev/null || rm -f $f; die "SSH policy check failed; restored the old configuration"; }
  if ((changed)); then systemctl reload ssh 2>/dev/null || systemctl restart ssh; fi
  ok "Password login: Tailscale$( [[ -n $SSH_PASSWORD_FROM ]] && echo " + $SSH_PASSWORD_FROM") only; keys: anywhere; root: never"
  local k=/home/$ADMIN_USER/.ssh/authorized_keys
  [[ -s $k ]] || warn "$ADMIN_USER has no SSH key; until Tailscale is up you can only log in at the console"
}

phase_apps() {
  step "ISDi and PhoneView from PyPI (isdi-scanner[phoneview]${ISDI_SPEC})"
  mkdir -p "$GATEWAY_DIR"
  if [[ ! -x $VENV/bin/python ]] || ! "$VENV/bin/python" -c 'import sys' 2>/dev/null \
     || [[ $("$VENV/bin/python" -c 'import sys;print(sys.version_info[:2])') != $(python3 -c 'import sys;print(sys.version_info[:2])') ]]; then
    say "   (re)creating $VENV"
    rm -rf "$VENV"; python3 -m venv "$VENV"
  fi
  "$VENV/bin/python" -m pip install -q --no-cache-dir --disable-pip-version-check --upgrade \
      "isdi-scanner[phoneview]${ISDI_SPEC}" \
    || die "pip install failed (Internet? disk space: $(df -h / | awk 'NR==2{print $4}') free)"
  chown -R root:root "$GATEWAY_DIR"; chmod 755 "$GATEWAY_DIR"
  local b
  for b in isdi phoneview pymobiledevice3; do
    [[ -x $VENV/bin/$b ]] && ln -sfn "$VENV/bin/$b" /usr/local/bin/$b
  done
  "$VENV/bin/python" - <<'EOF' || die "ISDi/PhoneView installed but cannot be imported"
import importlib.metadata as m, isdi, phoneview, pymobiledevice3  # noqa: F401
for d in ("isdi-scanner", "phoneview", "pymobiledevice3"):
    print(f"   {d} {m.version(d)}")
EOF
  isdi --help >/dev/null && phoneview --help >/dev/null || die "isdi/phoneview commands fail to start"
  ok "isdi and phoneview available to every user (/usr/local/bin)"
  # PhoneView downloads the scrcpy server on first Android use; fetch it now so a
  # clinic's firewall can't break the first session.
  if id "$CLINIC_USER" &>/dev/null; then
    if sudo -u "$CLINIC_USER" -H "$VENV/bin/python" -c \
        'from phoneview.android.scrcpy import ensure_server; ensure_server()' 2>/dev/null; then
      ok "scrcpy server cached for $CLINIC_USER"
    else warn "Could not pre-download the scrcpy server (it will be fetched on first Android use)"; fi
    # ISDi downloads its 48 MB app database on first start; do it now, not during
    # a client's session on slow clinic Wi-Fi.
    if sudo -u "$CLINIC_USER" -H timeout 300 isdi info >/dev/null 2>&1 \
       && [[ -s /home/$CLINIC_USER/.cache/isdi/app-info.db ]]; then
      ok "ISDi app database cached for $CLINIC_USER"
    else warn "Could not pre-download ISDi's app database (it will be fetched on first start)"; fi
  fi
}

ts_state() { tailscale status --json 2>/dev/null | jq -r '.BackendState // "Unknown"' 2>/dev/null || echo Unknown; }
ts_dns()   { tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // ""' | sed 's/\.$//'; }

phase_tailscale() {
  step "Tailscale"
  if ! command -v tailscale >/dev/null; then
    curl -fsSL https://tailscale.com/install.sh | sh
  fi
  systemctl enable -q --now tailscaled
  local i; for i in {1..15}; do [[ $(ts_state) != Unknown && $(ts_state) != NoState ]] && break; sleep 1; done
  if [[ $(ts_state) != Running ]]; then
    local args=(--hostname="$WYSE_HOSTNAME" --ssh=false)
    if [[ -n $TS_AUTHKEY ]]; then
      # Hand the key over in a root-only file, not on the command line where
      # other processes could read it (ps). "file:" is supported by tailscale up.
      local keyfile; keyfile=$(mktemp /run/wyse-tskey.XXXXXX)
      chmod 600 "$keyfile"; printf '%s' "$TS_AUTHKEY" >"$keyfile"
      tailscale up "${args[@]}" --auth-key="file:$keyfile" --timeout=60s \
        || warn "tailscale up with the auth key failed (expired, used up, or tag not allowed by the key?)"
      rm -f "$keyfile"
    else
      say "   This box is not in the tailnet yet. Open the link below and approve it"
      say "   (waiting up to $((TS_WAIT/60)) minutes; press Ctrl-C to skip Tailscale for now):"
      # --foreground: let Ctrl-C reach tailscale (timeout otherwise moves it out of
      # the terminal's process group). The trap makes Ctrl-C skip only this step.
      trap 'say "   Skipped. Later: sudo /opt/wyse-setup/setup-wyse.sh --only tailscale"' INT
      timeout --foreground "$TS_WAIT" tailscale up "${args[@]}" --timeout="${TS_WAIT}s" || true
      trap - INT
    fi
  else
    tailscale set --hostname="$WYSE_HOSTNAME" 2>/dev/null || true
  fi
  if [[ $(ts_state) != Running ]]; then
    warn "Tailscale is not logged in; remote access won't work. Run: sudo tailscale up --hostname=$WYSE_HOSTNAME"
    return 0
  fi
  local dns; dns=$(ts_dns)
  ok "In the tailnet as $dns ($(tailscale ip -4 2>/dev/null))"
  [[ ${dns%%.*} == "$WYSE_HOSTNAME" ]] || warn "Tailscale name is '${dns%%.*}', not '$WYSE_HOSTNAME': delete the old '$WYSE_HOSTNAME' machine in the admin console, then: sudo tailscale set --hostname=$WYSE_HOSTNAME"
  # Publish ISDi (6200) and PhoneView (6201) inside the tailnet only. Never funnel.
  local cfg; cfg=$(tailscale serve status --json 2>/dev/null || echo '{}')
  if ! jq -e --arg h "$dns:443" '.Web[$h].Handlers["/"].Proxy == "http://127.0.0.1:6200"' <<<"$cfg" >/dev/null 2>&1 \
     || ! jq -e --arg h "$dns:8443" '.Web[$h].Handlers["/"].Proxy == "http://127.0.0.1:6201"' <<<"$cfg" >/dev/null 2>&1; then
    tailscale serve --bg --yes --https=443 http://127.0.0.1:6200 >/dev/null 2>&1 \
      || tailscale serve --bg --https=443 http://127.0.0.1:6200 >/dev/null
    tailscale serve --bg --yes --https=8443 http://127.0.0.1:6201 >/dev/null 2>&1 \
      || tailscale serve --bg --https=8443 http://127.0.0.1:6201 >/dev/null
  fi
  if tailscale funnel status 2>/dev/null | grep -qi 'funnel on'; then
    warn "Tailscale Funnel is ON (publishes to the Internet!). Turn it off: sudo tailscale funnel reset"
  fi
  ok "tailscale serve: https://$dns -> ISDi, https://$dns:8443 -> PhoneView (tailnet only)"
}

phase_tools() {
  step "Helper commands, login message, settings copy"
  install -m 755 "$SRC_DIR/files/clinic-session" /usr/local/bin/clinic-session
  install -m 755 "$SRC_DIR/files/wyse-doctor" /usr/local/bin/wyse-doctor
  install -m 755 "$SRC_DIR/files/wyse-seal" /usr/local/sbin/wyse-seal
  install_file 644 /etc/systemd/system/wyse-firstboot.service < "$SRC_DIR/files/wyse-firstboot.service" \
    && systemctl daemon-reload || true
  install_file 755 /etc/update-motd.d/60-wyse < "$SRC_DIR/files/motd-wyse" || true
  # Who may sign kit updates (wyse-doctor --update checks bundles against this).
  if [[ -s $SRC_DIR/files/kit-signers ]]; then
    install_file 644 "$CONF_DIR/kit-signers" < "$SRC_DIR/files/kit-signers" || true
  else
    warn "No files/kit-signers in this kit: 'wyse-doctor --update' will refuse to update"
  fi
  # A copy of this kit on the box, so an admin can re-run it remotely.
  mkdir -p "$INSTALL_COPY"
  rsync -a --delete --exclude '.git' --exclude '__pycache__' "$SRC_DIR/" "$INSTALL_COPY/"
  chown -R root:root "$INSTALL_COPY"; chmod -R go-w "$INSTALL_COPY"
  echo "$SETUP_VERSION $(date -Is)" > "$CONF_DIR/setup-version"
  ok "clinic-session, wyse-doctor, wyse-seal; kit copied to $INSTALL_COPY (re-run: sudo $INSTALL_COPY/setup-wyse.sh)"
}

phase_schedule() {
  step "Scheduled sessions (coordinator-program)"
  install -m 755 "$SRC_DIR/files/wyse-session" /usr/local/sbin/wyse-session
  sed "s/@CLINIC_USER@/$CLINIC_USER/" "$SRC_DIR/files/wyse-isdi.service" | install_file 644 /etc/systemd/system/wyse-isdi.service || true
  install_file 644 /etc/systemd/system/wyse-session.service < "$SRC_DIR/files/wyse-session.service" || true
  install_file 644 /etc/systemd/system/wyse-session.timer < "$SRC_DIR/files/wyse-session.timer" || true
  systemctl daemon-reload
  # This box's secret for the coordinator-program: made here, never leaves the box.
  if [[ ! -s /etc/wyse/coordinator.token ]]; then
    install -m 600 /dev/null /etc/wyse/coordinator.token
    python3 -c 'import secrets; print(secrets.token_urlsafe(32))' > /etc/wyse/coordinator.token
    ok "New coordinator token for this box"
  fi
  if [[ -z $COORDINATOR_URL ]]; then
    systemctl disable -q --now wyse-session.timer 2>/dev/null || true
    say "   Scheduled sessions are off (no --coordinator-url). Consultants use clinic-session over SSH."
    return 0
  fi
  systemctl enable -q --now wyse-session.timer
  systemctl start wyse-session.service 2>/dev/null || true
  local status; status=$(python3 -c 'import json; print(json.load(open("/var/lib/wyse-session/state.json")).get("last_status") or "")' 2>/dev/null || true)
  case $status in
    ok) ok "Scheduled sessions on; the coordinator-program knows this box" ;;
    pending) ok "Scheduled sessions on"
             say "   ${B}In the Clinic boxes sheet, Boxes tab: tick 'approved' for $WYSE_HOSTNAME${N}"
             say "   (its token_sha256 starts with $(/usr/local/sbin/wyse-session fingerprint))" ;;
    denied) warn "The coordinator-program refuses this box's token: this name was registered by another box (re-imaged?). Clear token_sha256 for $WYSE_HOSTNAME in the Boxes tab, then: sudo wyse-session poll" ;;
    *) warn "Could not reach the coordinator-program yet ($(/usr/local/sbin/wyse-session status 2>/dev/null | sed -n 's/^last error: *//p')). It retries every minute; check with: sudo wyse-session status" ;;
  esac
}

write_nm_files() {   # NetworkManager configuration; returns 0 if anything changed
  local changed=1
  install_file 644 /etc/NetworkManager/conf.d/10-globally-managed-devices.conf <<'EOF' && changed=0 || true
# Overrides Ubuntu's default (which leaves Ethernet unmanaged on servers):
# NetworkManager manages Wi-Fi AND Ethernet on this box.
EOF
  install_file 644 /etc/NetworkManager/conf.d/50-wyse.conf <<'EOF' && changed=0 || true
[main]
# Never manage Tailscale's interface, or a phone's USB tethering interface: a client's
# phone plugged in for a scan must never become this box's Internet connection.
[keyfile]
unmanaged-devices=interface-name:tailscale0;driver:rndis_host;driver:cdc_ether;driver:cdc_ncm;driver:ipheth

[connection-wifi-powersave]
# 2 = disable. Wi-Fi power saving on the Wyse's SDIO card drops SSH and video streams.
match-device=type:wifi
wifi.powersave=2

[connectivity]
uri=http://connectivity-check.ubuntu.com./
interval=300
EOF
  install_file 644 /etc/NetworkManager/dnsmasq-shared.d/wyse-portal.conf <<'EOF' && changed=0 || true
# Setup hotspot only: answer every DNS name with the portal, so phones show the
# "Sign in to network" page automatically.
address=/#/10.42.0.1
EOF
  # Ethernet: preferred over Wi-Fi when plugged in.
  install_file 600 $NM_CONN_DIR/wyse-ethernet.nmconnection <<'EOF' && changed=0 || true
[connection]
id=wyse-ethernet
type=ethernet
autoconnect=true
autoconnect-priority=20

[ethernet]

[ipv4]
method=auto
route-metric=100

[ipv6]
method=auto
addr-gen-mode=default
EOF
  # The setup hotspot. Written by us (not nmcli) so re-runs are exact.
  {
    # No interface-name: the portal brings it up on whichever Wi-Fi interface exists
    # (a USB adapter's name, wlx<MAC>, differs per adapter).
    printf '[connection]\nid=wyse-setup\nuuid=%s\ntype=wifi\nautoconnect=false\n\n' \
      "$(cat $CONF_DIR/hotspot-uuid 2>/dev/null || { mkdir -p $CONF_DIR; tee $CONF_DIR/hotspot-uuid </proc/sys/kernel/random/uuid; })"
    printf '[wifi]\nmode=ap\nband=bg\nssid=%s\n\n' "$HOTSPOT_SSID"
    if [[ -n $HOTSPOT_PASSWORD ]]; then
      printf '[wifi-security]\nkey-mgmt=wpa-psk\nproto=rsn;\npairwise=ccmp;\ngroup=ccmp;\npsk=%s\n\n' "$HOTSPOT_PASSWORD"
    fi
    printf '[ipv4]\nmethod=shared\naddress1=10.42.0.1/24\n\n[ipv6]\nmethod=ignore\n'
  } | install_file 600 $NM_CONN_DIR/wyse-setup.nmconnection && changed=0 || true
  return $changed
}

# Convert Wi-Fi networks defined in netplan (by the Ubuntu installer) into NM profiles,
# so the box stays on the same Wi-Fi after the switch. Prints the profile names.
migrate_netplan_wifi() {
  python3 - "$NM_CONN_DIR" <<'EOF'
import glob, os, sys, yaml, configparser
out_dir = sys.argv[1]
def esc(v):  # GKeyFile escaping, as in wyse_wifi_portal.py
    v = v.replace('\\', '\\\\').replace('\t', '\\t'); s = v.lstrip(' ')
    return '\\s' * (len(v) - len(s)) + s
n = 0
for path in sorted(glob.glob('/etc/netplan/*.yaml')):
    if os.path.basename(path).startswith('90-NM-'):
        continue                      # already NetworkManager's own profiles
    doc = yaml.safe_load(open(path)) or {}
    for name, w in ((doc.get('network') or {}).get('wifis') or {}).items():
        for ssid, ap in ((w or {}).get('access-points') or {}).items():
            ap = ap or {}
            if ap.get('mode') == 'ap':
                continue
            auth = ap.get('auth') or {}
            psk = ap.get('password') or auth.get('password')
            km = auth.get('key-management', 'psk' if psk else 'none')
            if km not in ('psk', 'none'):
                print(f'SKIP {ssid}: {km} networks need manual setup', file=sys.stderr); continue
            pid = 'wyse-site' if n == 0 else f'wyse-site-{n}'
            dest = os.path.join(out_dir, pid + '.nmconnection')
            if os.path.exists(dest):
                print(pid); n += 1; continue
            c = configparser.ConfigParser(interpolation=None); c.optionxform = str
            c['connection'] = {'id': pid, 'type': 'wifi', 'autoconnect': 'true'}
            c['wifi'] = {'mode': 'infrastructure', 'ssid': esc(str(ssid))}
            if psk:
                c['wifi-security'] = {'key-mgmt': 'wpa-psk', 'psk': esc(str(psk))}
            c['ipv4'] = {'method': 'auto', 'route-metric': '600'}
            c['ipv6'] = {'method': 'auto'}
            fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, 'w') as f:
                c.write(f, space_around_delimiters=False)
            print(pid); n += 1
EOF
}

phase_portal() {
  step "Wi-Fi setup portal (hotspot '$HOTSPOT_SSID')"
  local changed=0
  install -m 755 -o root -g root "$SRC_DIR/files/wyse_wifi_portal.py" "$GATEWAY_DIR/wyse_wifi_portal.py"
  sed "s/@WIFI_IFACE@/$WIFI_IFACE/" "$SRC_DIR/files/wyse-wifi-portal.service" \
    | install_file 644 /etc/systemd/system/wyse-wifi-portal.service && changed=1 || true
  # Leftovers from the first prototype.
  if [[ -e /etc/systemd/system/wyse-wifi-setup.service ]]; then
    systemctl disable -q --now wyse-wifi-setup.service 2>/dev/null || true
    backup /etc/systemd/system/wyse-wifi-setup.service "$GATEWAY_DIR/wifi_setup.py"
    rm -f /etc/systemd/system/wyse-wifi-setup.service "$GATEWAY_DIR/wifi_setup.py"
  fi
  rm -rf "$GATEWAY_DIR/__pycache__"
  # Old hotspot profiles made with nmcli (stored as netplan YAML) would duplicate ours.
  # (Only while NetworkManager runs: at first boot it isn't up yet, and nmcli would
  # stall trying to start it.)
  local uuid name file
  systemctl is-active -q NetworkManager && while IFS=: read -r name uuid file; do
    [[ $name == wyse-setup && $file != "$NM_CONN_DIR/wyse-setup.nmconnection" ]] || continue
    backup "$file"; nmcli connection delete "$uuid" >/dev/null 2>&1 || rm -f "$file"
    ok "Removed old hotspot profile $file"
  done < <(nmcli -t -f NAME,UUID,FILENAME connection show 2>/dev/null)
  write_nm_files && changed=1 || true
  # Saved Wi-Fi networks tied to one interface (older kit versions used mlan0; networks
  # added by hand with nmcli are tied to whatever adapter was in use) must work on any
  # adapter: a USB adapter's name, wlx<MAC>, differs per adapter.
  untie_wifi_profiles && changed=1 || true
  systemctl daemon-reload
  systemctl enable -q wyse-wifi-portal.service
  if nm_manages_wifi; then
    nmcli connection reload
    if ((changed)) || ! systemctl is-active -q wyse-wifi-portal; then systemctl restart wyse-wifi-portal; fi
    ok "Portal service running"
  else
    ok "Portal installed; it starts after the network phase hands Wi-Fi to NetworkManager"
  fi
}

# Remove interface bindings from every saved client Wi-Fi network (not the hotspot).
# Returns 0 if anything changed. Works for keyfiles and NetworkManager's netplan-backed
# profiles (/etc/netplan/90-NM-*.yaml) alike; falls back to editing keyfiles when
# NetworkManager isn't running (first boot).
untie_wifi_profiles() {
  local changed=1 name uuid type ifname f
  if systemctl is-active -q NetworkManager; then
    while IFS=: read -r name uuid type; do
      [[ $type == 802-11-wireless && $name != wyse-setup ]] || continue
      ifname=$(nmcli -g connection.interface-name connection show "$uuid" 2>/dev/null)
      [[ -n $ifname ]] || continue
      nmcli connection modify "$uuid" connection.interface-name "" && changed=0 \
        && ok "Wi-Fi network '$name' was tied to $ifname; now works on any adapter"
    done < <(nmcli -t -f NAME,UUID,TYPE connection show 2>/dev/null)
  else
    for f in "$NM_CONN_DIR"/*.nmconnection; do
      [[ $(basename "$f") == wyse-setup.nmconnection ]] && continue
      grep -q '^type=wifi' "$f" && grep -q '^interface-name=' "$f" || continue
      backup "$f"; sed -i '/^interface-name=/d' "$f"; changed=0
      ok "$(basename "$f" .nmconnection) now works on any Wi-Fi adapter"
    done
  fi
  return $changed
}

nm_manages_wifi() {
  # NetworkManager must manage the device AND the installer's networkd/wpa_supplicant
  # must have let go of it (otherwise NM shows it "unavailable" forever).
  systemctl is-active -q NetworkManager || return 1
  systemctl list-units --plain --no-legend --state=active 'netplan-wpa*' 2>/dev/null | grep -q . && return 1
  local w st
  for w in $(wifi_ifaces); do   # no Wi-Fi at all is fine (Ethernet-only box)
    st=$(nmcli -t -f DEVICE,STATE device status 2>/dev/null | awk -F: -v d="$w" '$1==d{print $2}')
    [[ -n $st && $st != unmanaged ]] || return 1
    networkctl list --no-legend 2>/dev/null | awk -v d="$w" '$2==d{print $5}' | grep -Eq 'configured|configuring' && return 1
  done
  return 0
}

phase_network() {
  step "Network: NetworkManager runs Wi-Fi and Ethernet"
  local np=/etc/netplan/01-wyse.yaml desired
  desired=$'# Written by setup-wyse.sh: NetworkManager owns all interfaces.\n# Wi-Fi networks live in /etc/NetworkManager/system-connections (wyse-site*).\nnetwork:\n  version: 2\n  renderer: NetworkManager\n'
  local others=() f
  for f in /etc/netplan/*.yaml; do
    [[ $f == "$np" || $(basename "$f") == 90-NM-* ]] || others+=("$f")
  done
  # Compare what netplan resolves, not the file text: NetworkManager's netplan
  # integration rewrites this file (dropping comments) when profiles change.
  local resolved; resolved=$(netplan get 2>/dev/null | tr -s ' \n' ' ')
  if [[ -f $np && $resolved == "network: version: 2 renderer: NetworkManager " && ${#others[@]} -eq 0 ]] \
     && nm_manages_wifi; then
    write_nm_files || nmcli connection reload
    ok "Already switched; nothing to do"
    systemctl is-active -q wyse-wifi-portal || systemctl restart wyse-wifi-portal
    return 0
  fi

  # A pristine copy of the installer's netplan files, taken once: every rollback
  # (including one after a failed second attempt) returns to these.
  local original=$BACKUP_ROOT/netplan-original
  if [[ ! -d $original ]]; then
    mkdir -p "$original"; cp -a /etc/netplan/*.yaml "$original/" 2>/dev/null || true
    chmod 700 "$original"
  fi
  local migrated; migrated=$(migrate_netplan_wifi)
  [[ -n $migrated ]] && ok "Wi-Fi networks carried over: $(echo $migrated | tr ' ' ,)"
  write_nm_files || true

  if [[ -n ${SSH_CONNECTION:-} && $ASSUME_YES -eq 0 && -r /dev/tty ]]; then
    say "   About to hand Wi-Fi to NetworkManager. Your SSH session may pause or drop for"
    say "   up to a minute. If the box can't get back online it restores the old settings"
    say "   within $NET_ROLLBACK_SECS s. Watch progress with: sudo journalctl -fu wyse-net-switch"
    read -rp "   Continue? [y/N] " a </dev/tty; [[ $a == [yY]* ]] || { warn "Network switch skipped"; return 0; }
  fi

  # Do the switch in a separate systemd unit, so it finishes (or rolls back) even if
  # this SSH session dies with the old Wi-Fi connection.
  backup /etc/netplan/*.yaml
  mkdir -p "$BACKUP_DIR"
  local had_net=0; have_internet && had_net=1
  printf '%s' "$desired" > "$BACKUP_DIR/01-wyse.yaml"
  local result=$BACKUP_DIR/net-switch.result
  systemctl reset-failed wyse-net-switch 2>/dev/null || true
  systemd-run --quiet --unit=wyse-net-switch --collect \
    --setenv=BACKUP_DIR="$BACKUP_DIR" --setenv=HAD_NET=$had_net --setenv=WIFI_IFACE="$WIFI_IFACE" \
    --setenv=RESULT="$result" --setenv=ROLLBACK_SECS="$NET_ROLLBACK_SECS" --setenv=NP="$np" \
    --setenv=DESIRED_FILE="$BACKUP_DIR/01-wyse.yaml" --setenv=ORIGINAL="$original" \
    --setenv=OTHERS="${others[*]}" \
    /bin/bash "$SRC_DIR/files/net-switch.sh"
  say "   Switching (log: journalctl -u wyse-net-switch) ..."
  local i
  for ((i = 0; i < NET_ROLLBACK_SECS + 90; i += 3)); do
    [[ -s $result ]] && break; sleep 3
  done
  case $(cat "$result" 2>/dev/null) in
    ok*) ok "$(cat "$result")" ;;
    rolledback*) die "$(cat "$result"). Details: journalctl -u wyse-net-switch" ;;
    *) die "No result from the network switch yet; check: journalctl -u wyse-net-switch" ;;
  esac
  systemctl disable -q systemd-networkd-wait-online.service 2>/dev/null || true
  systemctl is-active -q wyse-wifi-portal || systemctl restart wyse-wifi-portal
}

phase_verify() {
  step "Health check"
  /usr/local/bin/wyse-doctor --brief || warn "wyse-doctor reported problems (see above)"
}

# ================================================================ main
load_config
printf '\n%s=== setup-wyse.sh %s on %s, %s ===%s\n' "$B" "$SETUP_VERSION" "$(hostname)" "$(date -Is)" "$N"
for phase in "${ALL_PHASES[@]}"; do
  [[ $phase == preflight ]] || wanted "$phase" || continue
  CURRENT_PHASE=$phase
  "phase_$phase"
done
CURRENT_PHASE=finished

say ""
say "${B}=== Summary ===${N}"
say "  Box:            $WYSE_HOSTNAME   (setup kit $SETUP_VERSION)"
say "  Accounts:       $ADMIN_USER (admin, sudo)   $CLINIC_USER (regular)"
say "  Setup hotspot:  $HOTSPOT_SSID   $([[ -n $HOTSPOT_PASSWORD ]] && echo "password: $HOTSPOT_PASSWORD" || echo "(open, no password)")"
say "                  then open http://10.42.0.1 if the sign-in page doesn't pop up"
if command -v tailscale >/dev/null && [[ $(ts_state) == Running ]]; then
  say "  Remote:         ssh $CLINIC_USER@$(ts_dns)   then run: clinic-session"
fi
if [[ -n ${COORDINATOR_URL:-} && $COORDINATOR_URL != __unset__ ]]; then
  say "  Scheduled:      on (sudo wyse-session status)"
fi
if ((${#WARNINGS[@]})); then
  say "${Y}  Warnings:${N}"; for w in "${WARNINGS[@]}"; do say "   - $w"; done
else say "${G}  No warnings.${N}"; fi
say "  Log: $LOG   Backups: $BACKUP_DIR"
