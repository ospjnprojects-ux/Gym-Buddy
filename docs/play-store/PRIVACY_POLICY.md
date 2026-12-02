# Gym Buddy - Privacy Policy

> For the team: publish this text on a public web page (for example GitHub Pages or a Google
> Site) and paste that URL into Play Console > App content > Privacy policy. Replace the
> placeholders in [square brackets]. It describes what the code of version 0.17.0 does
> (checked in the source on 2026-12-02). Update it when features change.

**Effective date:** [DATE]
**Developer:** [DEVELOPER NAME]
**Contact:** [CONTACT EMAIL]

## Short version

- Gym Buddy is a workout, food and habit log that keeps your data **on your phone**.
- It works fully **without any account and without any server** ("Use without a server").
- It has **no ads, no analytics of our own, no tracking**, and we do not sell data.
- Only if **you** connect it to a GymBuddy server (one you or someone you trust runs, usually on a
  computer at home) can data go there, and only the kinds you switch on. Gym Buddy is open source
  and the server is self-hosted: that data lives on that server, not with us.
- A few features talk to outside services only when you use them: Open Food Facts (barcode
  lookups) and, if you choose and bring your own key, a travel-time provider.

## 1. Data kept on your phone

Everything you log stays in the app's private storage on your phone: workouts and sets, sessions
and routines, check-in notes, photos, voice notes and videos, gyms you save (with their map
position), food diary entries, products you scanned, notes, reminders and their log, gym visits
(kept 90 days), NFC sticker ids you paired, streaks and rewards, settings. Other apps cannot read
it. Uninstalling the app, or Android Settings > Apps > Gym Buddy > Storage > Clear data, deletes
all of it.

## 2. Permissions and why

| Permission | Used for | When |
|---|---|---|
| Camera | Scanning a server's QR code, food barcodes and nutrition labels; check-in and product photos | Only while you use those screens |
| Microphone | Voice notes in check-ins and feedback | Only while you record |
| Location (precise / approximate) | Knowing whether you are at your gym (streak rule), start/end point of a workout, distance to a saved gym | While the app is open |
| Location in the background ("Allow all the time") | Optional **gym presence**: Android tells the app when you arrive at or leave a gym you saved, for reminders and streaks. No route is recorded, no constant GPS. Off until you switch it on after an explanation screen | Only after you opt in |
| Notifications | Workout and food reminders, motivation messages (max 4 a day) | If you allow them |
| NFC | Reading the id of gym stickers you pair (nothing is written) | When you tap a sticker |
| Network / Internet | Optional server sync, barcode lookups, travel time | See sections 3 and 4 |
| Run at startup, keep awake | Re-plan reminders after a restart; keep the screen on during a timed exercise | Automatic |

Label reading uses Google's on-device text recognition (ML Kit): the photo is read **on the
phone** and is not sent anywhere by Gym Buddy. Cutting a product out of its photo uses Google
Play services on the phone. Google's ML Kit libraries send Google anonymous technical data
(device model, Android version, app version, a per-installation id, performance and error codes)
for diagnostics; they do not send your photos or text. See Google's ML Kit data disclosure.

## 3. Optional: your own GymBuddy server

Gym Buddy can sync with a GymBuddy server, software that runs on a computer you control (or that
a person you trust runs, for example the person who invited you). We do not run a server for
Play users and we receive nothing from it unless it is our own server and you chose to connect
to it.

If you connect a server:
- **Account:** a username and password on that server. The password is checked by the server;
  the phone keeps only a salted hash to let you log in offline.
- **Encrypted backup (optional):** your data is encrypted **on your phone** before it is sent
  (PIN + an object you remember). The server stores it but **cannot read it**.
- **Readable sync (optional, every kind off until you switch it on in Settings > Privacy):**
  workouts and check-in text, sessions, notes, gyms with their location, day marks, food diary,
  machines and equipment, your own exercises. Check-in photos, voice and video are never sent
  readable.
- **Feedback:** messages and voice notes you send on purpose from the Feedback page.
- **Problem reports:** when the app hits an error it keeps a short report on the phone
  (the error text with personal details removed, the app and Android version, the phone model,
  the last screens you visited). It is sent to your server **only with your consent**: the
  default is "Ask each time"; you can choose Off or Always in Settings.
- **Food name check answers:** your answers in Food > Check names, sent when you tap "Send my
  corrections" (or automatically if you switch that on).
- **Product sharing and label corrections (optional, off by default):** barcode, nutrition
  values, ingredients and label photos of packaged products, and what the label reader read
  versus what you corrected. Product data only, never your diary or who you are.

Connection: on your home Wi-Fi the app talks to the server over plain HTTP (inside your own
network); on an "Anywhere" address it uses HTTPS. The encrypted backup is protected either way.

**Delete server data:** Settings > Privacy > "Delete my synced data from the server" removes your
synced workouts, sessions, notes, locations, machines, exercises, day marks, food entries and
check-in files from that server.

**Delete your account:** Settings > Privacy and backup > "Delete my account" (asks for your
password and the word DELETE) deletes, at once and for good, your account on that server and
everything tied to it: username and password, every phone signed in to it, synced data, feedback
and voice notes, the encrypted backup and its PIN recovery, problem reports from your phones and
your food name answers, also inside the server's own database backup copies. Then the app erases
itself on your phone. Products and label photos you shared stay, because they are stored without
your name. See also section 6.

## 4. Outside services (only when you use the feature)

- **Open Food Facts** (world.openfoodfacts.org): when you scan a packaged food, only the
  **barcode** is sent (plus a contact email only if you typed one in Settings). Their privacy
  policy applies to that request.
- **Travel time (optional, off by default):** if you pick Mapbox, TomTom or Google in Reminders
  and enter **your own** API key, your current position and your gym's position are sent to that
  one provider, at most 3 times a day plus when you tap Test. With "Fixed minutes" nothing is
  sent.
- **Maps link:** "Open in Maps" hands a gym's position to your maps app.

## 5. What we do not do

No advertising, no ad ids, no analytics or crash SDK of our own, no selling or renting of data,
no data brokers, no access to your contacts, photos library, calls or messages.

## 6. Your choices and deletion

- Use the app with "Use without a server": nothing leaves the phone except the outside services
  in section 4 when you use them.
- Turn any sync switch off at any time (Settings > Privacy).
- Delete server data or your whole account in the app (section 3), or ask the server's operator.
- With "Use without a server" there is no account: Settings > Privacy and backup > "Delete all
  data on this phone" erases everything (the same as uninstalling or clearing the app's data).
- Account deletion without the app: see [ACCOUNT DELETION PAGE URL].

## 7. Children

Gym Buddy is not directed at children under 13 and does not knowingly collect their data.

## 8. Changes

We will update this page and its date when the app's data use changes.

## 9. Contact

[CONTACT EMAIL]
