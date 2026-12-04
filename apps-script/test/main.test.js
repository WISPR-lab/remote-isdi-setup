'use strict';
// Main.js end to end, against the in-memory Google services in gas-fakes.js.
const test = require('node:test');
const assert = require('node:assert/strict');
const { makeEnv } = require('./gas-fakes');

const MIN = 60000;
const T0 = Date.UTC(2026, 11, 10, 20, 0);   // the consultation starts here
const TOKEN = 'k'.repeat(43);
const TAIL = 'tail12.ts.net';
const LINK = (t = 'L'.repeat(43)) => `https://wyse-a1.${TAIL}/?token=${t}`;

function setupEnv(extra = {}) {
  const env = makeEnv({
    now: T0 - 2 * 3600 * 1000, quiet: true,
    events: [{ id: 'ev1', location: 'wyse-a1', start: T0, end: T0 + 60 * MIN,
      guests: ['c1@wisc.edu', 'advocate@shelter.org'] }],
    ...extra,
  });
  env.ctx.setup();
  const set = env.sheet('Settings');
  set.data.find((r) => r[0] === 'TAILNET')[1] = TAIL;
  env.sheet('Consultants').appendRow(['c1@wisc.edu', 'C One', true]);
  return env;
}
function approve(env, box = 'wyse-a1') {
  const row = env.sheet('Boxes').data.find((r) => r[0] === box);
  row[1] = true;
}
const poll = (env, extra = {}) => env.post({ box: 'wyse-a1', token: TOKEN, kit: '2026.12.04', running: null, ended: null, ...extra });

test('setup creates the tabs, settings and the 10-minute timer', () => {
  const env = setupEnv();
  for (const t of ['Boxes', 'Consultants', 'Sessions', 'Settings']) assert.ok(env.sheet(t), t);
  assert.equal(env.triggers.length, 1);
  env.ctx.setup();   // idempotent
  assert.equal(env.triggers.length, 1);
  assert.equal(env.sheet('Settings').objects().find((r) => r.key === 'COORDINATOR_EMAIL').value, 'owner@example.org');
  assert.match(env.ctx.lastAlert, /script\.google\.com/);
});

test('a new box waits for approval and learns nothing', () => {
  const env = setupEnv();
  let r = poll(env);
  assert.deepEqual([r.ok, r.status, r.session], [false, 'pending', undefined]);
  const box = env.sheet('Boxes').objects()[0];
  assert.equal(box.box, 'wyse-a1');
  assert.equal(box.approved, false);
  assert.equal(box.token_sha256.length, 64);
  r = poll(env);
  assert.equal(r.status, 'pending');
  approve(env);
  r = poll(env);
  assert.equal(r.ok, true);
  assert.equal(r.session, null);       // 2 h before: outside the window
  assert.equal(r.next.start, T0);
});

test('a different token is refused and flagged', () => {
  const env = setupEnv();
  poll(env); approve(env);
  const r = env.post({ box: 'wyse-a1', token: 'z'.repeat(43) });
  assert.deepEqual([r.ok, r.status, r.session], [false, 'denied', undefined]);
  assert.match(env.sheet('Boxes').objects()[0].status, /REFUSED/);
});

test('re-imaged box: clearing the hash accepts the new token, unapproved', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.sheet('Boxes').data[1][2] = '';
  const r = env.post({ box: 'wyse-a1', token: 'n'.repeat(43) });
  assert.equal(r.status, 'pending');
  assert.equal(env.sheet('Boxes').objects()[0].approved, false);
});

test('bad requests', () => {
  const env = setupEnv();
  assert.equal(env.post('not json').status, 'bad request');
  assert.equal(env.post({ box: 'evil;box', token: TOKEN }).status, 'bad request');
  assert.equal(env.post({ box: 'wyse-a1', token: 'short' }).status, 'bad request');
  assert.equal(env.sheet('Boxes').data.length, 1);   // nothing recorded
});

test('in the window the box gets its session; the link goes to the consultant only, once', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.setNow(T0 - 59 * MIN);
  let r = poll(env);
  assert.equal(r.ok, true);
  assert.ok(r.session.id);
  assert.equal(r.session.stop_at, T0 + 120 * MIN);
  assert.equal(r.poll, 60);
  const sid = r.session.id;

  r = poll(env, { running: { session: sid, link: LINK() } });
  assert.equal(env.mail.length, 1);
  assert.equal(env.mail[0].to, 'c1@wisc.edu');
  assert.ok(env.mail[0].body.includes(LINK()));
  assert.match(env.mail[0].body, /Address: +wyse-a1\.tail12\.ts\.net\n/);
  assert.match(env.mail[0].body, new RegExp('Access token: +' + 'L'.repeat(43) + '\\n'));
  assert.ok(!env.mail[0].to.includes('advocate'));
  const row = env.sheet('Sessions').objects().find((x) => x.session_id === sid);
  assert.equal(row.status, 'running');
  assert.equal(row.link, LINK());

  poll(env, { running: { session: sid, link: LINK() } });
  assert.equal(env.mail.length, 1, 'same link: no second email');
  poll(env, { running: { session: sid, link: LINK('M'.repeat(43)) } });
  assert.equal(env.mail.length, 2, 'restarted with a new link: emailed again');
});

test('a link for another host is not emailed', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.setNow(T0);
  const sid = poll(env).session.id;
  poll(env, { running: { session: sid, link: 'https://evil.example.com/?token=' + 'x'.repeat(43) } });
  assert.equal(env.mail.length, 0);
  assert.match(env.sheet('Sessions').objects()[0].status, /invalid link/);
});

test('ended sessions are recorded and the link cleared', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.setNow(T0 + 10 * MIN);
  const sid = poll(env).session.id;
  poll(env, { running: { session: sid, link: LINK() } });
  poll(env, { ended: { session: sid, reason: 'consultant' } });
  const row = env.sheet('Sessions').objects()[0];
  assert.equal(row.status, 'ended (consultant)');
  assert.equal(row.link, '');
});

test('cancelled or moved: the box gets no session; the tab says so', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.ctx.checkSessions();
  assert.equal(env.sheet('Sessions').objects()[0].status, 'scheduled');
  env.setEvents([{ id: 'ev1', location: 'wyse-a1', start: T0 + 24 * 3600 * 1000, end: T0 + 25 * 3600 * 1000, guests: [] }]);
  env.setNow(T0 - 30 * MIN);
  assert.equal(poll(env).session, null);
  env.ctx.checkSessions();
  const rows = env.sheet('Sessions').objects();
  assert.equal(rows.length, 2);
  assert.equal(rows[0].status, 'cancelled or moved');
  assert.equal(rows[1].status, 'scheduled');
});

test('alert when the box is not online 15 minutes before; only once', () => {
  const env = setupEnv();
  poll(env); approve(env);            // registered 2 h before, then unplugged
  env.setNow(T0 - 14 * MIN);
  env.ctx.checkSessions();
  assert.equal(env.mail.length, 1);
  assert.match(env.mail[0].subject, /not online/);
  assert.match(env.mail[0].body, /not been online since/);
  assert.equal(env.mail[0].to, 'owner@example.org');
  env.setNow(T0 - 4 * MIN);
  env.ctx.checkSessions();
  assert.equal(env.mail.length, 1);
});

test('no alert when the box was seen recently', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.setNow(T0 - 20 * MIN); poll(env);
  env.setNow(T0 - 14 * MIN);
  env.ctx.checkSessions();
  assert.equal(env.mail.length, 0);
});

test('a session the box never started is marked missed', () => {
  const env = setupEnv();
  poll(env); approve(env);
  env.ctx.checkSessions();
  env.setNow(T0 + 121 * MIN);
  env.setEvents([{ id: 'ev1', location: 'wyse-a1', start: T0, end: T0 + 60 * MIN, guests: [] }]);
  // Past events are still read (the calendar window starts a day back).
  env.ctx.checkSessions();
  assert.match(env.sheet('Sessions').objects()[0].status, /missed/);
});

test('doGet is a bare health check', () => {
  const env = setupEnv();
  const r = JSON.parse(env.ctx.doGet().getContent());
  assert.deepEqual(r, { ok: true, service: 'clinic-boxes', api: 1 });
});

test('unapproved registrations are capped', () => {
  const env = setupEnv();
  for (let i = 0; i < 25; i++) env.post({ box: 'wyse-spam' + i, token: TOKEN });
  assert.equal(env.sheet('Boxes').data.length - 1, 20);
});
