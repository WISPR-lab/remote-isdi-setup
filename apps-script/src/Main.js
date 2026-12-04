/**
 * Main.js: the coordinator-program, as a Google Apps Script bound to the "Clinic boxes"
 * registry sheet. It connects Core.js to Google's services:
 *
 *   doPost      the boxes ask "anything scheduled for me?" and report their session
 *   checkSessions   every 10 minutes: refresh the Sessions tab, alert the coordinator
 *   onOpen      the "Clinic boxes" menu in the sheet
 *
 * The boxes only ever ask; nothing here can reach into a box. See docs/coordinator-guide.md.
 */

var SHEETS = {
  Boxes: ['box', 'approved', 'token_sha256', 'organization', 'contact', 'notes', 'last_seen', 'kit_version', 'status'],
  Consultants: ['email', 'name', 'active'],
  Sessions: ['session_id', 'box', 'start', 'end', 'status', 'link', 'emailed_to', 'alerted', 'updated'],
  Settings: ['key', 'value', 'description'],
};
var API_VERSION = 1;
var MAX_WAITING = 20;   // unapproved boxes kept in the Boxes tab

// ------------------------------------------------------------------ sheet tables

/** A tab as a list of row objects keyed by its header; _row is the sheet row number. */
function table_(name) {
  var sheet = SpreadsheetApp.getActiveSpreadsheet().getSheetByName(name);
  if (!sheet) throw new Error('Missing tab "' + name + '": run Clinic boxes > Set up');
  var values = sheet.getDataRange().getValues();
  var header = values.length ? values[0].map(function (h) { return String(h).trim(); }) : SHEETS[name];
  var rows = [];
  for (var i = 1; i < values.length; i++) {
    var o = { _row: i + 1 };
    header.forEach(function (h, j) { o[h] = values[i][j]; });
    rows.push(o);
  }
  return {
    rows: rows,
    find: function (field, value) {
      for (var i = 0; i < rows.length; i++) if (String(rows[i][field]).trim().toLowerCase() === String(value).toLowerCase()) return rows[i];
      return null;
    },
    update: function (row, fields) {
      Object.keys(fields).forEach(function (f) {
        var c = header.indexOf(f);
        if (c === -1) return;
        sheet.getRange(row._row, c + 1, 1, 1).setValues([[fields[f]]]);
        row[f] = fields[f];
      });
    },
    append: function (fields) {
      sheet.appendRow(header.map(function (h) { return fields[h] === undefined ? '' : fields[h]; }));
      var o = { _row: sheet.getLastRow() };
      header.forEach(function (h) { o[h] = fields[h] === undefined ? '' : fields[h]; });
      rows.push(o);
      return o;
    },
  };
}

function ensureSheets_() {
  var ss = SpreadsheetApp.getActiveSpreadsheet();
  Object.keys(SHEETS).forEach(function (name) {
    var sh = ss.getSheetByName(name);
    if (!sh) {
      sh = ss.insertSheet(name);
      sh.appendRow(SHEETS[name]);
      sh.setFrozenRows(1);
    }
  });
  var settings = table_('Settings');
  Object.keys(Core.DEFAULT_SETTINGS).forEach(function (k) {
    if (!settings.find('key', k)) {
      var v = Core.DEFAULT_SETTINGS[k];
      if (k === 'COORDINATOR_EMAIL') v = owner_();
      settings.append({ key: k, value: v, description: Core.SETTING_HELP[k] });
    }
  });
}

function settings_() {
  return Core.parseSettings(table_('Settings').rows.map(function (r) { return [r.key, r.value]; }));
}

function owner_() {
  try { return Session.getEffectiveUser().getEmail() || ''; } catch (e) { return ''; }
}

// ------------------------------------------------------------------ helpers

function sha256hex_(s) {
  var bytes = Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, s, Utilities.Charset.UTF_8);
  return bytes.map(function (b) { return ('0' + ((b + 256) % 256).toString(16)).slice(-2); }).join('');
}
function sessionKey_(eventKey, start) { return sha256hex_(eventKey + '|' + start).slice(0, 16); }

function fmt_(ms, pattern) {
  return Utilities.formatDate(new Date(ms), Session.getScriptTimeZone(), pattern);
}

function approvedBoxes_(boxes) {
  return boxes.rows.filter(function (r) { return Core.truthy(r.approved) && Core.validBoxName(String(r.box).trim().toLowerCase()); })
    .map(function (r) { return String(r.box).trim().toLowerCase(); });
}

/** Sessions from the calendar (cached for a minute: every box polls). */
function readSessions_(settings, approved, now) {
  var cache = CacheService.getScriptCache();
  var ck = 'events:' + settings.CALENDAR_ID + ':' + Math.floor(now / 60000);
  var events = null;
  var hit = cache.get(ck);
  if (hit) events = JSON.parse(hit);
  if (!events) {
    var cal = settings.CALENDAR_ID ? CalendarApp.getCalendarById(settings.CALENDAR_ID) : CalendarApp.getDefaultCalendar();
    if (!cal) throw new Error('Calendar not found: ' + settings.CALENDAR_ID);
    var from = new Date(now - 24 * 3600 * 1000), to = new Date(now + settings.LOOKAHEAD_DAYS * 24 * 3600 * 1000);
    events = cal.getEvents(from, to).map(function (e) {
      return {
        id: e.getId(), location: e.getLocation(), title: e.getTitle(), description: e.getDescription(), start: e.getStartTime().getTime(), end: e.getEndTime().getTime(),
        guests: e.getGuestList(true).map(function (g) { return g.getEmail(); }),
      };
    });
    try { cache.put(ck, JSON.stringify(events), 90); } catch (err) { /* too large to cache: fine */ }
  }
  return Core.eventsToSessions(events, approved, settings, sessionKey_);
}

function json_(o) {
  return ContentService.createTextOutput(JSON.stringify(o)).setMimeType(ContentService.MimeType.JSON);
}

function withLock_(fn) {
  var lock = LockService.getScriptLock();
  lock.waitLock(25000);
  try { return fn(); } finally { lock.releaseLock(); }
}

function upsertSession_(sessions, s, fields, now) {
  var row = sessions.find('session_id', s.id);
  var base = { box: s.box, start: new Date(s.start), end: new Date(s.end), updated: new Date(now) };
  Object.keys(fields).forEach(function (k) { base[k] = fields[k]; });
  if (row) { sessions.update(row, base); return row; }
  base.session_id = s.id;
  return sessions.append(base);
}

// ------------------------------------------------------------------ the boxes' endpoint

/** Health check for a browser: no data. */
function doGet() {
  return json_({ ok: true, service: 'clinic-boxes', api: API_VERSION });
}

/**
 * A box asks for its schedule and reports its state.
 * Request:  {box, token, kit, running: {session, link} | null, ended: {session, reason} | null}
 * Response: {ok, status, now, session: {id, start, end, stop_at} | null, next: {start} | null, poll}
 */
function doPost(e) {
  var req;
  try { req = JSON.parse(e && e.postData && e.postData.contents || ''); } catch (err) { return json_({ ok: false, status: 'bad request' }); }
  try {
    return json_(withLock_(function () { return handlePoll_(req, Date.now()); }));
  } catch (err) {
    console.error('poll failed: ' + (err && err.stack || err));
    return json_({ ok: false, status: 'server error', retry: 120 });
  }
}

function handlePoll_(req, now) {
  var box = String(req.box || '').trim().toLowerCase();
  if (!Core.validBoxName(box) || !Core.validToken(req.token)) return { ok: false, status: 'bad request' };
  var hash = sha256hex_(String(req.token).trim());
  var boxes = table_('Boxes');
  var row = boxes.find('box', box);
  var check = Core.checkBox(row && { approved: row.approved, token_sha256: String(row.token_sha256).trim() }, hash);
  var kit = String(req.kit || '').slice(0, 40);

  if (check.result === 'new') {
    // Anyone who finds the web address could post here: cap unapproved registrations.
    var waiting = boxes.rows.filter(function (r) { return !Core.truthy(r.approved); }).length;
    if (waiting >= MAX_WAITING) return { ok: false, status: 'pending', poll: 900 };
    boxes.append({ box: box, approved: false, token_sha256: hash, last_seen: new Date(now), kit_version: kit,
      status: 'new: tick "approved" to allow' });
    return { ok: false, status: 'pending', poll: 300 };
  }
  if (check.result === 'claim') {
    boxes.update(row, { approved: false, token_sha256: hash, last_seen: new Date(now), kit_version: kit,
      status: 'new token: tick "approved" to allow' });
    return { ok: false, status: 'pending', poll: 300 };
  }
  if (check.result === 'denied') {
    boxes.update(row, { status: 'REFUSED a different token at ' + fmt_(now, 'MMM d HH:mm') +
      ' (re-imaged? clear token_sha256 to accept the new one)' });
    return { ok: false, status: 'denied', poll: 900 };
  }
  boxes.update(row, { last_seen: new Date(now), kit_version: kit,
    status: check.result === 'pending' ? 'waiting for approval' : 'ok' });
  if (check.result === 'pending') return { ok: false, status: 'pending', poll: 300 };

  var settings = settings_();
  var all = readSessions_(settings, approvedBoxes_(boxes), now);
  var sched = Core.scheduleForBox(all, box, now);
  var sessions = table_('Sessions');
  var byId = {};
  all.forEach(function (s) { byId[s.id] = s; });

  if (req.ended && byId[req.ended.session]) {
    var why = String(req.ended.reason || 'ended').slice(0, 60);
    upsertSession_(sessions, byId[req.ended.session], { status: 'ended (' + why + ')', link: '' }, now);
  }
  if (req.running && byId[req.running.session]) {
    var s = byId[req.running.session];
    var link = String(req.running.link || '');
    if (!Core.validLink(link, box, settings.TAILNET)) {
      upsertSession_(sessions, s, { status: 'running, but the box reported an invalid link' }, now);
    } else {
      var srow = sessions.find('session_id', s.id);
      if (!srow || srow.link !== link) {
        var to = Core.linkRecipients(s, table_('Consultants').rows, settings, owner_());
        var mail = Core.linkEmail(s, box, link, settings, fmt_);
        MailApp.sendEmail({ to: to.join(','), subject: mail.subject, body: mail.body, name: 'Clinic boxes' });
        upsertSession_(sessions, s, { status: 'running', link: link, emailed_to: to.join(', ') }, now);
      } else if (!/^running$/.test(srow.status)) {
        upsertSession_(sessions, s, { status: 'running' }, now);
      }
    }
  }

  var a = sched.active;
  return {
    ok: true, status: 'ok', api: API_VERSION, now: now,
    session: a ? { id: a.id, start: a.start, end: a.end, stop_at: a.windowEnd } : null,
    next: sched.next ? { start: sched.next.start, start_at: sched.next.windowStart } : null,
    poll: Core.pollInterval(sched, now),
  };
}

// ------------------------------------------------------------------ every 10 minutes

function checkSessions() {
  withLock_(function () { checkSessions_(Date.now()); });
}

function checkSessions_(now) {
  var settings = settings_();
  var boxes = table_('Boxes');
  var all = readSessions_(settings, approvedBoxes_(boxes), now);
  var sessions = table_('Sessions');
  var seen = {}, lastSeen = {}, alerted = {};
  boxes.rows.forEach(function (r) {
    var t = r.last_seen instanceof Date ? r.last_seen.getTime() : Date.parse(r.last_seen);
    if (t) lastSeen[String(r.box).trim().toLowerCase()] = t;
  });
  sessions.rows.forEach(function (r) { if (r.alerted) alerted[r.session_id] = true; });

  all.forEach(function (s) {
    seen[s.id] = true;
    var row = sessions.find('session_id', s.id);
    var status = Core.sessionStatus(row ? String(row.status) : '', s, now);
    if (!row || String(row.status) !== status || +row.start !== s.start || +row.end !== s.end) {
      upsertSession_(sessions, s, { status: status }, now);
    }
  });
  // Scheduled sessions that left the calendar (cancelled or moved to another time).
  sessions.rows.forEach(function (r) {
    if (!seen[r.session_id] && String(r.status) === 'scheduled' && +r.start > now) {
      sessions.update(r, { status: 'cancelled or moved', updated: new Date(now) });
    }
  });
  var to = Core.splitEmails(settings.COORDINATOR_EMAIL || owner_());
  Core.alertsDue(all, lastSeen, alerted, settings, now).forEach(function (s) {
    if (to.length) {
      var mail = Core.alertEmail(s, lastSeen[s.box], fmt_);
      MailApp.sendEmail({ to: to.join(','), subject: mail.subject, body: mail.body, name: 'Clinic boxes' });
    }
    upsertSession_(sessions, s, { alerted: new Date(now) }, now);
  });
}

// ------------------------------------------------------------------ menu

function onOpen() {
  SpreadsheetApp.getUi().createMenu('Clinic boxes')
    .addItem('Set up (tabs, timer, web address)', 'setup')
    .addItem('Refresh Sessions now', 'checkSessions')
    .addItem('Send me a test email', 'sendTestEmail')
    .addToUi();
}

function setup() {
  ensureSheets_();
  var exists = ScriptApp.getProjectTriggers().some(function (t) { return t.getHandlerFunction() === 'checkSessions'; });
  if (!exists) ScriptApp.newTrigger('checkSessions').timeBased().everyMinutes(10).create();
  checkSessions();
  var url = ScriptApp.getService().getUrl();
  SpreadsheetApp.getUi().alert('Clinic boxes is set up.\n\nBoxes use this address (setup-wyse.sh --coordinator-url):\n\n' +
    (url || '(not deployed yet: deploy it as a web app first)') +
    '\n\nThe Sessions tab refreshes every 10 minutes.');
}

function sendTestEmail() {
  var to = Core.splitEmails(settings_().COORDINATOR_EMAIL || owner_());
  MailApp.sendEmail({ to: to.join(','), subject: 'Clinic boxes: test email',
    body: 'Email from the Clinic boxes script works.', name: 'Clinic boxes' });
  SpreadsheetApp.getUi().alert('Sent to ' + to.join(', '));
}
