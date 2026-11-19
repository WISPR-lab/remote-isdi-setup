#!/usr/bin/env python3
"""Wyse 3040 local Wi-Fi setup portal. Python stdlib + NetworkManager CLI.

Run as root (systemd unit wyse-wifi-portal.service), with a NetworkManager hotspot
profile named wyse-setup (written by setup-wyse.sh). The HTTP listener binds only to
the hotspot's private address.

Behaviour:
  * Box online (Wi-Fi or Ethernet): do nothing.
  * Box offline: scan, start the Wyse-Setup-NN hotspot, serve the setup page.
  * While the hotspot is up and nobody is using the page, retry the saved Wi-Fi
    networks every WYSE_RETRY_SAVED_SECONDS (the clinic router may simply have
    been rebooting).
  * Connected to Wi-Fi but without Internet (and Tailscale offline) for
    WYSE_NO_INTERNET_SECONDS, and no ISDi/PhoneView session running: fall back to
    the hotspot so local staff can pick another network. 0 disables this.
"""
import configparser
import html
import json
import logging
import os
from pathlib import Path
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

# 'auto' (default): use whichever Wi-Fi interface is present (built-in mlan0 or a USB
# dongle such as wlx90de80559b80), re-checked every cycle so a dongle can be swapped.
IFACE_SETTING = os.environ.get('WYSE_WIFI_IFACE', 'auto') or 'auto'
IFACE = '' if IFACE_SETTING == 'auto' else IFACE_SETTING
HOTSPOT = 'wyse-setup'
IP = '10.42.0.1'
PORT = 80
BOOT_GRACE = int(os.environ.get('WYSE_BOOT_GRACE_SECONDS', '45'))
RETRY_SAVED = int(os.environ.get('WYSE_RETRY_SAVED_SECONDS', '300'))
PORTAL_IDLE = int(os.environ.get('WYSE_PORTAL_IDLE_SECONDS', '180'))
NO_INTERNET = int(os.environ.get('WYSE_NO_INTERNET_SECONDS', '900'))
SESSION_PORTS = (6200, 6201)  # ISDi, PhoneView: never pull the network from under them
STATE_DIR = Path('/var/lib/wyse-wifi-portal')
SCAN_FILE = STATE_DIR / 'networks.json'
PROFILE_FILE = Path('/etc/NetworkManager/system-connections/wyse-site.nmconnection')
log = logging.getLogger('wyse-wifi-portal')
logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
change_lock = threading.Lock()
server = None
last_error = ''
scanning = False
last_request = 0.0  # monotonic time of the last portal HTTP request


def nm(*args, timeout=35):
    return subprocess.run(['nmcli', *args], capture_output=True, text=True,
                          timeout=timeout, check=False)


def current_profile():
    if not IFACE:
        return ''
    p = nm('-g', 'GENERAL.CONNECTION', 'device', 'show', IFACE, timeout=8)
    return p.stdout.strip() if p.returncode == 0 else ''


def ethernet_connected():
    # Check a live Ethernet link, not the Tailscale tunnel or an inactive cable.
    p = nm('-t', '-f', 'DEVICE,TYPE,STATE', 'device', 'status', timeout=8)
    return any(':ethernet:connected' in line for line in p.stdout.splitlines())


def hotspot_active():
    return current_profile() == HOTSPOT


def wifi_devices():
    """[(device, state)] for every Wi-Fi interface NetworkManager knows (not p2p)."""
    p = nm('-t', '-f', 'DEVICE,TYPE,STATE', 'device', 'status', timeout=8)
    out = []
    for line in p.stdout.splitlines():
        parts = split_terse(line)
        if len(parts) >= 3 and parts[1] == 'wifi':
            out.append((parts[0], parts[2]))
    return out


def supports_ap(dev):
    try:
        phy = Path(f'/sys/class/net/{dev}/phy80211/name').read_text().strip()
        info = subprocess.run(['iw', 'phy', phy, 'info'], capture_output=True, text=True,
                              timeout=5, check=False).stdout
    except (OSError, subprocess.TimeoutExpired):
        return False
    block = []
    for line in info.split('Supported interface modes:', 1)[-1].splitlines()[1:]:
        if not line.strip().startswith('*'):
            break
        block.append(line.strip())
    return '* AP' in block


def is_usb(dev):
    try:
        return '/usb' in os.path.realpath(f'/sys/class/net/{dev}/device')
    except OSError:
        return False


def pick_iface():
    """The Wi-Fi interface to use: one already connected (client or hotspot), else one
    that can be an access point, built-in before USB. '' if there is none."""
    if IFACE_SETTING != 'auto':
        return IFACE_SETTING
    devs = [(d, st) for d, st in wifi_devices() if st not in ('unmanaged',)]
    for d, st in devs:
        if st == 'connected':
            return d
    usable = [d for d, st in devs if st != 'unavailable'] or [d for d, _ in devs]
    usable.sort(key=lambda d: (not supports_ap(d), is_usb(d), d))
    return usable[0] if usable else ''


def device_state():
    """NetworkManager state number of the Wi-Fi device (100 connected, 30 disconnected,
    40-90 activating, 10/20 unmanaged/unavailable, 0 unknown/missing)."""
    if not IFACE:
        return 0
    p = nm('-g', 'GENERAL.STATE', 'device', 'show', IFACE, timeout=8)
    try:
        return int(p.stdout.strip().split()[0])
    except (ValueError, IndexError):
        return 0


def saved_wifi_profiles():
    """Saved client Wi-Fi profiles, most recently used first (never the hotspot)."""
    p = nm('-t', '-e', 'yes', '-f', 'NAME,TYPE,TIMESTAMP', 'connection', 'show', timeout=8)
    found = []
    for line in p.stdout.splitlines():
        parts = split_terse(line)
        if len(parts) >= 3 and parts[1] == '802-11-wireless' and parts[0] != HOTSPOT:
            try:
                stamp = int(parts[2])
            except ValueError:
                stamp = 0
            found.append((stamp, parts[0]))
    return [name for _, name in sorted(found, reverse=True)]


def hotspot_has_clients():
    try:
        p = subprocess.run(['iw', 'dev', IFACE, 'station', 'dump'], capture_output=True,
                           text=True, timeout=5, check=False)
        return 'Station' in p.stdout
    except (OSError, subprocess.TimeoutExpired):
        return False


def session_running():
    """True if ISDi or PhoneView is listening locally (a consultation may be live)."""
    import socket
    for port in SESSION_PORTS:
        try:
            with socket.create_connection(('127.0.0.1', port), timeout=1):
                return True
        except OSError:
            pass
    return False


def internet_ok():
    """Conservative: any sign of Internet counts, so a flaky check never drops a
    working connection."""
    try:
        state = nm('networking', 'connectivity', 'check', timeout=40).stdout.strip()
    except subprocess.TimeoutExpired:
        state = 'unknown'
    if state in ('full', 'unknown', ''):
        return True  # 'unknown' = connectivity checking is disabled
    try:
        t = subprocess.run(['tailscale', 'status', '--json'], capture_output=True,
                           text=True, timeout=10, check=False)
        st = json.loads(t.stdout or '{}')
        if st.get('BackendState') == 'Running' and (st.get('Self') or {}).get('Online'):
            return True
    except (OSError, ValueError, subprocess.TimeoutExpired):
        pass
    log.info('Connectivity check: %s, Tailscale offline', state)
    return False


def split_terse(line):
    """Split one nmcli -t -e yes line; '\\:' is a literal colon, '\\\\' a backslash."""
    fields, cur, i = [], [], 0
    while i < len(line):
        c = line[i]
        if c == '\\' and i + 1 < len(line):
            cur.append(line[i + 1])
            i += 2
            continue
        if c == ':':
            fields.append(''.join(cur))
            cur = []
        else:
            cur.append(c)
        i += 1
    fields.append(''.join(cur))
    return fields


def parse_scan(stdout):
    found = {}
    for line in stdout.splitlines():
        parts = split_terse(line)
        if len(parts) < 3:
            continue
        ssid = parts[0]
        if not ssid.strip() or ssid == HOTSPOT or ssid.startswith('Wyse-Setup'):
            continue
        try:
            strength = int(parts[1])
        except ValueError:
            strength = 0
        security = parts[2].strip()
        if security == '--':
            security = ''
        if ssid not in found or strength > found[ssid]['signal']:
            found[ssid] = {'ssid': ssid, 'signal': strength, 'security': security}
    return sorted(found.values(), key=lambda n: (-n['signal'], n['ssid']))


def scan_before_hotspot(attempts=5):
    """Scan only when the AP is not active; one SDIO radio cannot reliably scan in AP mode.

    Right after the AP goes down (or at boot) NetworkManager often refuses a scan
    ("Scanning not allowed ..."), so retry before giving up. Returns True if the
    cache was updated.
    """
    networks, error = [], ''
    for attempt in range(1, attempts + 1):
        try:
            # Last attempt falls back to whatever NM already has cached.
            rescan = 'yes' if attempt < attempts else 'auto'
            result = nm('-t', '-e', 'yes', '-f', 'SSID,SIGNAL,SECURITY',
                        'device', 'wifi', 'list', 'ifname', IFACE,
                        '--rescan', rescan, timeout=30)
            if result.returncode == 0:
                networks = parse_scan(result.stdout)
                if networks:
                    break
                error = 'no networks reported'
            else:
                error = result.stderr.strip()
        except subprocess.TimeoutExpired:
            error = 'nmcli timed out'
        log.info('Wi-Fi scan attempt %d/%d: %s', attempt, attempts, error)
        time.sleep(3)
    if not networks and SCAN_FILE.exists():
        # Don't wipe a good earlier list because one scan came back empty.
        log.warning('Wi-Fi scan failed (%s); keeping previous results', error)
        return False
    try:
        STATE_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
        tmp = SCAN_FILE.with_suffix('.tmp')
        tmp.write_text(json.dumps({'timestamp': time.time(), 'networks': networks}))
        os.chmod(tmp, 0o600)
        tmp.replace(SCAN_FILE)  # atomic: readers never see a half-written file
        log.info('Cached %d nearby Wi-Fi networks', len(networks))
        return True
    except OSError:
        log.exception('Could not save Wi-Fi scan results')
        return False


def hotspot_up():
    p = nm('--wait', '20', 'connection', 'up', HOTSPOT, 'ifname', IFACE, timeout=28)
    if p.returncode:
        log.error('Could not start setup hotspot: %s', p.stderr.strip())
    return p.returncode == 0


def rescan_cycle():
    """Drop the hotspot, scan, and bring the hotspot back. Caller holds change_lock."""
    global scanning
    scanning = True
    try:
        log.info('Rescan requested; stopping setup hotspot temporarily')
        nm('--wait', '10', 'connection', 'down', HOTSPOT, timeout=15)
        time.sleep(2)  # let the radio leave AP mode
        scan_before_hotspot()
    except Exception:
        log.exception('Rescan failed')
    finally:
        scanning = False
        try:
            if not hotspot_active():
                hotspot_up()
        except Exception:
            log.exception('Could not restore setup hotspot after rescan')


def rescan_worker():
    try:
        rescan_cycle()
    finally:
        change_lock.release()


def connect_saved(profiles):
    """Try each saved Wi-Fi network on IFACE. Caller holds change_lock. True if one connects."""
    for name in profiles:
        r = nm('--wait', '30', 'connection', 'up', name, 'ifname', IFACE, timeout=40)
        if r.returncode == 0 and current_profile() == name:
            log.info('Connected to saved Wi-Fi %r on %s', name, IFACE)
            return True
        log.info('Saved Wi-Fi %r not available: %s', name, r.stderr.strip())
    return False


def retry_saved_networks():
    """Drop the hotspot and try each saved Wi-Fi network. Caller holds change_lock.
    Returns True if one connected; otherwise refreshes the scan and restores the hotspot."""
    global scanning
    profiles = saved_wifi_profiles()
    if not profiles:
        return False
    log.info('Hotspot idle; retrying saved Wi-Fi: %s', ', '.join(profiles))
    scanning = True
    try:
        nm('--wait', '10', 'connection', 'down', HOTSPOT, timeout=15)
        time.sleep(2)
        if connect_saved(profiles):
            return True
        nm('device', 'disconnect', IFACE, timeout=15)
        time.sleep(2)
        scan_before_hotspot(attempts=2)  # the radio is free: refresh the list too
    except Exception:
        log.exception('Retrying saved Wi-Fi failed')
    finally:
        scanning = False
        if not hotspot_active() and current_profile() in ('', '--'):
            hotspot_up()
    return False


def scan_data():
    try:
        data = json.loads(SCAN_FILE.read_text())
    except (OSError, ValueError):
        data = {'timestamp': None, 'networks': []}
    data['scanning'] = scanning
    return data


def keyfile_escape(value):
    # NM keyfiles are GKeyFile: backslash starts an escape and leading
    # whitespace is stripped, so both must be escaped to round-trip exactly.
    value = value.replace('\\', '\\\\').replace('\t', '\\t')
    stripped = value.lstrip(' ')
    return '\\s' * (len(value) - len(stripped)) + stripped


def valid_psk(password):
    if not password:
        return True  # open network
    if len(password) == 64:
        return all(c in '0123456789abcdefABCDEF' for c in password)
    return password.isascii() and password.isprintable() and 8 <= len(password) <= 63


def write_profile(ssid, password):
    # Keep PSK out of process command lines, command history, and logs.
    cfg = configparser.ConfigParser(interpolation=None)
    cfg.optionxform = str
    # No interface-name: the profile must work on whichever Wi-Fi interface is present.
    cfg['connection'] = {'id': 'wyse-site', 'type': 'wifi', 'autoconnect': 'true'}
    cfg['wifi'] = {'mode': 'infrastructure', 'ssid': keyfile_escape(ssid)}
    if password:
        cfg['wifi-security'] = {'key-mgmt': 'wpa-psk', 'psk': keyfile_escape(password)}
    cfg['ipv4'] = {'method': 'auto'}
    cfg['ipv6'] = {'method': 'auto'}
    fd = os.open(str(PROFILE_FILE), os.O_WRONLY | os.O_CREAT | os.O_TRUNC,
                 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        cfg.write(f, space_around_delimiters=False)
    os.chmod(PROFILE_FILE, 0o600)
    p = nm('connection', 'load', str(PROFILE_FILE))
    if p.returncode:
        raise RuntimeError('NetworkManager could not load site profile')


def restore_profile(previous):
    """Put back the site profile that worked before a failed attempt."""
    try:
        if previous is None:
            nm('connection', 'delete', 'wyse-site', timeout=15)
            PROFILE_FILE.unlink(missing_ok=True)
        else:
            fd = os.open(str(PROFILE_FILE), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, 'wb') as f:
                f.write(previous)
            nm('connection', 'load', str(PROFILE_FILE))
        log.info('Restored the previous site Wi-Fi profile')
    except Exception:
        log.exception('Could not restore the previous site Wi-Fi profile')


def try_connect(ssid, password):
    global last_error
    try:
        previous = PROFILE_FILE.read_bytes() if PROFILE_FILE.exists() else None
    except OSError:
        previous = None
    try:
        try:
            write_profile(ssid, password)
            result = nm('--wait', '25', 'connection', 'up', 'wyse-site',
                        'ifname', IFACE, timeout=32)
            if result.returncode == 0 and current_profile() == 'wyse-site':
                last_error = ''
                log.info('Wi-Fi site connection activated: %r', ssid)
                # Only one physical Wi-Fi interface; the setup network is gone now.
                return
            last_error = 'Connection failed. Check Wi-Fi name and password, then retry.'
            log.warning('Site Wi-Fi activation failed: %s', result.stderr.strip())
        except Exception:
            last_error = 'Could not save or activate the Wi-Fi connection.'
            log.exception('Wi-Fi configuration failed')
        # Failed: stop NM from retrying the bad profile and fighting the hotspot,
        # and keep the network that worked before (a typo must not erase it).
        nm('connection', 'down', 'wyse-site', timeout=15)
        restore_profile(previous)
        if not hotspot_active():
            hotspot_up()
    except Exception:
        log.exception('Could not restore setup hotspot')
    finally:
        # Always release, even if nmcli timed out above; otherwise the portal
        # (and the supervisor loop) would be stuck forever.
        change_lock.release()


PAGE = '''<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Wyse Wi-Fi Setup</title>
<style>body{font:16px system-ui,sans-serif;background:#f4f6f8;color:#17202a;margin:0}
main{max-width:440px;margin:30px auto;padding:24px;background:white;border-radius:14px;
box-shadow:0 4px 18px #0001}h2{margin-top:0}label{display:block;margin:18px 0 6px}
input,select,button{box-sizing:border-box;width:100%;padding:12px;font:inherit;border-radius:8px}
input,select{border:1px solid #aab4c0}button{background:#1769b3;color:white;border:0;margin-top:14px}
button.secondary{background:#e8eef4;color:#173551}.hint{font-size:13px;color:#586877}
#error{color:#af3026}button:disabled{opacity:.5}</style></head><body><main>
<h2>Connect __HOST__ to Wi-Fi</h2><p>Choose a nearby network or type its name.</p>
<button type="button" id="scanbtn" class="secondary" onclick="rescan()">Scan nearby Wi-Fi</button>
<p class="hint" id="scanstatus">Loading networks found before setup mode started...</p>
<select id="networks" onchange="picked()"><option value="">Select a network (optional)</option></select>
<form method="POST" action="/connect" onsubmit="submitForm()">
<label for="ssid">Wi-Fi name (SSID)</label><input id="ssid" name="ssid" required maxlength="32" autocomplete="off">
<label for="password">Wi-Fi password</label><input id="password" name="password" type="password" autocomplete="off">
<label>
  <input type="checkbox"
         onchange="document.getElementById('password').type = this.checked ? 'text' : 'password'">
  Show password
</label>
<p class="hint">Leave password blank only for an open network. Enterprise/guest-portal Wi-Fi is not supported.</p>
<button id="connect" type="submit">Connect to Wi-Fi</button></form>
<p id="error">__ERROR__</p><p class="hint">The setup hotspot will disappear while the Wyse switches networks.
If connection fails, reconnect to this hotspot and reopen this page.</p>
</main><script>
const $=id=>document.getElementById(id);
const status=t=>{$('scanstatus').textContent=t;};
const sleep=ms=>new Promise(r=>setTimeout(r,ms));
async function getScan(){const r=await fetch('/api/scan',{cache:'no-store'});if(!r.ok)throw r.status;return r.json();}
function show(d){
 const el=$('networks'),keep=el.value;el.replaceChildren(new Option('Select a network (optional)',''));
 for(const n of d.networks)el.add(new Option(n.ssid+' ('+n.signal+'%'+(n.security?' · secured':' · open')+')',n.ssid));
 el.value=keep;
 const when=d.timestamp?' (scanned '+new Date(d.timestamp*1000).toLocaleTimeString()+')':'';
 status(d.networks.length?`Found ${d.networks.length} networks${when}.`:
  'No scan results yet. Tap Scan, or enter the network name manually.');
}
async function load(){
 try{const d=await getScan();show(d);if(d.scanning)await waitForScan(d.timestamp);}
 catch(e){status('Scan list unavailable; type Wi-Fi name manually.');}
}
async function waitForScan(before){
 // The hotspot is off while the radio scans, so requests fail until the
 // phone rejoins it. Keep polling until a newer result shows up.
 for(let i=0;i<40;i++){
  await sleep(3000);
  try{const d=await getScan();if(!d.scanning){show(d);
   if(d.timestamp===before)status($('scanstatus').textContent+' New scan found nothing; showing earlier results.');
   return true;}}catch(e){}
 }
 status('Scan did not finish. Reconnect to the setup hotspot, then reload this page.');return false;
}
async function rescan(){
 const b=$('scanbtn');b.disabled=true;
 try{
  const before=(await getScan()).timestamp;
  const r=await fetch('/api/rescan',{method:'POST',cache:'no-store'});
  if(r.status===409){status('Busy (scan or connection already running). Try again shortly.');return;}
  if(!r.ok)throw r.status;
  status('Scanning... the setup hotspot turns off for about 20 seconds. Stay on this page; '+
   'if your phone does not rejoin the hotspot automatically, reconnect to it.');
  await waitForScan(before);
 }catch(e){status('Could not start a scan; type Wi-Fi name manually.');}
 finally{b.disabled=false;}
}
function picked(){const s=document.getElementById('networks').value;if(s)document.getElementById('ssid').value=s;}
function submitForm(){document.getElementById('connect').disabled=true;}
load();</script></body></html>'''


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        # Do not log potentially sensitive request paths or credentials.
        pass

    def reply(self, code, payload, ctype='text/html; charset=utf-8'):
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        global last_request
        last_request = time.monotonic()
        if self.path.split('?', 1)[0] == '/api/scan':
            self.reply(200, json.dumps(scan_data()).encode(), 'application/json')
        else:
            # Catch captive portal HTTP probes with the setup form.
            self.reply(200, PAGE.replace('__ERROR__', html.escape(last_error))
                       .replace('__HOST__', html.escape(os.uname().nodename)).encode())

    def do_POST(self):
        global scanning, last_request
        last_request = time.monotonic()
        path = self.path.split('?', 1)[0]
        if path == '/api/rescan':
            if not change_lock.acquire(blocking=False):
                self.reply(409, b'{"ok":false}', 'application/json')
                return
            try:
                scanning = True  # visible to polls before the worker starts
                self.reply(202, b'{"ok":true}', 'application/json')
                # Delay so the 202 reaches the phone before the hotspot drops.
                t = threading.Timer(1.0, rescan_worker)
                t.daemon = True
                t.start()
            except Exception:
                scanning = False
                change_lock.release()
                raise
            return
        if path != '/connect':
            self.send_error(404)
            return
        try:
            length = int(self.headers.get('Content-Length', '0'))
            if not 0 < length <= 4096:
                self.send_error(413)
                return
            params = parse_qs(self.rfile.read(length).decode('utf-8'), keep_blank_values=True)
            ssid = params.get('ssid', [''])[0]
            password = params.get('password', [''])[0]
            if (not ssid or len(ssid.encode('utf-8')) > 32 or
                    any(c in ssid for c in '\r\n\x00') or
                    not valid_psk(password)):
                self.send_error(400, 'Invalid network name or password')
                return
            if not change_lock.acquire(blocking=False):
                self.send_error(409, 'A scan or connection is already in progress')
                return
            try:
                self.reply(200, b'<h2>Connecting...</h2><p>The hotspot will disconnect. '
                                b'If Wi-Fi does not connect, reconnect to Wyse-Setup and retry.</p>')
                t = threading.Timer(1.0, try_connect, args=(ssid, password))
                t.daemon = True
                t.start()
            except Exception:
                change_lock.release()
                raise
        except (ValueError, UnicodeDecodeError):
            self.send_error(400)


def serve_hotspot():
    global server
    if server is not None:
        return
    server = ThreadingHTTPServer((IP, PORT), Handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    log.info('Wi-Fi setup portal serving on http://%s', IP)


def main():
    global server, IFACE
    log.info('Wi-Fi onboarding started (interface %s; retry saved every %ss, '
             'no-Internet fallback after %ss)', IFACE_SETTING, RETRY_SAVED, NO_INTERNET)
    time.sleep(BOOT_GRACE)  # Allow saved Wi-Fi profiles to reconnect after boot.
    scanned = False
    hotspot_since = None
    offline_since = None
    next_net_check = 0.0
    last_saved_try = float('-inf')
    while True:
        try:
            if change_lock.locked():
                # A rescan or connect attempt owns the radio; while it switches
                # profiles the device briefly looks idle, so don't intervene.
                time.sleep(5)
                continue
            now = time.monotonic()
            chosen = pick_iface()
            if chosen != IFACE:
                log.info('Using Wi-Fi interface %s%s', chosen or '(none)',
                         ' (USB)' if chosen and is_usb(chosen) else '')
                IFACE = chosen
                scanned = False
            profile = current_profile()
            state = device_state()
            if state == 0 or state in (10, 20):
                if ethernet_connected():
                    time.sleep(30)  # fine: online over Ethernet, nothing to set up
                    continue
                log.warning('No usable Wi-Fi interface (%s, state %s): no setup hotspot '
                            'possible; plug in Ethernet or a USB Wi-Fi adapter',
                            IFACE or 'none found', state)
                time.sleep(30)
                continue
            if profile == HOTSPOT:
                offline_since = None
                if hotspot_since is None:
                    hotspot_since = now
                if not scanned and change_lock.acquire(blocking=False):
                    # Hotspot was already up (service restart), so the pre-hotspot
                    # scan never ran. Do one now.
                    try:
                        rescan_cycle()
                    finally:
                        change_lock.release()
                    scanned = True
                    continue
                if server is None:
                    serve_hotspot()
                idle = now - max(hotspot_since, last_request)
                if (RETRY_SAVED and idle >= RETRY_SAVED and not hotspot_has_clients()
                        and change_lock.acquire(blocking=False)):
                    try:
                        if retry_saved_networks():
                            hotspot_since = None
                            continue
                    finally:
                        change_lock.release()
                    hotspot_since = time.monotonic()
                time.sleep(10)
                continue
            hotspot_since = None
            if 40 <= state < 100:
                time.sleep(5)  # activating a profile: let it finish
                continue
            if profile and profile != '--':
                # On a client Wi-Fi network: keep it unless it has no Internet for long.
                if NO_INTERNET and now >= next_net_check:
                    next_net_check = now + 60
                    if internet_ok() or ethernet_connected():
                        offline_since = None
                    elif offline_since is None:
                        offline_since = now
                    elif (now - offline_since >= NO_INTERNET and not session_running()
                          and change_lock.acquire(blocking=False)):
                        try:
                            log.warning('No Internet on %r for %d s; starting setup hotspot',
                                        profile, now - offline_since)
                            nm('--wait', '10', 'connection', 'down', profile, timeout=15)
                            time.sleep(2)
                            scan_before_hotspot()
                            scanned = True
                            hotspot_up()
                            last_saved_try = time.monotonic()  # we just left it on purpose
                        finally:
                            change_lock.release()
                        offline_since = None
                        continue
                time.sleep(10)
                continue
            offline_since = None
            if ethernet_connected():
                time.sleep(10)
                continue
            # Offline. Before opening the hotspot, try the saved networks once (then at
            # most every RETRY_SAVED): covers a USB adapter that appeared late or was
            # swapped, and NetworkManager not having autoconnected yet.
            profiles = saved_wifi_profiles()
            if (profiles and now - last_saved_try >= (RETRY_SAVED or 300)
                    and change_lock.acquire(blocking=False)):
                last_saved_try = now
                try:
                    log.info('Offline on %s; trying saved Wi-Fi before the hotspot: %s',
                             IFACE, ', '.join(profiles))
                    ok = connect_saved(profiles)
                finally:
                    change_lock.release()
                if ok:
                    continue
            scan_before_hotspot()
            scanned = True
            if not hotspot_up():
                time.sleep(15)
                continue
            time.sleep(1)
            if server is None:
                serve_hotspot()
            time.sleep(10)
        except KeyboardInterrupt:
            break
        except Exception:
            log.exception('Onboarding supervisor error; retrying')
            time.sleep(10)
    if server is not None:
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
