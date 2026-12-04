#!/usr/bin/env node
// Local stand-in for the deployed web app: runs the real src/*.js against in-memory
// Google services, so a box can be tested end to end before deploying.
//
//   node tools/emulator.js [--port 8787] [--auto-approve] [--tailnet tail1234.ts.net]
//
//   POST /                 what the boxes call (doPost)
//   GET  /                 doGet
//   GET  /_state           the sheet tabs and the emails "sent"
//   POST /_events          replace the calendar: [{box, in: minutes, minutes, guests}]
//   POST /_approve?box=X   tick "approved" for a box
//
// Reach it from a box with an SSH reverse tunnel:
//   ssh -R 8787:127.0.0.1:8787 admin@box   then on the box: http://127.0.0.1:8787/
'use strict';
const http = require('http');
const { makeEnv } = require('../test/gas-fakes');

const args = process.argv.slice(2);
const opt = (name, dflt) => { const i = args.indexOf(name); return i === -1 ? dflt : args[i + 1]; };
const PORT = Number(opt('--port', 8787));
const AUTO = args.includes('--auto-approve');
const MIN = 60000;

const env = makeEnv({ now: Date.now(), noCache: true });
env.ctx.setup();
const settings = env.sheet('Settings');
const tailnet = opt('--tailnet', '');
if (tailnet) settings.data.find((r) => r[0] === 'TAILNET')[1] = tailnet;
for (const c of (opt('--consultants', 'consultant@example.org')).split(',')) env.sheet('Consultants').appendRow([c, '', true]);

function setEvents(list) {
  const now = Date.now();
  env.setEvents(list.map((e, i) => ({
    id: 'ev' + i, location: e.box, start: now + (e.in || 0) * MIN, end: now + ((e.in || 0) + (e.minutes || 60)) * MIN,
    guests: e.guests || ['consultant@example.org', 'advocate@example.org'],
  })));
}
setEvents([]);

const body = (req) => new Promise((res) => { let b = ''; req.on('data', (d) => (b += d)); req.on('end', () => res(b)); });
const send = (res, code, obj) => { res.writeHead(code, { 'content-type': 'application/json' }); res.end(JSON.stringify(obj, null, 1)); };

http.createServer(async (req, res) => {
  env.setNow(Date.now());
  const url = new URL(req.url, 'http://x');
  const b = await body(req);
  try {
    if (req.method === 'GET' && url.pathname === '/') return send(res, 200, JSON.parse(env.ctx.doGet().getContent()));
    if (req.method === 'POST' && url.pathname === '/') {
      const before = env.mail.length;
      const out = env.post(b);
      if (AUTO) for (const r of env.sheet('Boxes').data.slice(1)) r[1] = true;
      console.log(new Date().toISOString(), 'poll', b.replace(/"token":"[^"]+"/, '"token":"…"'), '->', JSON.stringify(out));
      env.mail.slice(before).forEach((m) => console.log('  EMAIL to', m.to, '|', m.subject, '\n', m.body.replace(/^/gm, '    ')));
      return send(res, 200, out);
    }
    if (url.pathname === '/_state') {
      const tabs = Object.fromEntries(['Boxes', 'Sessions'].map((t) => [t, env.sheet(t).objects()]));
      return send(res, 200, { ...tabs, mail: env.mail });
    }
    if (req.method === 'POST' && url.pathname === '/_events') { setEvents(JSON.parse(b || '[]')); env.ctx.checkSessions_(Date.now()); return send(res, 200, { ok: true }); }
    if (req.method === 'POST' && url.pathname === '/_approve') {
      const r = env.sheet('Boxes').data.find((x) => x[0] === url.searchParams.get('box'));
      if (r) r[1] = true;
      return send(res, r ? 200 : 404, { ok: !!r });
    }
    send(res, 404, { error: 'not found' });
  } catch (e) {
    console.error(e); send(res, 500, { error: String(e) });
  }
}).listen(PORT, '127.0.0.1', () => console.log(`coordinator emulator on http://127.0.0.1:${PORT}/  (auto-approve: ${AUTO})`));
