# Getting your phone ready for a check-up

**Madison Tech Clinic — a guide for clients and advocates**

This guide helps you get your phone ready so the clinic can check it.
The clinic uses a small computer we call the **clinic box**.
You plug your phone into the clinic box with a USB cable.

The clinic box runs two tools:

- **ISDi** looks for stalkerware (hidden apps that can spy on you).
- **PhoneView** shows your phone's screen in the consultant's web browser, so they can see what you see.

To let these tools work, you turn on one setting on your phone.
On Android it is called **USB debugging**. On iPhone you tap **Trust**, and sometimes turn on **Developer Mode**.

Take your time. You can stop at any step. If something looks different from this guide, that is OK. Ask your consultant or advocate for help.

> **Good to know:** Menu names change a little between phone brands and between versions of Android and iOS.
> If you can't find a word, look for one that is close. You can also use the search box at the top of Settings.

---

## Contents

1. [Before you start](#before-you-start)
2. [Android phones](#android-phones)
3. [iPhone](#iphone)
4. [Why is this safe?](#why-is-this-safe)
5. [Turning it all off afterwards](#turning-it-all-off-afterwards)
6. [If something goes wrong](#if-something-goes-wrong)

---

## Before you start

- Know your phone's **PIN or passcode**. The phone will ask for it.
- Charge your phone a little if the battery is very low.
- Use a **data cable**. Some cheap cables only charge. They won't work.
  If nothing happens when you plug in, try a different cable.

![A phone joined by a USB data cable to the small clinic box. A note says charge-only cables will not work.](images/connect-data-cable.svg)

Which phone do you have?

- Phone made by Samsung, Google Pixel, Motorola, Xiaomi, Redmi, POCO, OnePlus, or others → go to [Android phones](#android-phones).
- iPhone → go to [iPhone](#iphone).

---

## Android phones

There are three parts:

- **Part A:** Unlock the hidden "Developer options" menu. (You only do this once.)
- **Part B:** Turn on **USB debugging**.
- **Part C:** Plug in and tap **Allow**.

### Part A — Unlock Developer options

1. Open the **Settings** app.

2. Scroll down and tap **About phone**.

   ![Android Settings list with About phone highlighted at the bottom.](images/android-01-settings-about-phone.svg)

3. Find **Build number**. Where it is depends on your phone:

   | Your phone | Where to find Build number |
   |---|---|
   | **Google Pixel** | Settings → **About phone** → **Build number** (at the bottom) |
   | **Samsung** | Settings → **About phone** → **Software information** → **Build number** |
   | **Motorola** | Settings → **About phone** → **Build number** (at the bottom) |
   | **Xiaomi, Redmi, POCO** | Settings → **About phone** → tap **MIUI version** or **HyperOS version** (instead of Build number) |
   | **Other brands** | Settings → **About phone**. It may be inside **Software information** or **Version**. |

4. Tap **Build number** **7 times** in a row.
   You will see a count down, like "You are now 3 steps away from being a developer."

   ![The About phone screen with Build number highlighted and a label that says Tap 7 times.](images/android-02-build-number.svg)

5. If the phone asks, type your **PIN**, pattern, or password.

6. You will see **"You are now a developer!"** That means it worked.

   ![A pop-up message at the bottom of the screen that says You are now a developer.](images/android-03-developer-message.svg)

   > If it says **"No need, you are already a developer"**, that's fine. Developer options are already on. Go to Part B.

### Part B — Turn on USB debugging

7. Go back to the main **Settings** screen.

8. Tap **System**, then tap **Developer options**.

   ![The System menu with Developer options highlighted.](images/android-04-system-developer-options.svg)

   Can't find it? Try these places:

   - **Samsung:** Developer options is at the very bottom of the main Settings list.
   - **Xiaomi, Redmi, POCO:** Settings → **Additional settings** → **Developer options**.
   - **Pixel, Motorola, most others:** Settings → **System** → **Developer options**.

9. Make sure the switch at the top (**Use developer options**) is **on**.

10. Scroll down to **USB debugging**. Turn the switch **on**.
    If the phone asks "Allow USB debugging?", tap **OK**.

    ![Developer options with the USB debugging switch turned on and highlighted.](images/android-05-usb-debugging-on.svg)

11. **Xiaomi, Redmi, and POCO only:** Also turn on **USB debugging (Security settings)**.
    It is just below USB debugging. It lets the consultant tap on your screen through PhoneView.
    The phone may ask you to sign in to a Mi account or have a SIM card in the phone. If this is a problem, tell your consultant. The scan can still work without it.

    ![On a Xiaomi-style phone, USB debugging (Security settings) is highlighted and turned on.](images/android-08-xiaomi-security-settings.svg)

### Part C — Plug in and tap Allow

12. Plug your phone into the clinic box with the USB cable.

13. **Unlock your phone.** The next pop-up only shows when the screen is unlocked.

14. Your phone may ask what to use USB for. Pick **File transfer** or **No data transfer**. Either one is fine.
    (Some phones don't ask. That's OK.)

    ![A Use USB for pop-up. File transfer and No data transfer are both marked as fine choices.](images/android-06-usb-mode.svg)

15. You will see **"Allow USB debugging?"**
    It shows a long code called the computer's "RSA key fingerprint". This is just the clinic box's ID. You don't need to read it.

16. **Do NOT tick "Always allow from this computer."** Leave that box empty.
    This way, your phone will ask you again next time, and will not remember the clinic box.

17. Tap **Allow**. (On some older phones the button says **OK**.)

    ![The Allow USB debugging pop-up. The Always allow box is empty and labelled Leave this box empty. The Allow button is circled.](images/android-07-allow-usb-debugging.svg)

18. You're done! While the phone is connected, you'll see a notification that says **"USB debugging connected."**
    Swipe down from the top of the screen to see it.

    ![The notification shade showing USB debugging connected.](images/android-09-usb-debugging-notification.svg)

When the check-up is over, please [turn it all off](#turning-it-all-off-afterwards).

---

## iPhone

There are two parts:

- **Part A:** Trust the clinic box. (Every iPhone needs this.)
- **Part B:** Turn on **Developer Mode**. (Only needed so PhoneView can show your screen. Only on iOS 16 or newer.)

> **Not sure which iOS you have?** Go to Settings → **General** → **About** and look at **iOS Version**.
> If it is **15 or lower**, skip Part B. Your iPhone doesn't have Developer Mode, and doesn't need it.

### Part A — Trust the clinic box

1. Plug your iPhone into the clinic box with the USB cable.

2. **Unlock your iPhone.**

3. You will see **"Trust This Computer?"** Tap **Trust**.

   ![The Trust This Computer pop-up with the Trust button circled.](images/iphone-01-trust-this-computer.svg)

4. Type your iPhone **passcode**.

That's all ISDi needs to scan the phone.

### Part B — Turn on Developer Mode (iOS 16 and newer)

You only need this if the consultant wants to use PhoneView to see your screen.

> **Important:** The Developer Mode switch is hidden at first. It only shows up **after** the iPhone has been plugged into a computer that asks for it.
> The clinic box does this for you. So keep the iPhone **plugged in and unlocked** before you look for it.

5. Keep the iPhone plugged in and unlocked.

6. Open **Settings** → **Privacy & Security**.

7. Scroll all the way to the bottom. Tap **Developer Mode**.

   ![Privacy and Security settings with Developer Mode highlighted near the bottom, under Security.](images/iphone-02-privacy-developer-mode.svg)

   > **Don't see Developer Mode?** Keep the phone plugged in and unlocked, close Settings, and open it again. If it is still missing, ask your consultant.

8. Turn the **Developer Mode** switch **on**.

9. Your iPhone says it must restart. Tap **Restart**.

   ![The Developer Mode switch turned on, and a pop-up with the Restart button circled.](images/iphone-03-developer-mode-restart.svg)

10. Wait for the iPhone to turn back on. Then **unlock it**.

11. You will see **"Turn on Developer Mode?"** Tap **Turn On**.

    ![After restart, a pop-up asks Turn on Developer Mode, with the Turn On button circled.](images/iphone-04-turn-on-developer-mode.svg)

12. Type your **passcode**.

13. If you see **"Trust This Computer?"** again, tap **Trust** and type your passcode.

You're done! When the check-up is over, please [turn it all off](#turning-it-all-off-afterwards).

---

## Why is this safe?

> **Why is this safe?**
>
> - **Your phone asks you first, every time.** Nothing happens unless the person holding the unlocked phone taps **Allow** or **Trust**.
> - **It only works through the cable.** The connection only works through the USB cable plugged into the clinic box.
> - **Unplug to stop.** Pulling out the cable ends everything right away.
> - **You can see it.** On Android, the phone shows a **"USB debugging connected"** notification the whole time it's connected.
> - **You can undo it.** The next section shows how to turn everything off.

---

## Turning it all off afterwards

**Please don't skip this part.** If USB debugging or a trusted computer is left on, someone else who gets hold of your phone could misuse it. Turning it off only takes a minute.

### Android

1. Unplug the cable.

2. Open **Settings** → **System** → **Developer options**.
   (Samsung: bottom of Settings. Xiaomi/Redmi/POCO: **Additional settings** → **Developer options**.)

3. Tap **Revoke USB debugging authorizations**. Then tap **OK**.
   This makes your phone forget every computer it has allowed.

4. Turn **USB debugging** **off**.

5. Even better: turn off the switch at the top, **Use developer options**. This turns off all developer settings and hides the menu.

![Developer options with Revoke USB debugging authorizations highlighted as step 1, USB debugging turned off as step 2, and the main Use developer options switch turned off as step 3.](images/android-10-revoke-authorizations.svg)

### iPhone

1. Unplug the cable.

2. Open **Settings** → **General** → **Transfer or Reset iPhone** → **Reset**.

3. Tap **Reset Location & Privacy**. Type your passcode and confirm.

   - This makes your iPhone **forget every computer it trusted**.
   - It does **NOT** erase your photos, messages, or apps.
   - Afterwards, apps will ask again for things like your location. That's normal. Only say yes to apps you want to allow.
   - **Be careful:** do **not** tap **Erase All Content and Settings** or the other reset choices.

   ![The iPhone Reset menu with Reset Location and Privacy highlighted, and a note that it does not erase your photos, messages or apps.](images/iphone-05-reset-location-privacy.svg)

4. If you turned on Developer Mode: open **Settings** → **Privacy & Security** → **Developer Mode** and turn it **off**. Your iPhone will restart.

---

## If something goes wrong

**Android: the "Allow USB debugging?" pop-up never shows up.**

- Unlock your phone. The pop-up only shows on an unlocked screen.
- Swipe down from the top. The pop-up may be hiding behind a notification.
- Try a different cable. Then try a different USB port on the clinic box.
- In Developer options, tap **Revoke USB debugging authorizations** → **OK**. Then unplug and plug back in.
- Turn **USB debugging** off, then on again. Then unplug and plug back in.

**Android: tapping Build number says "You are already a developer."**

- That's fine! Developer options are already on. Go to [Part B](#part-b--turn-on-usb-debugging).

**iPhone: it keeps asking "Trust This Computer?"**

- Keep the phone unlocked the whole time.
- Tap **Trust** and type your passcode each time it asks.
- Try a different cable. If it still keeps asking, tell your consultant.

**iPhone: Developer Mode is missing from Privacy & Security.**

- Make sure the phone is on iOS 16 or newer. (iOS 15 and older don't need it.)
- Keep the iPhone **plugged in and unlocked**. The switch only shows up after the clinic box asks for it.
- Close Settings and open it again. If it is still missing, ask your consultant.

**Nothing at all happens when I plug in.**

- The cable may be charge-only. Try another cable.
- Check that the phone shows it is charging.

You did great. If anything feels confusing or stressful, it's OK to pause and ask for help.
