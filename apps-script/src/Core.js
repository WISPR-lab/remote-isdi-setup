/**
 * Core.js: the coordinator-program's decisions, as plain functions with no Google
 * services in them, so they can be unit-tested in Node (see ../test). Main.js feeds
 * them data read from the calendar and the sheet, and acts on what they return.
 */
var Core = (function () {
  'use strict';

  var BOX_RE = /^wyse-[a-z0-9]([a-z0-9-]{0,40}[a-z0-9])?$/;
  var TOKEN_RE = /^[A-Za-z0-9_-]{32,128}$/;
  var MIN = 60 * 1000;

  var DEFAULT_SETTINGS = {
    CALENDAR_ID: '',          // empty = the account's main calendar
    COORDINATOR_EMAIL: '',    // gets "box not online" alerts; empty = the script owner
    NOTIFY_EMAILS: '',        // extra recipients of every session link, comma separated
    TAILNET: '',              // e.g. tail1234.ts.net; when set, links must be on it
    LEAD_MINUTES: 60,         // the box starts the session this long before the start
    GRACE_MINUTES: 60,        // and ends it this long after the scheduled end
    ALERT_MINUTES: 15,        // alert the coordinator if the box isn't online by then
    LOOKAHEAD_DAYS: 14,       // how far ahead the Sessions tab lists consultations
  };

  var SETTING_HELP = {
    CALENDAR_ID: 'Calendar to read (Settings > the calendar > Integrate calendar > Calendar ID). Empty = main calendar.',
    COORDINATOR_EMAIL: 'Who gets alerts when a box is not online before a consultation. Empty = the script owner.',
    NOTIFY_EMAILS: 'Extra recipients of every session link (comma separated), e.g. a shared clinic mailbox.',
    TAILNET: 'Tailnet DNS suffix, e.g. tail1234.ts.net. When set, a box can only report links on it.',
    LEAD_MINUTES: 'Minutes before the start that the box starts ISDi.',
    GRACE_MINUTES: 'Minutes after the scheduled end that the box stops ISDi and wipes the session.',
    ALERT_MINUTES: 'Minutes before the start to alert the coordinator if the box is not online.',
    LOOKAHEAD_DAYS: 'Days ahead that the Sessions tab lists.',
  };

  function trim(x) { return x === null || x === undefined ? '' : String(x).trim(); }
  function lower(x) { return trim(x).toLowerCase(); }
  function truthy(x) { return x === true || /^(true|yes|y|1|x|✓)$/i.test(trim(x)); }

  /** Settings tab rows [[key, value, ...], ...] -> settings object with defaults. */
  function parseSettings(rows) {
    var s = {};
    Object.keys(DEFAULT_SETTINGS).forEach(function (k) { s[k] = DEFAULT_SETTINGS[k]; });
    (rows || []).forEach(function (r) {
      var k = trim(r[0]).toUpperCase();
      if (!(k in DEFAULT_SETTINGS)) return;
      var v = trim(r[1]);
      if (v === '') return;
      if (typeof DEFAULT_SETTINGS[k] === 'number') {
        var n = Number(v);
        if (isFinite(n) && n >= 0) s[k] = n;
      } else {
        s[k] = v;
      }
    });
    s.TAILNET = lower(s.TAILNET).replace(/^\.+|\.+$/g, '');
    return s;
  }

  function splitEmails(x) {
    return trim(x).split(/[,;\s]+/).map(lower).filter(function (e) { return /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(e); });
  }

  function validBoxName(box) { return BOX_RE.test(trim(box)); }
  function validToken(token) { return TOKEN_RE.test(trim(token)); }

  /**
   * The boxes named in an event's text (Location, title or description: cal.com puts
   * booking-form answers in the description). Only whole names on the approved list
   * count, so a typo can't create a session for a box that doesn't exist.
   */
  function boxesInLocation(location, approvedBoxes) {
    var loc = lower(location);
    if (!loc) return [];
    return approvedBoxes.filter(function (b) {
      var i = loc.indexOf(b);
      while (i !== -1) {
        var before = i === 0 ? '' : loc.charAt(i - 1);
        var after = loc.charAt(i + b.length);
        if (!/[a-z0-9-]/.test(before) && !/[a-z0-9-]/.test(after)) return true;
        i = loc.indexOf(b, i + 1);
      }
      return false;
    });
  }

  /**
   * Calendar events -> sessions. events: [{id, location, title, description, start, end,
   * guests: [email]}]
   * with start/end in ms. key(eventId, start) gives the stable session id.
   */
  function eventsToSessions(events, approvedBoxes, settings, key) {
    var out = [];
    (events || []).forEach(function (ev) {
      if (!(ev.end > ev.start)) return;
      boxesInLocation([ev.location, ev.title, ev.description].join('\n'), approvedBoxes).forEach(function (box) {
        out.push({
          id: key(ev.id + '|' + box, ev.start),
          box: box,
          start: ev.start,
          end: ev.end,
          windowStart: ev.start - settings.LEAD_MINUTES * MIN,
          windowEnd: ev.end + settings.GRACE_MINUTES * MIN,
          guests: (ev.guests || []).map(lower),
        });
      });
    });
    out.sort(function (a, b) { return a.start - b.start; });
    return out;
  }

  /** The session a box should be running now (if any), and its next one. */
  function scheduleForBox(sessions, box, now) {
    var mine = sessions.filter(function (s) { return s.box === box && s.windowEnd > now; });
    var active = null, next = null;
    mine.forEach(function (s) {
      if (s.windowStart <= now && !active) active = s;
      else if (s.windowStart > now && !next) next = s;
    });
    return { active: active, next: next };
  }

  /**
   * Is this box allowed? row: the Boxes tab row for it, or null.
   * -> {result: 'ok'|'new'|'claim'|'pending'|'denied'}
   *   new:   unknown box; add it, waiting for approval
   *   claim: known name with no token yet (or re-imaged: hash cleared); record, unapproved
   */
  function checkBox(row, tokenHash) {
    if (!row) return { result: 'new' };
    if (!row.token_sha256) return { result: 'claim' };
    if (row.token_sha256 !== tokenHash) return { result: 'denied' };
    if (!truthy(row.approved)) return { result: 'pending' };
    return { result: 'ok' };
  }

  /** A link a box reports must point at that box's own tailnet name, with a token. */
  function validLink(link, box, tailnet) {
    var m = /^https:\/\/([a-z0-9.-]+)\/\?token=[A-Za-z0-9_-]{20,128}$/.exec(trim(link));
    if (!m) return false;
    var host = m[1];
    if (tailnet) return host === box + '.' + tailnet;
    return host.indexOf(box + '.') === 0 && /\.ts\.net$/.test(host);
  }

  /**
   * Who gets a session's link: the consultants invited to the event, plus NOTIFY_EMAILS.
   * Never other guests (the advocate, the client). Falls back to the coordinator.
   */
  function linkRecipients(session, consultants, settings, owner) {
    var active = {};
    (consultants || []).forEach(function (c) { if (truthy(c.active)) active[lower(c.email)] = true; });
    var to = session.guests.filter(function (g) { return active[g]; });
    splitEmails(settings.NOTIFY_EMAILS).forEach(function (e) { if (to.indexOf(e) === -1) to.push(e); });
    if (!to.length) to = splitEmails(settings.COORDINATOR_EMAIL || owner);
    return to;
  }

  /** Seconds until the box should ask again: often near a session, rarely otherwise. */
  function pollInterval(schedule, now) {
    if (schedule.active) return 60;
    if (schedule.next && schedule.next.windowStart - now < 20 * MIN) return 60;
    return 300;
  }

  /**
   * Sessions whose box is not online shortly before the start, not yet alerted.
   * lastSeen: {box: ms}; alerted: {sessionId: true}
   */
  function alertsDue(sessions, lastSeen, alerted, settings, now) {
    return sessions.filter(function (s) {
      var seen = lastSeen[s.box] || 0;
      return !alerted[s.id] && s.start - now <= settings.ALERT_MINUTES * MIN && s.end > now &&
        now - seen > 10 * MIN;
    });
  }

  /** What the Sessions tab should say about a session, given what the box reported. */
  function sessionStatus(prev, s, now) {
    if (/^(running|ended)/.test(prev)) return prev;
    if (now > s.windowEnd) return prev && prev !== 'scheduled' ? prev : 'missed (box never started it)';
    return prev || 'scheduled';
  }

  function linkEmail(session, box, link, settings, fmt) {
    var when = fmt(session.start, 'EEE MMM d, h:mm a') + ' to ' + fmt(session.end, 'h:mm a z');
    var m = /^https:\/\/([^/]+)\/\?token=(.+)$/.exec(link) || [];
    var host = m[1] || '', token = m[2] || '';
    return {
      subject: 'Clinic session link: ' + box + ', ' + fmt(session.start, 'EEE MMM d h:mm a'),
      body: [
        'The clinic box ' + box + ' has started ISDi for the consultation on ' + when + '.',
        'You must be signed in to Tailscale.',
        '',
        'Full link (copy it and PASTE it into your browser\'s address bar; clicking it',
        'from email or a sheet shows the sign-in page instead):',
        '',
        '    ' + link,
        '',
        'Or type https:// and the box address, then paste the access token on its sign-in page:',
        '',
        '    Address:       ' + host,
        '    Access token:  ' + token,
        '',
        'Only one browser can use the session at a time. PhoneView opens from inside ISDi.',
        'The session ends by itself at ' + fmt(session.windowEnd, 'h:mm a z') +
          ', or when you click "Close App and End Session" in ISDi.',
        'Either way, the box then deletes the session\'s data and turns off USB debugging',
        'on any Android phone still plugged in.',
        '',
        'Do not forward this email.',
      ].join('\n'),
    };
  }

  function alertEmail(session, lastSeenMs, fmt) {
    return {
      subject: 'Clinic box ' + session.box + ' is not online for the ' + fmt(session.start, 'h:mm a') + ' consultation',
      body: [
        'The consultation on ' + fmt(session.start, 'EEE MMM d, h:mm a z') + ' uses ' + session.box + ',',
        'but the box has ' + (lastSeenMs ? 'not been online since ' + fmt(lastSeenMs, 'EEE MMM d, h:mm a z') : 'never been online') + '.',
        '',
        'Ask the remote site to plug the box in (power, and the network cable or Wi-Fi it uses).',
        'It starts the session by itself within a few minutes of coming online.',
      ].join('\n'),
    };
  }

  var api = {
    DEFAULT_SETTINGS: DEFAULT_SETTINGS, SETTING_HELP: SETTING_HELP,
    parseSettings: parseSettings, splitEmails: splitEmails, truthy: truthy,
    validBoxName: validBoxName, validToken: validToken, boxesInLocation: boxesInLocation,
    eventsToSessions: eventsToSessions, scheduleForBox: scheduleForBox, checkBox: checkBox,
    validLink: validLink, linkRecipients: linkRecipients, pollInterval: pollInterval,
    alertsDue: alertsDue, sessionStatus: sessionStatus, linkEmail: linkEmail, alertEmail: alertEmail,
  };
  return api;
})();

if (typeof module !== 'undefined') module.exports = Core;
