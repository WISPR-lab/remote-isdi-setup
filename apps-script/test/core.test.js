'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const Core = require('../src/Core.js');

const MIN = 60000;
const S = Core.parseSettings([]);
const key = (k, start) => `${k}@${start}`;

test('settings: defaults, overrides, bad values ignored', () => {
  assert.equal(S.LEAD_MINUTES, 60);
  const s = Core.parseSettings([['lead_minutes', '30'], ['GRACE_MINUTES', 'abc'], ['TAILNET', ' .Tail12.TS.net. '], ['UNKNOWN', 'x'], ['NOTIFY_EMAILS', '']]);
  assert.equal(s.LEAD_MINUTES, 30);
  assert.equal(s.GRACE_MINUTES, 60);
  assert.equal(s.TAILNET, 'tail12.ts.net');
  assert.equal(s.NOTIFY_EMAILS, '');
});

test('box names and tokens', () => {
  assert.ok(Core.validBoxName('wyse-fk5gf33'));
  assert.ok(!Core.validBoxName('wyse-'));
  assert.ok(!Core.validBoxName('WYSE-x;rm'));
  assert.ok(!Core.validBoxName('other-box'));
  assert.ok(Core.validToken('a'.repeat(43)));
  assert.ok(!Core.validToken('short'));
  assert.ok(!Core.validToken('a'.repeat(40) + ' x'));
});

test('boxes in a Location: whole names only, case-insensitive, approved only', () => {
  const approved = ['wyse-ab', 'wyse-abc', 'wyse-x1'];
  assert.deepEqual(Core.boxesInLocation('WYSE-ABC', approved), ['wyse-abc']);
  assert.deepEqual(Core.boxesInLocation('Box: wyse-ab, room 2', approved), ['wyse-ab']);
  assert.deepEqual(Core.boxesInLocation('wyse-ab and wyse-x1', approved), ['wyse-ab', 'wyse-x1']);
  assert.deepEqual(Core.boxesInLocation('wyse-zz', approved), []);
  assert.deepEqual(Core.boxesInLocation('', approved), []);
  assert.deepEqual(Core.boxesInLocation('wyse-ab-2', approved), []);
});

test('events become sessions with start/stop windows', () => {
  const t0 = Date.UTC(2026, 11, 10, 20, 0);
  const ss = Core.eventsToSessions([
    { id: 'e1', location: 'wyse-a1', start: t0, end: t0 + 60 * MIN, guests: ['C@x.org'] },
    { id: 'e2', location: 'wyse-unknown', start: t0, end: t0 + 60 * MIN },
    { id: 'e3', location: 'wyse-a1', start: t0, end: t0 },   // zero length: ignored
    { id: 'e4', location: 'https://cal.com/video/abc', title: 'Tech consult',
      description: 'Clinic box\nwyse-a1\n\nAdditional notes', start: t0 + 1, end: t0 + 60 * MIN },
  ], ['wyse-a1'], S, key);
  assert.equal(ss.length, 2);
  assert.equal(ss[1].id, `e4|wyse-a1@${t0 + 1}`, 'found in a cal.com description');
  assert.equal(ss[0].windowStart, t0 - 60 * MIN);
  assert.equal(ss[0].windowEnd, t0 + 120 * MIN);
  assert.deepEqual(ss[0].guests, ['c@x.org']);
  assert.equal(ss[0].id, `e1|wyse-a1@${t0}`);
});

test('schedule for a box: active, next, after the window', () => {
  const t0 = Date.UTC(2026, 11, 10, 20, 0);
  const ss = Core.eventsToSessions([
    { id: 'e1', location: 'wyse-a1', start: t0, end: t0 + 60 * MIN },
    { id: 'e2', location: 'wyse-a1', start: t0 + 24 * 60 * MIN, end: t0 + 25 * 60 * MIN },
    { id: 'e3', location: 'wyse-b2', start: t0, end: t0 + 60 * MIN },
  ], ['wyse-a1', 'wyse-b2'], S, key);
  let r = Core.scheduleForBox(ss, 'wyse-a1', t0 - 90 * MIN);
  assert.equal(r.active, null); assert.equal(r.next.id, `e1|wyse-a1@${t0}`);
  r = Core.scheduleForBox(ss, 'wyse-a1', t0 - 59 * MIN);
  assert.equal(r.active.id, `e1|wyse-a1@${t0}`);
  r = Core.scheduleForBox(ss, 'wyse-a1', t0 + 121 * MIN);
  assert.equal(r.active, null); assert.equal(r.next.box, 'wyse-a1');
  assert.equal(Core.pollInterval(r, t0 + 121 * MIN), 300);
  assert.equal(Core.pollInterval(Core.scheduleForBox(ss, 'wyse-a1', t0), t0), 60);
});

test('box check: new, claim, pending, denied, ok', () => {
  assert.equal(Core.checkBox(null, 'h').result, 'new');
  assert.equal(Core.checkBox({ approved: true, token_sha256: '' }, 'h').result, 'claim');
  assert.equal(Core.checkBox({ approved: false, token_sha256: 'h' }, 'h').result, 'pending');
  assert.equal(Core.checkBox({ approved: true, token_sha256: 'other' }, 'h').result, 'denied');
  assert.equal(Core.checkBox({ approved: 'TRUE', token_sha256: 'h' }, 'h').result, 'ok');
});

test('links: only the box\'s own tailnet name with a token', () => {
  const tok = 'A'.repeat(43);
  assert.ok(Core.validLink(`https://wyse-a1.tail12.ts.net/?token=${tok}`, 'wyse-a1', ''));
  assert.ok(Core.validLink(`https://wyse-a1.tail12.ts.net/?token=${tok}`, 'wyse-a1', 'tail12.ts.net'));
  assert.ok(!Core.validLink(`https://wyse-a1.other.ts.net/?token=${tok}`, 'wyse-a1', 'tail12.ts.net'));
  assert.ok(!Core.validLink(`https://wyse-b2.tail12.ts.net/?token=${tok}`, 'wyse-a1', ''));
  assert.ok(!Core.validLink(`http://wyse-a1.tail12.ts.net/?token=${tok}`, 'wyse-a1', ''));
  assert.ok(!Core.validLink(`https://wyse-a1.evil.com/?token=${tok}`, 'wyse-a1', ''));
  assert.ok(!Core.validLink(`https://wyse-a1.ts.net.evil.com/?token=${tok}`, 'wyse-a1', ''));
  assert.ok(!Core.validLink(`https://wyse-a1.tail12.ts.net/login?token=${tok}`, 'wyse-a1', ''));
  assert.ok(!Core.validLink('https://wyse-a1.tail12.ts.net/', 'wyse-a1', ''));
});

test('link recipients: invited consultants only, never the advocate', () => {
  const sess = { guests: ['c1@wisc.edu', 'advocate@shelter.org', 'c2@wisc.edu'] };
  const consultants = [
    { email: 'C1@wisc.edu', active: true }, { email: 'c2@wisc.edu', active: false }, { email: 'c3@wisc.edu', active: 'yes' },
  ];
  assert.deepEqual(Core.linkRecipients(sess, consultants, S, 'owner@x.org'), ['c1@wisc.edu']);
  const s2 = Core.parseSettings([['NOTIFY_EMAILS', 'techclinic@cs.wisc.edu, c1@wisc.edu']]);
  assert.deepEqual(Core.linkRecipients(sess, consultants, s2, 'owner@x.org'), ['c1@wisc.edu', 'techclinic@cs.wisc.edu']);
  assert.deepEqual(Core.linkRecipients({ guests: ['advocate@shelter.org'] }, consultants, S, 'owner@x.org'), ['owner@x.org']);
});

test('alerts: box offline shortly before the start, once', () => {
  const t0 = Date.UTC(2026, 11, 10, 20, 0);
  const ss = Core.eventsToSessions([{ id: 'e1', location: 'wyse-a1', start: t0, end: t0 + 60 * MIN }], ['wyse-a1'], S, key);
  assert.equal(Core.alertsDue(ss, {}, {}, S, t0 - 30 * MIN).length, 0);
  assert.equal(Core.alertsDue(ss, {}, {}, S, t0 - 10 * MIN).length, 1);
  assert.equal(Core.alertsDue(ss, { 'wyse-a1': t0 - 12 * MIN }, {}, S, t0 - 10 * MIN).length, 0);
  assert.equal(Core.alertsDue(ss, {}, { [ss[0].id]: true }, S, t0 - 10 * MIN).length, 0);
  assert.equal(Core.alertsDue(ss, {}, {}, S, t0 + 61 * MIN).length, 0);
});

test('session status', () => {
  const s = { windowEnd: 1000 };
  assert.equal(Core.sessionStatus('', s, 10), 'scheduled');
  assert.equal(Core.sessionStatus('running', s, 2000), 'running');
  assert.equal(Core.sessionStatus('scheduled', s, 2000), 'missed (box never started it)');
  assert.equal(Core.sessionStatus('ended (consultant)', s, 2000), 'ended (consultant)');
});
