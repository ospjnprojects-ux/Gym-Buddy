# Signing the Google Play build

Plain summary: Google Play needs the app bundle (.aab) signed with an **upload key**. That key is a
file plus two passwords. It must never go into git. The team gets it from the owner through a
secure channel.

## 1. What exists today (checked 2026-12-02)

| Thing | Fact |
|---|---|
| Sideload APK (the one the owner's server hands out, and the one on the owner's phone) | Signed with the **Android debug key** of the building laptop (`%USERPROFILE%\.android\debug.keystore`, certificate `CN=Android Debug, O=Android, C=US`, SHA-256 `5B:5D:D6:9F:1C:EE:CB:65:B8:03:0A:81:15:3D:84:CD:3B:B9:24:C2:ED:34:09:A4:34:04:F3:9C:C4:4C:2C:BA`). `scripts\publish-apk.ps1` does no signing of its own; Gradle signs the release with the debug key. |
| Release keystore before today | None. |
| New upload key (made 2026-12-02 for Google Play) | `%USERPROFILE%\GymBuddy-secrets\gymbuddy-upload.jks` (PKCS12, RSA 4096, alias `upload`, valid until 2056). Its passwords are in `%USERPROFILE%\GymBuddy-secrets\key.properties`. Certificate `CN=Gym Buddy upload key`, SHA-256 `4E:DE:EA:FF:DD:C9:17:60:CA:7B:17:01:A3:EA:FD:26:E8:4B:00:B7:0F:C8:AF:D8:A8:EF:71:47:EF:98:34:C8`. Both files are outside the repo. |

**Owner: back up the folder `%USERPROFILE%\GymBuddy-secrets\` now** (for example to a USB stick
you keep at home and to a password manager). If it is lost, Google can reset the upload key
(Play Console > Test and release > App integrity > "Request upload key reset"), but that takes
days. Never email it in plain form, never put it in git, a chat, or a shared drive link that is
open to anyone.

## 2. How the build reads the key

`app/android/app/build.gradle.kts` reads a `key.properties` file:

```
storeFile=<path to the .jks; absolute, or relative to the folder of key.properties>
storePassword=<store password>
keyAlias=upload
keyPassword=<key password>
```

Where it looks, in this order:
1. the file named by the environment variable `GYMBUDDY_KEY_PROPERTIES` (recommended: keeps the
   secrets outside the repo folder), else
2. `app/android/key.properties` (ignored by git: `app/android/.gitignore` lists `key.properties`,
   `*.jks`, `*.keystore`).

Only the **play** flavor uses it. The **sideload** APK keeps the debug key exactly as before, so
the owner's phone keeps updating from the server. A play release without the key stops with the
message "Play release needs the upload key ..." (on purpose: Google Play refuses debug-signed
bundles).

## 3. The two options

### Option A: keep the phone's existing key as the Play app signing key (NOT possible here)

The usual way to let an already installed phone keep updating is to give Google the existing key
through Play App Signing ("Use a key from another repository" / PEPK tool export). Here that key is
the **Android debug key**:
- Google Play rejects anything signed with a debug certificate (`CN=Android Debug`).
- The debug key's password is the public default ("android"), so it is not a safe app-signing
  key anyway, and it exists only on this one laptop.

For completeness, the steps would have been: Play Console > your app > Test and release > App
integrity > App signing > "Use a different key" > "Export and upload a key from Java keystore" >
download `pepk.jar` and Google's encryption public key > run
`java -jar pepk.jar --keystore=<keystore> --alias=<alias> --output=encrypted_key.zip --include-cert --rsa-aes-encryption --encryption-key-path=<google key file>` > upload the zip. **Do not do
this with the debug key.**

### Option B (recommended, and what is set up): Play App Signing + the new upload key

1. In Play Console, when you create the first release, keep the default **"Use Google-generated
   key"** (Play App Signing). Google keeps the real app signing key.
2. The team signs every .aab with the **upload key** (`gymbuddy-upload.jks`). The first upload
   registers it as the upload key.
3. Consequence for phones that already have the sideload APK (the owner's phone): the Play
   version is signed by Google's key, the sideload one by the debug key. Android will not update
   one with the other. To move a phone to the Play version:
   - make sure the data is safe first (Settings > Privacy and backup: encrypted backup up to
     date, or sync on), then
   - uninstall the sideload app, install from Google Play, log in, restore.
   A phone can also simply stay on the sideload APK; both keep working.

## 4. What the owner hands to the team (secure channel only)

Hand over **two things, separately**:
1. the file `%USERPROFILE%\GymBuddy-secrets\gymbuddy-upload.jks`
2. the passwords (they are inside `%USERPROFILE%\GymBuddy-secrets\key.properties`).

Good channels: a password manager share (for example 1Password or Bitwarden Send), or in person
on a USB stick. Send the file and the passwords by **different**
channels. Never by git, never by plain email together.

The team member then creates their own `key.properties` (outside the repo, then sets
`GYMBUDDY_KEY_PROPERTIES` to it), as in RELEASE_CHECKLIST.md step 2.

## 5. Check a signed bundle

```
& "C:\Program Files\Android\openjdk\jdk-21.0.8\bin\jarsigner.exe" -verify -verbose -certs app\build\app\outputs\bundle\playRelease\app-play-release.aab | Select-String "X.509|jar verified"
```
It must show `X.509, CN=Gym Buddy upload key` and `jar verified`, never `CN=Android Debug`.
(Use the `jarsigner.exe` of any JDK 17+.) Checked this way on 2026-12-02.
