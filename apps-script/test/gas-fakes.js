// Minimal in-memory stand-ins for the Google Apps Script services Main.js uses, so the
// real script files run unchanged in Node (unit tests and tools/emulator.js).
'use strict';
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const vm = require('vm');

const SRC = path.join(__dirname, '..', 'src');

class FakeSheet {
  constructor(name) { this.name = name; this.data = []; }
  getDataRange() { const d = this.data; return { getValues: () => d.map((r) => r.slice()) }; }
  getRange(row, col, nr = 1, nc = 1) {
    return {
      setValues: (vals) => {
        for (let i = 0; i < nr; i++) {
          while (this.data.length < row + i) this.data.push([]);
          const r = this.data[row + i - 1];
          for (let j = 0; j < nc; j++) r[col + j - 1] = vals[i][j];
        }
      },
      getValues: () => this.data.slice(row - 1, row - 1 + nr).map((r) => r.slice(col - 1, col - 1 + nc)),
    };
  }
  appendRow(r) { this.data.push(r.slice()); }
  getLastRow() { return this.data.length; }
  setFrozenRows() {}
  /** Rows as objects, for assertions. */
  objects() {
    const [h, ...rows] = this.data;
    return rows.map((r) => Object.fromEntries(h.map((k, i) => [k, r[i] === undefined ? '' : r[i]])));
  }
}

class FakeSpreadsheet {
  constructor() { this.sheets = {}; }
  getSheetByName(n) { return this.sheets[n] || null; }
  insertSheet(n) { this.sheets[n] = new FakeSheet(n); return this.sheets[n]; }
}

// Java-style date patterns as Utilities.formatDate uses them (the subset Core.js uses).
function formatDate(date, tz, pattern) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
    timeZone: tz, weekday: 'short', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit',
    hour12: true, timeZoneName: 'short',
  }).formatToParts(date).map((p) => [p.type, p.value]));
  const h24 = new Intl.DateTimeFormat('en-US', { timeZone: tz, hour: '2-digit', hourCycle: 'h23' }).format(date);
  return pattern.replace(/EEE|MMM|HH|mm|h|d|a|z/g, (t) => ({
    EEE: parts.weekday, MMM: parts.month, d: parts.day, h: parts.hour, mm: parts.minute,
    a: parts.dayPeriod, z: parts.timeZoneName, HH: h24.padStart(2, '0'),
  })[t]);
}

/**
 * makeEnv({events, now, owner, tz}) -> {ctx, ss, mail, setNow, setEvents}
 * events: [{id, location, start: Date|ms, end, guests: [email]}]
 */
function makeEnv(opts = {}) {
  const tz = opts.tz || 'America/Chicago';
  const ss = new FakeSpreadsheet();
  const mail = [];
  const triggers = [];
  let events = opts.events || [];
  let now = opts.now || Date.now();
  const cache = new Map();

  const toEvent = (e) => ({
    getId: () => e.id,
    getLocation: () => e.location || '',
    getTitle: () => e.title || '',
    getDescription: () => e.description || '',
    getStartTime: () => new Date(e.start),
    getEndTime: () => new Date(e.end),
    getGuestList: () => (e.guests || []).map((g) => ({ getEmail: () => g })),
  });
  const calendar = {
    getEvents: (from, to) => events.filter((e) => +new Date(e.end) > +from && +new Date(e.start) < +to).map(toEvent),
  };

  class FakeDate extends Date {
    constructor(...a) { if (a.length) super(...a); else super(now); }
    static now() { return now; }
  }

  const ctx = {
    console: { log() {}, error: (...a) => (opts.quiet ? null : console.error(...a)) },
    JSON, Math, Object, Array, String, Number, RegExp, Error, isFinite,
    Date: FakeDate,
    SpreadsheetApp: {
      getActiveSpreadsheet: () => ss,
      getUi: () => ({
        createMenu: () => ({ addItem() { return this; }, addToUi() {} }),
        alert: (m) => { ctx.lastAlert = m; },
      }),
    },
    CalendarApp: { getDefaultCalendar: () => calendar, getCalendarById: (id) => (id === 'missing' ? null : calendar) },
    MailApp: { sendEmail: (m) => mail.push(m) },
    Utilities: {
      DigestAlgorithm: { SHA_256: 'sha256' }, Charset: { UTF_8: 'utf8' },
      computeDigest: (alg, s) => Array.from(crypto.createHash(alg).update(s, 'utf8').digest()).map((b) => (b > 127 ? b - 256 : b)),
      formatDate,
    },
    Session: {
      getScriptTimeZone: () => tz,
      getEffectiveUser: () => ({ getEmail: () => opts.owner || 'owner@example.org' }),
    },
    LockService: { getScriptLock: () => ({ waitLock() {}, releaseLock() {} }) },
    CacheService: {
      getScriptCache: () => ({ get: (k) => (opts.noCache ? null : cache.get(k) || null), put: (k, v) => cache.set(k, v) }),
    },
    ContentService: {
      MimeType: { JSON: 'application/json' },
      createTextOutput: (t) => ({ text: t, setMimeType() { return this; }, getContent() { return t; } }),
    },
    ScriptApp: {
      getProjectTriggers: () => triggers,
      newTrigger: (fn) => ({ timeBased: () => ({ everyMinutes: () => ({ create: () => triggers.push({ getHandlerFunction: () => fn }) }) }) }),
      getService: () => ({ getUrl: () => 'https://script.google.com/macros/s/FAKE/exec' }),
    },
  };
  vm.createContext(ctx);
  for (const f of ['Core.js', 'Main.js']) {
    vm.runInContext(fs.readFileSync(path.join(SRC, f), 'utf8'), ctx, { filename: f });
  }
  return {
    ctx, ss, mail, triggers,
    setNow: (t) => { now = +t; },
    setEvents: (e) => { events = e; cache.clear(); },
    sheet: (n) => ss.getSheetByName(n),
    post: (body) => JSON.parse(ctx.doPost({ postData: { contents: typeof body === 'string' ? body : JSON.stringify(body) } }).getContent()),
  };
}

module.exports = { makeEnv, formatDate, FakeSheet };
