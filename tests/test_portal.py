"""Unit tests for files/wyse_wifi_portal.py (no NetworkManager needed).

    python3 -m unittest discover -s tests
"""
import importlib.util
import pathlib
import subprocess
import tempfile
import unittest
from unittest import mock

SRC = pathlib.Path(__file__).resolve().parent.parent / 'files' / 'wyse_wifi_portal.py'
spec = importlib.util.spec_from_file_location('portal', SRC)
portal = importlib.util.module_from_spec(spec)
spec.loader.exec_module(portal)


def done(stdout='', rc=0):
    return subprocess.CompletedProcess([], rc, stdout, '')


class Parsing(unittest.TestCase):
    def test_split_terse_escapes(self):
        self.assertEqual(portal.split_terse(r'My\:Net:80:WPA2'), ['My:Net', '80', 'WPA2'])
        self.assertEqual(portal.split_terse(r'back\\slash:5:'), ['back\\slash', '5', ''])

    def test_parse_scan_dedups_sorts_and_hides_setup_networks(self):
        out = '\n'.join([r'Cafe:40:WPA2', r'Cafe:70:WPA2', 'Open:55:--', 'Wyse-Setup-03:90:',
                         ':60:WPA2', 'wyse-setup:90:'])
        nets = portal.parse_scan(out)
        self.assertEqual([n['ssid'] for n in nets], ['Cafe', 'Open'])
        self.assertEqual(nets[0]['signal'], 70)
        self.assertEqual(nets[1]['security'], '')

    def test_keyfile_escape(self):
        self.assertEqual(portal.keyfile_escape('  a\\b\t'), '\\s\\sa\\\\b\\t')

    def test_valid_psk(self):
        self.assertTrue(portal.valid_psk(''))
        self.assertTrue(portal.valid_psk('12345678'))
        self.assertTrue(portal.valid_psk('a' * 63))
        self.assertTrue(portal.valid_psk('0123456789abcdef' * 4))
        self.assertFalse(portal.valid_psk('short'))
        self.assertFalse(portal.valid_psk('g' * 64))
        self.assertFalse(portal.valid_psk('pässwörd'))


class Profiles(unittest.TestCase):
    def test_saved_profiles_most_recent_first_without_hotspot(self):
        out = '\n'.join(['wyse-site:802-11-wireless:100', 'wyse-setup:802-11-wireless:999',
                         'wyse-site-1:802-11-wireless:200', 'wyse-ethernet:802-3-ethernet:300'])
        with mock.patch.object(portal, 'nm', return_value=done(out)):
            self.assertEqual(portal.saved_wifi_profiles(), ['wyse-site-1', 'wyse-site'])

    def test_device_state(self):
        with mock.patch.object(portal, 'IFACE', 'mlan0'):
            with mock.patch.object(portal, 'nm', return_value=done('100 (connected)\n')):
                self.assertEqual(portal.device_state(), 100)
            with mock.patch.object(portal, 'nm', return_value=done('', 10)):
                self.assertEqual(portal.device_state(), 0)
        with mock.patch.object(portal, 'IFACE', ''):
            self.assertEqual(portal.device_state(), 0)


class PickInterface(unittest.TestCase):
    def pick(self, status, ap=(), usb=()):
        with mock.patch.object(portal, 'IFACE_SETTING', 'auto'), \
             mock.patch.object(portal, 'nm', return_value=done(status)), \
             mock.patch.object(portal, 'supports_ap', side_effect=lambda d: d in ap), \
             mock.patch.object(portal, 'is_usb', side_effect=lambda d: d in usb):
            return portal.pick_iface()

    def test_connected_interface_wins(self):
        st = 'mlan0:wifi:disconnected\nwlx90de80559b80:wifi:connected\np2p-dev-mlan0:wifi-p2p:disconnected'
        self.assertEqual(self.pick(st, ap={'mlan0', 'wlx90de80559b80'}, usb={'wlx90de80559b80'}),
                         'wlx90de80559b80')

    def test_builtin_preferred_over_usb_when_idle(self):
        st = 'wlx90de80559b80:wifi:disconnected\nmlan0:wifi:disconnected'
        self.assertEqual(self.pick(st, ap={'mlan0', 'wlx90de80559b80'}, usb={'wlx90de80559b80'}), 'mlan0')

    def test_ap_capable_preferred(self):
        st = 'mlan0:wifi:disconnected\nwlx90de80559b80:wifi:disconnected'
        self.assertEqual(self.pick(st, ap={'wlx90de80559b80'}, usb={'wlx90de80559b80'}), 'wlx90de80559b80')

    def test_usb_only_box(self):
        st = 'enp1s0:ethernet:unavailable\nwlx00e04c123456:wifi:disconnected'
        self.assertEqual(self.pick(st, ap={'wlx00e04c123456'}, usb={'wlx00e04c123456'}), 'wlx00e04c123456')

    def test_no_wifi_at_all(self):
        self.assertEqual(self.pick('enp1s0:ethernet:connected\nlo:loopback:unmanaged'), '')

    def test_unmanaged_ignored(self):
        self.assertEqual(self.pick('mlan0:wifi:unmanaged'), '')

    def test_failed_connect_restores_previous_profile(self):
        with tempfile.TemporaryDirectory() as d:
            prof = pathlib.Path(d) / 'wyse-site.nmconnection'
            prof.write_bytes(b'OLD PROFILE')
            calls = []

            def fake_nm(*args, **kw):
                calls.append(args)
                return done('', 1 if 'up' in args else 0)
            portal.change_lock.acquire()
            with mock.patch.object(portal, 'PROFILE_FILE', prof), \
                 mock.patch.object(portal, 'nm', side_effect=fake_nm), \
                 mock.patch.object(portal, 'current_profile', return_value=''), \
                 mock.patch.object(portal, 'hotspot_active', return_value=False), \
                 mock.patch.object(portal, 'hotspot_up', return_value=True) as up:
                portal.try_connect('Typo Net', 'wrongpassword')
            self.assertEqual(prof.read_bytes(), b'OLD PROFILE')
            self.assertTrue(up.called)
            self.assertFalse(portal.change_lock.locked())
            self.assertIn('Connection failed', portal.last_error)


class Internet(unittest.TestCase):
    def test_full_connectivity_is_online(self):
        with mock.patch.object(portal, 'nm', return_value=done('full\n')):
            self.assertTrue(portal.internet_ok())

    def test_limited_but_tailscale_online_counts(self):
        ts = done('{"BackendState": "Running", "Self": {"Online": true}}')
        with mock.patch.object(portal, 'nm', return_value=done('limited\n')), \
             mock.patch.object(portal.subprocess, 'run', return_value=ts):
            self.assertTrue(portal.internet_ok())

    def test_portal_state_and_tailscale_offline_is_offline(self):
        ts = done('{"BackendState": "Running", "Self": {"Online": false}}')
        with mock.patch.object(portal, 'nm', return_value=done('portal\n')), \
             mock.patch.object(portal.subprocess, 'run', return_value=ts):
            self.assertFalse(portal.internet_ok())


if __name__ == '__main__':
    unittest.main()
