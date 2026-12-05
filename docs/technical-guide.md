# Remote ISDi clinic box: technical guide

For tech consultants and administrators at the Madison Tech Clinic. It covers how the
boxes work, how to build new ones, how to run a remote consultation, and how to fix
problems, mostly without anyone technical near the box.

Plain-language material for clients and advocates is in
[advocate-client-guide.md](advocate-client-guide.md) and
[phone-setup-guide.md](phone-setup-guide.md).

---

## 1. What the box is

A **Dell Wyse 3040** thin client (quad-core Atom, 2 GB RAM, 8 or 16 GB eMMC; Wi-Fi is
either the built-in Marvell SDIO card `mlan0` or a USB adapter, see 2e) running
**Ubuntu Server 26.04**. It sits at a partner clinic.
The client's phone plugs into it by USB. A consultant somewhere else connects to it
over Tailscale and uses:

- **ISDi** (`isdi-scanner` on PyPI) to scan the phone for stalkerware, and
- **PhoneView** (`phoneview` on PyPI) to see and operate the phone's screen.

```
 consultant's laptop (Tailscale)                      clinic (anywhere)
 ┌──────────────────────────────┐   WireGuard   ┌────────────────────────────────────┐
 │ browser ── https://wyse-NN… ─┼──────────────▶│ tailscale serve :443  → ISDi  127.0.0.1:6200
 │ terminal ─ ssh clinic@wyse-NN┼──────────────▶│                 :8443 → PhoneView 127.0.0.1:6201
 └──────────────────────────────┘               │ sshd :22                            │
                                                │        USB ── client's phone        │
                                                │ Wi-Fi: clinic network, or the       │
                                                │ Wyse-Setup-NN hotspot when offline  │
                                                └────────────────────────────────────┘
```

Nothing listens on the clinic network except SSH, which accepts **keys only** from there.
ISDi and PhoneView listen on 127.0.0.1 only; `tailscale serve` publishes them inside
the tailnet with HTTPS. Never use `tailscale funnel` (that publishes to the Internet).

### What the setup kit installs

| Piece | Where | Purpose |
|---|---|---|
| `setup-wyse.sh` | repo; copy on the box at `/opt/wyse-setup` | Builds/repairs a box. Idempotent; re-run any time. |
| ISDi + PhoneView | `/opt/phone-gateway/venv`, commands in `/usr/local/bin` | `pip install "isdi-scanner[phoneview]"` |
| Wi-Fi portal | `/opt/phone-gateway/wyse_wifi_portal.py`, `wyse-wifi-portal.service` | Hotspot + web page to join a Wi-Fi network |
| `clinic-session` | `/usr/local/bin` | Starts ISDi for a consultation and prints the link |
| `wyse-doctor` | `/usr/local/bin` | Health check with suggested fixes |
| `wyse-seal` | `/usr/local/sbin` | Prepares a box for golden-image capture |
| `wyse-firstboot` | `wyse-firstboot.service` | One-time identity reset on a restored clone |
| Settings | `/etc/wyse/wyse.conf` | Remembered options (hostname, users, hotspot) |
| Log | `/var/log/wyse-setup.log` | Every setup run |

### Accounts and SSH

| Account | Rights | SSH with key | SSH with password |
|---|---|---|---|
| admin (e.g. `rahul`) | sudo | from anywhere | **only over Tailscale** |
| `clinic` | regular user; `plugdev` for USB phones; no sudo | from anywhere | **only over Tailscale** |
| `root` | — | never | never |
| anyone else | — | never (`AllowGroups wyse-ssh`) | never |

Why passwords are Tailscale-only: at clinics the box is usually on shared guest
Wi-Fi, and its setup hotspot is open. Tailscale traffic already proves the device
belongs to the tailnet, so a password there is a second factor, not the only one.
To also allow passwords from a network (e.g. at the lab), re-run with
`--ssh-password-from 192.168.1.0/24`.

The rules live in `/etc/ssh/sshd_config.d/10-wyse.conf` (sshd takes the first value
it reads, so this file beats `50-cloud-init.conf`). The setup script checks the
result with `sshd -T` before reloading and restores the old file if it is wrong.

---

## 2. Building a box

There are two routes. The **script** is the source of truth; the **golden image** is a
faster way to copy a box that the script built.

### 2a. From a fresh Ubuntu install (≈ 45 min)

1. **BIOS** (power on, tap **F2**; the Dell default BIOS password is often `Fireport`):
   - *Power Management → AC Recovery*: **Power On**. A box that stays off after a
     power cut is the most common "remote box is dead" cause.
   - *Boot*: UEFI, USB boot enabled. Secure Boot can stay on.
2. **Install Ubuntu Server 26.04** from USB (tap **F12** for the boot menu):
   minimized install is fine; enable **OpenSSH server**; create the **admin** account
   (this becomes the sudo account); connect Wi-Fi or Ethernet in the installer.
   Use the whole eMMC, no LVM.
3. **Copy the kit and run it** (from your laptop):

   ```bash
   scp -r remote-isdi-setup admin@<box-ip>:
   ssh admin@<box-ip>
   sudo ./remote-isdi-setup/setup-wyse.sh --hostname wyse-03
   ```

   It asks for a password for the `clinic` account (or set `WYSE_CLINIC_PASSWORD`
   in the environment), then for **Tailscale**: it prints a login link; open it and
   approve the machine. You can skip that (Ctrl-C) and later run
   `sudo /opt/wyse-setup/setup-wyse.sh --only tailscale`. With a pre-approved,
   tagged auth key: `--tailscale-authkey tskey-…`.

   If the install has the eMMC drivers missing from the initramfs the script stops
   with **DO NOT REBOOT**: do not reboot until `--only boot` succeeds, or the box
   won't find its disk.

4. **Network switch.** The last phase moves Wi-Fi/Ethernet from the installer's
   networkd to NetworkManager (needed for the hotspot). It runs in its own systemd
   unit, keeps the Wi-Fi network you installed with, and **rolls back by itself** if
   the box isn't online again within 150 s. Your SSH session may pause or drop for a
   few seconds; the box keeps its IP in our tests.
5. Read the summary. It should say **No warnings** (Tailscale aside if skipped).
6. Label the box (see 2c) and reboot once to prove it comes back by itself.

Useful options: `--only PHASES`, `--skip PHASES` (phases: `preflight base boot users
ssh apps tailscale tools portal network verify`), `--isdi-version "==1.1.0"`,
`--hotspot-password …` (default: open hotspot), `--timezone`.

### 2b. Golden image with Clonezilla (≈ 15 min per box)

Make the image from an **8 GB** box (wyse-02). An image from a 16 GB eMMC will not
restore onto an 8 GB one; the other way round works and the clone grows its file
system to fill the disk on first boot.

**Prepare the master**

1. Build it with the script (2a) and check `sudo wyse-doctor` is clean.
2. Seal it:

   ```bash
   sudo wyse-seal               # add --keep-wifi to keep the lab Wi-Fi in the image
   ```

   This removes the Tailscale login, SSH host keys, machine-id, adb keys, iPhone
   pairing records, ISDi data and logs, setup backups (which contain Wi-Fi
   passwords), saved Wi-Fi (unless `--keep-wifi`), the `clinic` password, shell
   history and the swap file; arms the first-boot service; and powers off.
   **Do not boot the master normally before capturing**, or it un-seals itself
   (then just run `wyse-seal` again).

**Capture**

3. Boot Clonezilla Live (use the Ubuntu-based "alternative" stable ISO so Secure Boot
   works) from USB via **F12**. Choose *device-image → savedisk*, save to a second USB
   drive, compression `-z9p` (zstd), and let it check the image. The image is about
   2–3 GB.
4. Optional but recommended: in Clonezilla, create a **restore-only USB**
   (*Lite-server / recovery-iso-zip* → "create recovery Clonezilla live") with the
   image inside and the target disk preset to the eMMC. Imaging a box then is: plug
   in, F12, choose the USB, wait, power off.

**Restore and personalize each new box**

5. Set the BIOS options from 2a step 1. Restore the image to the eMMC (`mmcblk0` on
   16 GB models, `mmcblk1` on 8 GB ones; Clonezilla shows both; pick the ~7.3 GB or
   ~14.7 GB disk, never the 4 MB `boot0/boot1` partitions).
6. Boot it. **First boot** (`wyse-firstboot.service`, ~1 min extra) generates new SSH
   host keys and machine-id, grows the root file system, recreates swap, names the box
   after its Dell service tag (e.g. `wyse-fk5gf33`) with a matching open hotspot
   (`Wyse-Setup-FK5GF33`), and disables itself.
7. Get it online: either Ethernet, or join the `Wyse-Setup-…` hotspot from a phone and
   pick your Wi-Fi (section 4), or it is already online if you sealed with
   `--keep-wifi`. To find its IP address, use the router's client list (look for
   `wyse-<tag>`); the box doesn't announce itself with mDNS, so `wyse-<tag>.local`
   won't resolve. You can also plug in a monitor and run `hostname -I`.
8. Personalize:

   ```bash
   sudo /opt/wyse-setup/setup-wyse.sh --hostname wyse-03
   ```

   This renames the box and hotspot, asks for the new `clinic` password, upgrades
   ISDi/PhoneView, and enrolls Tailscale. Then label it (2c).

Rebuild the golden image from scratch (2a) for each new kit version rather than
patching an old image forever.

### 2c. Label and record each box

Stick on the box: **name** (`wyse-03`), **setup Wi-Fi name** (`Wyse-Setup-03`), and
"open with a phone: http://10.42.0.1". Record privately: Dell service tag, Wi-Fi MAC,
`clinic` password, which clinic it went to.

### 2d. Tailscale admin console (once per tailnet, once per box)

- DNS: **MagicDNS** and **HTTPS Certificates** on (needed by `tailscale serve`).
- Access rules: only consultants may reach the boxes, and only on SSH and the two web
  ports:

  ```json
  {
    "groups":    { "group:consultants": ["alice@example.org", "bob@example.org"] },
    "tagOwners": { "tag:clinic-box": ["autogroup:admin"] },
    "grants": [
      { "src": ["group:consultants"], "dst": ["tag:clinic-box"], "ip": ["tcp:22", "tcp:443", "tcp:8443"] }
    ]
  }
  ```

  (ISDi's `remote.md` calls the tag `tag:clinic-laptop`; any name works if the rule
  and the machines agree.)
- For each box: add the tag `tag:clinic-box` and **Disable key expiry**. Otherwise it
  drops off the tailnet after 180 days and someone must be physically present to fix
  it. `wyse-doctor` warns 30 days ahead.
- Before re-enrolling a re-imaged box, **delete the old machine** with the same name,
  or it comes back as `wyse-03-1` (the script warns when this happens).

---

### 2e. Wi-Fi: built-in card or USB adapter

Some Wyse 3040s have no Wi-Fi card. A USB Wi-Fi adapter works instead, with no extra
software: Ubuntu's kernel has the drivers (`rtw88`) and firmware. The kit doesn't care
which Wi-Fi interface it gets: the portal picks one every few seconds (one that is
connected; else one that can run a hotspot, built-in before USB). The hotspot and saved
networks aren't tied to an interface, so an adapter can be swapped, or moved to another
box, and the box rejoins its Wi-Fi within seconds.

Tested on 2026-11-19 (upload from the box to a PC on the same 2.4 GHz network; a
PhoneView session needs about **5 Mbit/s**: Android video 4 Mbit/s by default, iPhone
screenshots about 1.5 Mbit/s):

| Adapter | USB ID / driver | Antennas, bus | Upload | Hotspot |
|---|---|---|---|---|
| Built-in `mlan0` | Marvell SDIO, `mwifiex_sdio` | 2×2, SDIO | 31–35 Mbit/s | yes |
| "AC tiny" (nano dongle) | `0bda:c811` RTL8821CU, `rtw88_8821cu` | 1×1, USB 2 | 32–34 Mbit/s (29 via Tailscale) | yes, tested with a phone |
| "Dual Band – antenna" | `0bda:b82c` RTL8822BU, `rtw88_8822bu` | 2×2, USB 3 | 58–68 Mbit/s | yes (AP mode) |
| "AC antenna" | `0bda:c811` RTL8821CU + external antenna | 1×1, USB 2 | not measured: saw the network at 24 % in a test next to a USB 3 adapter | yes (AP mode) |

Recommendation: **AC tiny** as the standard adapter (cheapest, as fast as the built-in
card, 6× the needed speed). Use the **Dual Band** adapter where the box must sit far from
the clinic's router. Use one model per role so remote troubleshooting stays simple.

Placement: plug the adapter into a **USB 2 port away from any USB 3 device** (USB 3 is a
known source of 2.4 GHz interference), and keep the client's phone in another port. Check
the result with `wyse-doctor` (it lists every adapter, its driver, and whether it can run
the hotspot) and `iw dev <interface> link` (signal better than about -70 dBm is fine).

Any adapter whose `iw phy` lists `* AP` under "Supported interface modes" and has an
in-kernel driver should work; avoid adapters that need out-of-tree drivers (DKMS), which
break on kernel updates at boxes nobody can visit.

## 3. Running a remote consultation

**Consultant**, on a laptop signed in to Tailscale:

```bash
ssh clinic@wyse-03            # MagicDNS short name, or wyse-03.<tailnet>.ts.net
tmux                          # optional: keeps ISDi running if your SSH drops
clinic-session
```

`clinic-session` lists phones it can see, then prints a link like
`https://wyse-03.<tailnet>.ts.net/?token=…`. Open it in your browser: ISDi signs you
in and removes the token from the address bar. The **PhoneView** button opens the
live screen in a new tab (`…:8443`), already signed in. Only one PhoneView tab can
control the phone at a time.

**At the clinic** (client, with the advocate): plug the phone into the box with a data
cable and follow [phone-setup-guide.md](phone-setup-guide.md): Android → *USB
debugging* and **Allow** (leave "Always allow" unticked); iPhone → **Trust**, plus
*Developer Mode* if PhoneView is needed. The client can stop at any time by unplugging.

**Ending:** press **Close App and End Session** in ISDi (or Ctrl-C in the terminal).
This stops PhoneView too and invalidates the links; PhoneView screenshots are deleted
(download the PDF first). `clinic-session` then prints the clean-up steps for the
phone; make sure the client does them:

- Android: *Developer options → Revoke USB debugging authorizations*, USB debugging off.
- iPhone: *Settings → General → Transfer or Reset iPhone → Reset → Reset Location &
  Privacy*, then Developer Mode off.

**Data on the box.** ISDi keeps its database and scan results in the clinic account
(`/home/clinic/.local/share/isdi`). PhoneView keeps an audit log of who viewed which
phone and when (`~/.cache/isdi/logs/phoneview-audit.jsonl`). Agree with the clinic how
long these are kept; `isdi reset` (as `clinic`) deletes ISDi's data.

### Scheduled sessions (no SSH needed)

Instead of `clinic-session`, a box can start ISDi by itself for consultations booked
in the clinic calendar. The coordinator's side (booking, approving boxes, adding
consultants, reading the Sessions tab) is in
[coordinator-guide.md](coordinator-guide.md).

**Turn it on for a box** with the web-app address of the coordinator-program (Clinic
boxes sheet → **Clinic boxes → Set up** shows it):

```bash
sudo /opt/wyse-setup/setup-wyse.sh --only schedule \
     --coordinator-url https://script.google.com/macros/s/<deployment id>/exec
```

This installs `wyse-session` and its timer, and makes the box's secret
(`/etc/wyse/coordinator.token`, root only; the sheet keeps only its SHA-256). The box
then appears in the **Boxes** tab; the coordinator ticks **approved**. `""` as the
URL turns scheduled sessions off again.

**What the box does.** `wyse-session.timer` runs `wyse-session poll` every minute:

- it asks the coordinator-program (HTTPS POST, outbound only) whether a session is
  due, at most every 5 minutes, every minute near and during a session;
- inside a session's window (start − 60 min to end + 60 min) it writes a fresh
  `ISDI_ACCESS_TOKEN` to `/run/wyse-session/isdi.env`, starts `wyse-isdi.service`
  (ISDi as `clinic` on 127.0.0.1:6200) and reports the link, which is emailed to the
  consultants;
- it ends the session when ISDi exits cleanly (**Close App and End Session**), at the
  scheduled end + 60 min (also with no network), or when the consultation is cancelled.
  A crash is restarted up to three times. An ended session is not restarted.
- every end wipes: ISDi's data, config, temp files and logs (its app database is
  kept), the clinic account's adb keys and pymobiledevice3 pairings, usbmuxd's iPhone
  pairing records, and it turns off Developer options, Wireless debugging and USB
  debugging on any authorised Android phone still plugged in.

`clinic-session` still works for ad-hoc sessions; the scheduler doesn't start while
port 6200 is in use. `wyse-seal` removes the token, so every clone registers itself.

| Task | Command |
|---|---|
| State, last contact, running session | `sudo wyse-session status` |
| Watch it | `journalctl -u wyse-session -f`, `journalctl -u wyse-isdi -f` |
| End the running session now (and wipe) | `sudo wyse-session stop` |
| The token fingerprint shown in the Boxes tab | `sudo wyse-session fingerprint` |
| Box refused ("denied") after re-imaging | clear its `token_sha256` in the Boxes tab, then re-approve |

---

## 4. Getting a box onto a clinic's Wi-Fi (for clinic staff)

The box joins Wi-Fi by itself if it knows the network. If it doesn't (new clinic, or the
Wi-Fi password changed), it opens its own Wi-Fi network for setup:

1. Plug the box in and wait 3 minutes.
2. On a phone, open Wi-Fi settings and join **Wyse-Setup-NN** (no password).
3. A "Sign in to network" page should open. If not, open a browser and go to
   **http://10.42.0.1**.
4. Pick the clinic's Wi-Fi from the list (or type its name), enter its password, tap
   **Connect to Wi-Fi**. The setup network disappears; this is expected.
5. If the setup network comes back after a minute, the password was wrong: start
   again at step 2. (The box keeps any network that worked before.)

Not supported: Wi-Fi that needs a username (WPA-Enterprise, eduroam) or a "click to
accept" page. Use another network, a phone hotspot, or Ethernet. **Ethernet always
works**: plug a cable into the box and it takes priority over Wi-Fi.

### How the portal decides what to do

`wyse-wifi-portal.service` loops every ~10 s:

| Situation | What it does |
|---|---|
| Online over Wi-Fi or Ethernet | Nothing |
| Just booted | Waits 45 s for saved networks to connect |
| No network | First tries the saved networks (at most every 5 min); then scans (the radio can't scan while it is a hotspot), starts the hotspot `Wyse-Setup-NN` at 10.42.0.1, serves the setup page on port 80; DNS answers every name with 10.42.0.1 so phones show the sign-in page |
| Hotspot up, nobody using it for 5 min (`WYSE_RETRY_SAVED_SECONDS=300`) | Drops the hotspot for ~40 s and tries each saved network (the router may just have been rebooting); refreshes the scan list; brings the hotspot back if none works |
| On Wi-Fi, but no Internet and Tailscale offline for 15 min (`WYSE_NO_INTERNET_SECONDS=900`), and no ISDi/PhoneView running | Starts the hotspot so staff can choose another network (then the 5-minute retry applies) |
| A typed password fails | Restores the previously working profile, brings the hotspot back, shows an error on the page |

Tune the timings in `/etc/systemd/system/wyse-wifi-portal.service`
(`WYSE_NO_INTERNET_SECONDS=0` disables the no-Internet fallback), then
`sudo systemctl daemon-reload && sudo systemctl restart wyse-wifi-portal`.

---

## 5. Maintenance

| Task | Command |
|---|---|
| Health check | `wyse-doctor` (full: `sudo wyse-doctor`; for a ticket: `sudo wyse-doctor --share`) |
| Upgrade ISDi/PhoneView | `sudo /opt/wyse-setup/setup-wyse.sh --only apps` (pin with `--isdi-version "==X.Y.Z"`) |
| Re-apply everything | `sudo /opt/wyse-setup/setup-wyse.sh` (settings come from `/etc/wyse/wyse.conf`) |
| Install the newest kit release | `sudo wyse-doctor --update` (when no session runs; checks the release's signature against `/etc/wyse/kit-signers`, runs the phases in `UPDATE_PHASES`, puts the old kit back if that fails). `wyse-doctor` warns when a release is available. |
| Deploy a kit by hand (or the first time) | `scp -r remote-isdi-setup admin@wyse-03:` then `sudo ./remote-isdi-setup/setup-wyse.sh` (it refreshes `/opt/wyse-setup`) |
| Change the `clinic` password | `sudo passwd clinic` |
| See saved Wi-Fi | `nmcli connection show` (profiles `wyse-site*`) |
| Add a Wi-Fi remotely (before moving a box) | `sudo nmcli connection add type wifi con-name wyse-site-2 ssid "Name" wifi-sec.key-mgmt wpa-psk wifi-sec.psk "password"` (no `ifname`, so it works on any adapter) |
| Logs | `journalctl -u wyse-wifi-portal`, `journalctl -u NetworkManager`, `/var/log/wyse-setup.log` |

**Publishing a kit release** (maintainers): bump `SETUP_VERSION` in `setup-wyse.sh`
(`YYYY.MM.DD`, or `YYYY.MM.DD.N`), list in `UPDATE_PHASES` the phases the change needs
(default `tools,schedule`), commit and push, then run `tools/release.sh`. It builds
`wyse-kit.tar.gz` from git, signs it with the kit signing key, and publishes it as a
GitHub release. The key is made once with `tools/release.sh --init-key`, which also
writes `files/kit-signers`; boxes only trust a key that a kit they already run put
there, so the first kit with `files/kit-signers` must be deployed by hand. Keep the
private key (`~/.ssh/wyse-kit-signing`) safe and protected by a passphrase: anyone
holding it can install code on every box.

Security updates install automatically (unattended-upgrades) but the box never reboots
by itself; `wyse-doctor` says when a reboot is waiting. Reboot when no session runs:
`sudo reboot` (back in ~2 minutes). Old kernels are removed automatically so the small
eMMC doesn't fill up; journald is capped at 80 MB.

---

## 6. Troubleshooting

Start with `sudo wyse-doctor`: it checks the things below and prints a fix for each
problem. Commands assume you are logged in as the admin.

### 6a. You can't reach the box at all

The box is not on the tailnet (Tailscale admin console shows it offline). Work through
this with someone at the clinic, in this order:

1. **Is it powered?** Blue power light on the front. If not: check the plug; press the
   power button; set *AC Recovery = Power On* in the BIOS when you can.
2. **Power-cycle it**: unplug power 10 s, plug back in, wait 3 minutes. (This also
   recovers the Wi-Fi chip, which occasionally fails to start after a warm reboot.)
3. **Can they see `Wyse-Setup-NN` in their phone's Wi-Fi list?**
   - **Yes** → the box is fine but has no working network. Do section 4 with them.
     Most often: the clinic changed its Wi-Fi password, or the box was moved.
   - **No, even after 5 minutes** → the box is either online (but Tailscale isn't
     working: see 6c), or its Wi-Fi isn't working. Ask them to plug in an **Ethernet**
     cable from the router; that usually brings it back immediately.
4. Still nothing: have the box shipped back, or ask someone to plug in a monitor and
   keyboard and send a photo of the screen.

### 6b. Network and Wi-Fi

| Symptom (wyse-doctor) | Cause / fix |
|---|---|
| "NetworkManager doesn't manage mlan0" | The network phase hasn't run or was rolled back: `sudo /opt/wyse-setup/setup-wyse.sh --only network`; read `journalctl -u wyse-net-switch` |
| NM shows mlan0 *unavailable* and log says "wpa_supplicant couldn't grab this interface" | The installer's `netplan-wpa-mlan0` supplicant is still running. The network phase stops it; by hand: `sudo systemctl stop 'netplan-wpa*'; sudo systemctl restart systemd-networkd NetworkManager` |
| Ethernet shows *unmanaged* right after the switch | Stale udev rule in `/run/udev/rules.d/90-netplan.rules`; fixed on reboot, or: `sudo rm /run/udev/rules.d/90-netplan.rules; sudo udevadm trigger -c change -s net; sudo nmcli device set enp1s0 managed yes` |
| "No Wi-Fi interface" (built-in card) | Driver (`mwifiex_sdio`) failed to load the firmware. Cold boot (unplug power). `dmesg | grep -i mwifiex`. Or plug in a USB adapter (2e) |
| "No Wi-Fi interface" with a USB adapter plugged in | Unsupported adapter or missing firmware: `lsusb`, `sudo dmesg | grep -iE 'rtw|firmware' | tail`. Use a tested adapter (2e) |
| "can't run a hotspot (no AP mode)" | That adapter can't host the setup page; use one from the table in 2e |
| Portal log: "interface names of the device and the connection didn't match" | A saved network is tied to another adapter (added by hand with `ifname`). `sudo /opt/wyse-setup/setup-wyse.sh --only portal` unties all of them |
| Weak signal or slow with a USB adapter | Move it to a USB 2 port away from USB 3 devices; for distance use the 2×2 Dual Band adapter; check `iw dev <if> link` |
| Setup hotspot is ON | No known network reachable. Section 4 with local staff |
| "Captive portal is probably intercepting" / no Internet | Guest Wi-Fi with an accept page. Not supported: choose another network |
| Weak signal (< 35 %) | Move the box, or Ethernet |
| DNS fails but Wi-Fi is connected | `sudo systemctl restart systemd-resolved` (seen once after an aborted boot) |
| Box flips between hotspot and Wi-Fi every ~20 min | Wi-Fi joins but has no Internet and Tailscale can't connect (firewall blocks it). Use another network; or set `WYSE_NO_INTERNET_SECONDS=0` |
| Network switch rolled back | It returns to the installer's config (pristine copy in `/var/backups/wyse-setup/netplan-original`). Check `journalctl -u wyse-net-switch`; fix and re-run `--only network` |

### 6c. Tailscale

| Symptom | Fix |
|---|---|
| "Tailscale is NeedsLogin" | `sudo tailscale up --hostname=$(hostname)` and approve the link; or `--only tailscale` |
| Logged in but "not reaching Tailscale's servers" | No Internet, or the clinic firewall blocks it (Tailscale needs outbound UDP 41641 or falls back to HTTPS 443; very strict networks may still block it) |
| Key expires soon | Admin console → Machines → the box → **Disable key expiry** |
| Name is `wyse-03-1` | Delete the stale `wyse-03` machine in the console, then `sudo tailscale set --hostname=wyse-03` and `--only tailscale` (serve config follows the name) |
| "tailscale serve for ISDi (443) missing" | `sudo /opt/wyse-setup/setup-wyse.sh --only tailscale` |
| Browser can't open `https://wyse-03…` | Is your laptop on the tailnet and allowed by the access rule? Is ISDi running (`clinic-session`)? "502 Bad Gateway" means ISDi isn't running |
| HTTPS certificate error | Turn on MagicDNS + HTTPS Certificates in the admin console |
| FUNNEL is on | `sudo tailscale funnel reset`. Never use funnel |

### 6d. SSH and accounts

| Symptom | Fix |
|---|---|
| `Permission denied (publickey)` with a password | You are not coming over Tailscale (passwords are Tailscale-only). Use the `.ts.net` name or 100.x address, or an SSH key |
| Password refused over Tailscale | Wrong password, or the account isn't in group `wyse-ssh` (`sudo usermod -aG wyse-ssh <user>`) |
| Locked out completely but Tailscale works | Use Tailscale's admin console to confirm the box is online; someone at the box with keyboard + monitor can log in as the admin at the console |
| Host key changed warning after re-imaging | Expected: clones get new host keys. `ssh-keygen -R wyse-03` |

### 6e. Phones, ISDi and PhoneView

| Symptom | Fix |
|---|---|
| `clinic-session`: "ISDi is already running" | Another session is open. End it in that browser; or as admin `sudo ss -ltnp 'sport = :6200'` and stop that process |
| Android "unauthorized" | Phone locked or prompt dismissed: unlock, unplug/replug, tap **Allow**. Still nothing: *Revoke USB debugging authorizations*, toggle USB debugging, replug |
| Android not listed at all | Charge-only cable (most common), USB debugging off, or USB mode prompt not answered. `lsusb` should show the phone |
| iPhone listed but "not readable" | Unlock and tap **Trust**; if it was dismissed: replug. `idevicepair pair` (as clinic) re-asks |
| Apple device in `lsusb` but not in `idevice_id -l` | `sudo systemctl restart usbmuxd`, replug |
| PhoneView: iPhone screen view needs Developer Mode | Follow the steps PhoneView shows; the *Reveal Developer Mode setting* button makes the toggle appear |
| PhoneView: no video | Open it via the `https://…ts.net:8443` link (browsers decode video only on HTTPS or localhost) |
| PhoneView: Xiaomi taps do nothing | Also enable *USB debugging (Security settings)* |
| PhoneView button greyed out in ISDi | `sudo /opt/wyse-setup/setup-wyse.sh --only apps` |
| ISDi slow to start the first time | It downloads a 48 MB app database; the apps phase pre-fetches it for `clinic` |

### 6f. Boot and disk

| Symptom | Fix |
|---|---|
| Setup says **DO NOT REBOOT** (eMMC drivers missing) | `sudo /opt/wyse-setup/setup-wyse.sh --only boot`; reboot only after it succeeds. Config: `/etc/dracut.conf.d/wyse-emmc.conf` |
| Box stuck at boot, "no root device" / emergency shell | The initramfs lacks `mmc_block`/`sdhci`. Boot an Ubuntu live USB, chroot into the eMMC root, run `dracut --force --regenerate-all` |
| Boot pauses ~4 min on "First boot of a Wyse restored…" | The first-boot step is stuck; it times out and disables itself. Check `journalctl -b -u wyse-firstboot` |
| Disk nearly full | `sudo apt-get clean; sudo journalctl --vacuum-size=30M; sudo apt-get autoremove --purge`; check `du -xhd1 / | sort -h` |
| Clock not synchronised | NTP blocked by the network; Tailscale/HTTPS may fail. Try another network |

### Collecting information for help

```bash
sudo wyse-doctor --share > /tmp/doctor.txt     # IPs, UDIDs and tokens masked
sudo journalctl -b -u wyse-wifi-portal -u NetworkManager --no-pager | tail -200
```

---

## 7. Security notes

- **Who can reach the box:** tailnet members allowed by the access rule. From the clinic
  LAN or the setup hotspot only SSH with a key is possible; no web service listens there
  except the setup page, which only exists while the box has no network.
- **Who can use a phone:** only during a session someone started with
  `clinic-session`, with that run's random token, and only after the phone's owner
  unlocked the phone and tapped Allow/Trust. Unplugging ends it.
- **Open setup hotspot:** anyone nearby can join it while the box is offline and could
  point the box at a different Wi-Fi network. That gains them nothing on the box (SSH
  needs a key from there; ISDi/PhoneView are loopback-only; Tailscale traffic is
  end-to-end encrypted and authenticated) but can take the box offline until someone
  runs the portal again. Set `--hotspot-password` if that matters at a site.
- **Local access to the box** (console, or the shared `clinic` password) gives access
  to phones plugged into it and to ISDi's stored scan data. Keep the `clinic` password
  among consultants; change it with `sudo passwd clinic` when someone leaves.
- **Clones:** always `wyse-seal` before capturing, so boxes don't share SSH host keys,
  Tailscale identity, or the adb key phones remember.

---

## 8. Tested on hardware

### 2026-11-19: USB Wi-Fi

- The "AC tiny" adapter (RTL8821CU) as client and as hotspot; 32–34 Mbit/s upload.
- Box with the built-in card removed (driver blocked): portal switched to the USB adapter;
  after unplugging and replugging the adapter the box was back online in 14 s.
- A Wyse with no Wi-Fi card, running on the USB adapter: setup hotspot came up, a phone
  joined it and set the Wi-Fi through the page, box went online.
- Reboots of boxes with the built-in card and with USB adapters; NetworkManager picks the
  adapter by itself.
- A hand-made Wi-Fi profile tied to a removed adapter is untied by the portal phase.

### 2026-11-09

On wyse-01 (16 GB) and wyse-02 (8 GB), Ubuntu 26.04.1, kernel 7.0.0-42:

- Full setup from the installer's networkd configuration to NetworkManager over a Wi-Fi
  SSH session, with the same IP afterwards; re-run is a no-op; survives reboot.
- Hotspot cycle: Wi-Fi dropped → 14 networks cached → `Wyse-Setup-02` up in 16 s →
  after 5 idle minutes rejoined the saved network automatically.
- Seal → reboot as a clone: new SSH host keys and machine-id, hostname
  `wyse-fk5gf33`, hotspot `Wyse-Setup-FK5GF33`, swap recreated, first-boot disabled
  itself; personalization back to `wyse-02`.
- SSH: `clinic` password login works over Tailscale and is refused from the LAN;
  `clinic` has no sudo.
- `clinic-session` → link via `tailscale serve` → ISDi signs in (403 without token).

Not yet tested: a real Clonezilla capture/restore onto a 16 GB box (growing the file
system is implemented but only exercised as "already full"); joining a network through
the portal page from a phone; a phone scan through the box.
