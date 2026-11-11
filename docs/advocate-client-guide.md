# The clinic box: what it does and how your phone stays safe

**Madison Tech Clinic — for clients and advocates**

This page explains, in plain words, what happens when a Madison Tech Clinic consultant
checks a phone from far away. It also explains why nobody can get into your phone
without you, and how you can tell when someone is looking at it.

---

## The short version

- Your phone is connected to a small computer (the **clinic box**) with a **cable**.
- A trained consultant looks at your phone **through that box**, from their office.
- **Nothing happens unless you allow it on your phone.** You unlock the phone and tap
  **Allow** (Android) or **Trust** (iPhone) yourself.
- **You can stop at any moment by unplugging the cable.** Everything ends right away.
- **Nobody can reach your phone over the Internet.** The connection only works while
  the cable is plugged into the clinic box.
- At the end, you turn the settings off again. Your advocate or the consultant will
  help you.

---

## What is the clinic box?

It is a small grey computer, about the size of a paperback book. It stays at your
advocate's office. It has no screen. It runs two tools:

| Tool | What it does |
|---|---|
| **ISDi** | Looks at the list of apps on your phone and checks it for **stalkerware**: hidden apps someone may have put there to spy on you. |
| **PhoneView** | Shows your phone's screen to the consultant, so they can see what you see and help you check settings. |

The consultant uses these tools from their own computer, over a private, encrypted
connection to the box (see "Who can connect to the box?").

---

## What happens during a check

1. **You plug your phone into the clinic box** with the cable your advocate gives you.
2. **You turn on one setting** on your phone. On Android this is called
   **USB debugging**. On iPhone you tap **Trust**, and sometimes turn on
   **Developer Mode**. The step-by-step guide with pictures is in
   [phone-setup-guide.md](phone-setup-guide.md).
3. **Your phone asks you for permission.** A message pops up, such as
   *"Allow USB debugging?"* or *"Trust This Computer?"*. Nothing works until you tap
   **Allow** or **Trust** and enter your PIN or passcode.
4. **The consultant checks your phone.** They look at the apps and settings with ISDi.
   They may also use PhoneView to see your screen. With PhoneView they can also tap and
   type on your phone, for example to open a settings page. **You see every action on
   your phone's screen as it happens.**
5. **The consultant talks you through what they find.** They do not delete or change
   anything on your phone without asking you first.
6. **At the end, you unplug the phone and turn the settings off** (see below).

You can ask questions at any time. You can say "stop" at any time, or just unplug the
cable.

---

## How is remote access protected?

Several separate locks must all be open at the same time. If any one of them is
closed, nobody can see or touch your phone.

### Lock 1: The cable

The connection uses the **USB cable** between your phone and the clinic box. Nothing
goes over Wi-Fi or mobile data to your phone. **When the cable is unplugged, the
connection is gone.** It cannot be turned back on from far away.

### Lock 2: Your permission, on your phone

Your phone itself asks before it lets a computer in:

- **Android** asks *"Allow USB debugging?"* and shows a code that identifies the clinic
  box. Only someone holding your **unlocked** phone can tap **Allow**.
  We ask you to **leave "Always allow from this computer" unticked**, so the phone asks
  again next time.
- **iPhone** asks *"Trust This Computer?"* and then asks for your **passcode**.
  Developer Mode also needs your passcode and a restart.

Your PIN and passcode stay on your phone. The clinic box never sees them.

### Lock 3: Only the clinic's consultants can reach the box

The clinic box is **not reachable from the Internet**. It only accepts connections over
a private, encrypted network (it is called Tailscale). Only computers that the clinic
has approved, belonging to its consultants, can join that network.

### Lock 4: A new secret link for every session

Each time a consultant starts a check, the box creates a new, random, secret link. The
link stops working when the session ends. An old link cannot be used again.

### What stays on the box, and what doesn't

- **Screenshots** the consultant takes in PhoneView (for example, to show you
  something, or for your records) are **deleted when PhoneView is closed**. If they
  are needed, the consultant downloads them first as a PDF. Ask what they will be used
  for.
- **Video of your screen and anything typed** through PhoneView is **not saved**.
- **ISDi's scan results** (the list of apps it checked and what it found) are kept on
  the clinic box so the consultant can explain them. Ask your advocate how long the
  clinic keeps them and how to have them deleted.
- The box keeps a note of **which consultant** looked at a phone and **when**, so that
  every use can be checked later.

### What is put on your phone?

- **ISDi installs nothing.**
- On Android, **PhoneView copies a small temporary helper** onto the phone to send the
  picture of the screen. It is not an app, and it does not appear in your app list. It
  stops and is removed when screen sharing ends.
- Nothing stays running on your phone after you unplug.

---

## How can I tell when someone is connected?

| Sign | Android | iPhone |
|---|---|---|
| You were asked for permission | *"Allow USB debugging?"* | *"Trust This Computer?"* + passcode |
| A message stays on screen while connected | Yes: a notification **"USB debugging connected"** stays in your notifications as long as the cable is in | No lasting icon. But nothing can connect unless the cable is plugged into a box you have trusted |
| You see what the consultant does | Yes: if they use PhoneView to tap or type, your screen moves by itself, live | Yes, the same |
| How to end it | Unplug the cable | Unplug the cable |

**If your phone is not plugged into the clinic box, nobody is connected to it through
the clinic box.**

---

## After the check: turn the settings off

This matters. If USB debugging or Developer Mode is left on, someone who gets hold of
your phone **and** knows your PIN could use a computer to look into it later. Turning
the settings off closes that door.

**Android**

1. Open **Settings → System → Developer options**.
2. Tap **Revoke USB debugging authorizations**, then **OK**. (This makes the phone
   forget every computer it allowed.)
3. Turn off **USB debugging** (or turn off Developer options completely).

**iPhone**

1. Open **Settings → General → Transfer or Reset iPhone → Reset**.
2. Tap **Reset Location & Privacy** and enter your passcode. (This makes the iPhone
   forget every computer it trusted. It does **not** erase your photos, messages or
   apps. Some apps will ask again for permission to use your location.)
3. If Developer Mode was turned on: **Settings → Privacy & Security → Developer Mode**
   → turn it off. The phone restarts.

Do **not** tap "Erase All Content and Settings". That would wipe your phone.

The pictures for these steps are in [phone-setup-guide.md](phone-setup-guide.md),
section "Turning it all off afterwards".

---

## Questions people often ask

**Can the consultant see my messages and photos?**
Only what is on your screen, while PhoneView is open, and only things you choose to
open with them. ISDi itself only looks at the list of apps and some settings. You
decide what to show. You can ask the consultant to stop looking at anything.

**Can the consultant get into my phone later, from home?**
No. The connection needs the cable plugged into the clinic box, your permission on the
phone, and a new secret link. When you go home, none of these are there. Turning the
settings off afterwards closes the last door.

**Could the person who hurt me use the clinic box?**
The box is not reachable from the Internet. Only the clinic's approved consultants can
connect to it, and each session needs a new secret link.

**Will the abuser know my phone was checked?**
The check itself does not send any message. But some stalkerware may report that the
phone was plugged into a computer, or that settings changed. If you are worried that
someone is watching your phone, talk with your advocate **before** the check about what
is safest for you. Sometimes it is safer to leave things as they are for now and make a
plan first.

**What if I change my mind halfway through?**
Say so, or unplug the cable. It ends immediately. Nothing bad happens to your phone.

**Does this cost anything or use my data plan?**
It doesn't use your phone's mobile data. The clinic box uses the office's Internet.

---

## For advocates: a checklist

Before:
- [ ] Talk with the client about safety: could a change on the phone, or the visit
      itself, put them at risk?
- [ ] Have the phone charged, the PIN/passcode known, and a **data** USB cable ready.
- [ ] Explain the four locks above in your own words. Reassure the client they can stop
      at any time.

During:
- [ ] The client does the steps on their own phone (Allow / Trust / Developer Mode).
- [ ] Android: check **"Always allow from this computer" is unticked**.

After:
- [ ] Help the client turn the settings off (section above).
- [ ] Ask the consultant what was saved (screenshots PDF, scan results) and where it
      will be kept.
- [ ] Unplug the phone. Leave the clinic box plugged in and switched on. It is meant to
      stay on all the time.

If the consultant says the clinic box is "offline", see the box's label: you may be
asked to unplug its power for 10 seconds and plug it back in, or to connect it to the
office Wi-Fi with your phone (the consultant will guide you).
