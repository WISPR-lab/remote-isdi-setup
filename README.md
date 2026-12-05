# Remote ISDi clinic box: setup kit

Turns a Dell Wyse 3040 running Ubuntu Server 26.04 into a box that a Madison Tech
Clinic consultant can use from anywhere. The consultant runs
[ISDi](https://pypi.org/project/isdi-scanner/) and
[PhoneView](https://pypi.org/project/phoneview/) on it, against a client's phone
plugged in by USB, over Tailscale.

```bash
scp -r remote-isdi-setup admin@<box-ip>:
ssh admin@<box-ip>
sudo ./remote-isdi-setup/setup-wyse.sh --hostname wyse-03
```

The script can be run again safely, and settings are remembered between runs.
`--help` lists the options.

## Documents

| For | Document |
|---|---|
| Tech consultants and admins: building boxes, golden image, sessions, troubleshooting | [docs/technical-guide.md](docs/technical-guide.md) |
| Clinic coordinator: booking consultations so the box starts by itself, adding boxes and consultants | [docs/coordinator-guide.md](docs/coordinator-guide.md) |
| Advocates and clients: what happens, how remote access is protected, how to tell it is happening | [docs/advocate-client-guide.md](docs/advocate-client-guide.md) |
| Clients: turning on USB debugging / Developer Mode (with pictures), and off again | [docs/phone-setup-guide.md](docs/phone-setup-guide.md) |
| Short version of the phone steps (also shown in PhoneView) | [docs/phone-setup-condensed.md](docs/phone-setup-condensed.md) |

## Layout

```
setup-wyse.sh                 the installer (phases: preflight base boot users ssh apps
                              tailscale tools portal network verify)
files/wyse_wifi_portal.py     Wyse-Setup-NN hotspot + Wi-Fi setup page
files/wyse-wifi-portal.service
files/net-switch.sh           networkd → NetworkManager switch with automatic rollback
files/clinic-session          start ISDi for a consultation, print the link
files/wyse-doctor             health check with fixes; --update installs a signed kit release
files/wyse-session(.service,.timer), wyse-isdi.service
                              scheduled sessions: ask the coordinator-program, run ISDi, wipe
apps-script/                  the coordinator-program (Google Apps Script) and its tests
tools/release.sh              build, sign and publish a kit release
files/wyse-seal               prepare a golden image (Clonezilla)
files/wyse-firstboot(.service) new identity for a restored clone
files/clonezilla/             auto-restore USB: wyse-autorestore.sh (copy to the stick's
                              root) and the boot menus (boot/grub/grub.cfg,
                              syslinux/syslinux.cfg) that run it by default
files/motd-wyse               login message
tests/test_portal.py          python3 -m unittest discover -s tests
legacy/setup-wyse3040.sh      the first prototype (superseded)
```

## What you get on the box

- Accounts: the installer's **admin** account (sudo), and **clinic**, a regular account
  for consultants with no sudo. Password SSH logins work **only over Tailscale**. From
  anywhere else, including the clinic LAN and the setup hotspot, only SSH keys work.
  Root can't log in.
- `isdi`, `phoneview`, `clinic-session`, `wyse-doctor` for every user.
- `tailscale serve`: `https://<box>.<tailnet>.ts.net` → ISDi, `:8443` → PhoneView,
  inside the tailnet only.
- NetworkManager runs Wi-Fi and Ethernet. Ethernet is preferred when plugged in. Wi-Fi
  power saving is off. A client's phone can never become the box's Internet connection.
- Wi-Fi: the built-in card or a USB adapter (tested: Realtek RTL8821CU "AC tiny" and
  RTL8822BU "Dual Band"); the kit picks whichever is present, and adapters can be swapped.
  See [docs/technical-guide.md](docs/technical-guide.md) section 2e.
- If the box has no network, an **open** `Wyse-Setup-NN` hotspot comes up with a setup
  page at http://10.42.0.1. While nobody uses the hotspot, the box retries its saved
  networks every 5 minutes.
- Small-eMMC care: logs are capped, old kernels are removed automatically, and security
  updates install automatically with no automatic reboots. The box reboots by itself
  after a kernel panic.
