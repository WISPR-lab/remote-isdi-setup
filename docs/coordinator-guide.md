# Coordinator guide: scheduling remote consultations

For the clinic coordinator: how to book a consultation so that the right clinic box
starts ISDi by itself and the consultants get the link. No terminal needed. The
technical side is in [technical-guide.md](technical-guide.md).

## How it works

1. You book the consultation as usual (cal.com, or straight in the clinic's Google
   Calendar) and name the **clinic box** in the event's description.
2. A small program in the **Clinic boxes** Google Sheet (an Apps Script, the
   "coordinator-program") reads the calendar. Each box asks it every few minutes
   whether a consultation is scheduled for it.
3. **One hour before the start**, the box starts ISDi with a fresh access link. The
   consultants invited to the event get it by email. The advocate and other guests
   do not.
4. When the consultant clicks **Close App and End Session** in ISDi, or **one hour
   after the scheduled end**, the box stops ISDi and deletes everything from the
   session: scan results, phone pairings, and it turns off USB debugging on an
   Android phone that is still plugged in.

The box only ever *asks* the sheet; nothing in the sheet can reach into a box.

## The Clinic boxes sheet

It is in the clinic's Google Drive, owned by the clinic Google account. It has a
**Clinic boxes** menu (wait a few seconds after opening) and four tabs:

| Tab | What it is | Who edits it |
|---|---|---|
| **Boxes** | Every clinic box, whether it is approved, when it was last online | You (approve, fill in organization/contact/notes) |
| **Consultants** | Who may receive session links | You |
| **Sessions** | Upcoming and past consultations and what happened | Nobody: the program writes it |
| **Settings** | Timings and addresses | Rarely; see the end of this guide |

Don't rename tabs or column headings, and don't edit `token_sha256` unless this guide
says so.

## Booking a consultation

In cal.com (or the calendar event it creates):

- **Description:** put the box name on a line of its own, exactly as in the Boxes
  tab, e.g. `wyse-ab12cd3`. It may also go in the location or title, but the location
  usually holds the Zoom link. The title can be anything ("Remote Tech Clinic
  Consultation - …"); it is not checked.
- **Guests:** invite the consultant(s). Only guests who are listed (and active) in
  the **Consultants** tab get the link, so the advocate can be invited as usual.
- **Time:** the box starts ISDi one hour before the start and stops it one hour
  after the end. Book at least a day ahead so the remote site can plan to have the
  box plugged in.

Within 10 minutes the consultation appears in the **Sessions** tab as *scheduled*
(menu **Clinic boxes → Refresh Sessions now** to see it at once). If it doesn't, the
box name is misspelled, missing from the description, or the box is not approved.

**Rescheduling or cancelling:** just do it in cal.com. A moved consultation shows up
as a new *scheduled* row, and the old row changes to *cancelled or moved*. If ISDi is
already running when you cancel, the box stops it within about a minute.

Privacy: don't put the client's name or details in the event; the program never
copies titles or descriptions into the sheet, but calendars are seen by many people.

## On the day

| When | What happens | What you do |
|---|---|---|
| Start − 1 h | The box starts ISDi; consultants get "Clinic session link: wyse-…"; Sessions shows *running* | Nothing |
| Start − 15 min, box offline | You get "Clinic box wyse-… is not online for the … consultation" | Ask the remote site to plug the box in (power and network). It starts by itself within a few minutes. |
| Session ends | Sessions shows *ended (…)* and the link disappears | Nothing |

### The link email

It contains the full link **and**, on separate lines, the box address and the access
token, because clicking a link inside an email or a spreadsheet can land on ISDi's
sign-in page (and URL Defense rewrites links). Tell consultants:

- **Copy the link and paste it into the browser's address bar**, or
- open `https://` + the box address and paste the **access token** into the sign-in box.

They must be signed in to Tailscale. Only one browser can use a session at a time. The
email must not be forwarded.

### What the Sessions statuses mean

| Status | Meaning |
|---|---|
| *scheduled* | Booked; the box will start it one hour before |
| *running* | ISDi is up; `link` and `emailed_to` are filled in |
| *ended (consultant ended it)* | The consultant clicked Close App and End Session |
| *ended (scheduled end)* | One hour after the end time passed |
| *ended (cancelled or moved)* | The event was cancelled or moved while ISDi was running |
| *ended (ISDi kept crashing)* | ISDi failed three times; tell the tech consultants |
| *cancelled or moved* | The event left the calendar before it started |
| *missed (box never started it)* | The box was never online during the session window |
| *running, but the box reported an invalid link* | Something is wrong on the box; no email was sent. Tell the tech consultants. |

`alerted` holds the time of a "box not online" email, if one was sent.

## Adding a clinic box

A tech consultant sets the box up (technical guide, "Scheduled sessions"). When the
box first contacts the sheet it adds itself to the **Boxes** tab with
`approved` unticked and status *new: tick "approved" to allow*. Then you:

1. Check the box name matches the label on the box (or what the tech consultant told
   you; they can confirm it with `sudo wyse-session fingerprint`, which prints the
   first 12 characters of the box's `token_sha256`).
2. Tick **approved**.
3. Fill in **organization**, **contact** and **notes** (e.g. which room it lives in).
   Don't write a shelter's street address: some are confidential by law.

Within a few minutes the status changes to *ok* and `last_seen` keeps updating
whenever the box is online. A box that is unplugged between consultations is normal.

**Status "REFUSED a different token":** another box (or the same box after being
re-imaged) is using this name. If the tech consultant confirms the box was re-imaged,
clear its `token_sha256` cell; the box records its new one within 5 minutes; tick
**approved** again. If nobody re-imaged it, leave it and tell the tech consultants.

**Retiring a box:** untick **approved** (or delete the row). It then gets no sessions.

## Adding or removing a consultant

Two places, both needed:

1. **Tailscale** (an admin does this): invite the consultant to the tailnet with
   their email and add them to `group:consultants`. They install Tailscale on their
   laptop and sign in with that email. This is once per consultant, not per
   consultation.
2. **Consultants tab:** add a row: `email` (the address they are invited to events
   with), `name`, `active` = `TRUE`.

To remove someone: set `active` to `FALSE` (or delete the row), and ask the admin to
remove them from Tailscale.

## Settings tab

| Key | Default | What it does |
|---|---|---|
| `CALENDAR_ID` | empty | Which calendar to read. Empty = the clinic account's main calendar. |
| `COORDINATOR_EMAIL` | the clinic account | Who gets "box not online" alerts, and the link when no invited guest is a listed consultant |
| `NOTIFY_EMAILS` | empty | Extra recipients of every link, comma separated |
| `TAILNET` | | The tailnet name (`tail….ts.net`). Links on any other address are refused. |
| `LEAD_MINUTES` | 60 | How long before the start the box starts ISDi |
| `GRACE_MINUTES` | 60 | How long after the end it stops ISDi |
| `ALERT_MINUTES` | 15 | When to alert you if the box is not online |
| `LOOKAHEAD_DAYS` | 14 | How far ahead the Sessions tab lists consultations |

Other menu items: **Send me a test email** checks that email works; **Set up** is
safe to run again (it re-creates missing tabs and the 10-minute timer).

## When something doesn't work

| Problem | Check |
|---|---|
| The consultation is not in Sessions | Box name in the description? Box approved? **Refresh Sessions now** |
| No link email at start − 1 h | Is the box online (`last_seen` recent)? Is the consultant in Consultants with `active` TRUE and invited to the event? Look in spam. |
| The link opens a sign-in page | Paste the link into the address bar, or paste the access token from the email |
| The link doesn't open at all | The consultant isn't signed in to Tailscale, or isn't in `group:consultants` |
| Box `status` says *waiting for approval* | Tick **approved** |
| An unknown box appeared in Boxes | Leave it unapproved and tell the tech consultants (at most 20 unapproved boxes are kept) |

## For developers

The code is in [`apps-script/`](../apps-script/): `src/Core.js` (decisions, plain
JavaScript), `src/Main.js` (calendar, sheet, email), `test/` (Node tests against fake
Google services). `npm test` runs them; `npm run emulate` runs a local copy of the web
app for testing a box over an SSH tunnel (see `tools/emulator.js`).

Deploying needs the clinic Google account: `npx @google/clasp login`, then create
`apps-script/.clasp.json` containing `{"scriptId": "<script id>", "rootDir": "src"}`
(the id is in the script editor's Project Settings), save the web-app deployment id
(Deploy → Manage deployments) in `apps-script/.deployment-id`, and run
`tools/deploy.sh`. It runs the tests, uploads the
code and updates the **same** web address, so the boxes need no change. `.clasp.json`
and `.deployment-id` are not in git.
