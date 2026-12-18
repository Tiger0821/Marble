# Updates: plan (agreed 2026-12-16)

The user asked for 自動推送更新 (automatic push updates). Read as: **when a new version of Marble is
published, the installed app finds it, tells you, and updates itself.** Not: pushing commits to
GitHub by itself, or publishing releases by itself. Publishing stays a step you run and approve.

## Where updates come from

- GitHub Releases of github.com/Tiger0821/Marble: the latest release that isn't a draft or a
  pre-release (`api.github.com/repos/Tiger0821/Marble/releases/latest`). That's one small request
  with a plain `Marble/<version>` user agent. Nothing about you is sent.
- A release carries `Marble-<v>.zip` (the app), `Marble-<v>.zip.sig` (its signature) and the DMG
  for people installing by hand. The release text is the "What's New".
- v1.0, the only release so far, has no signature and no updater. So the first release with the
  updater has to be installed by hand, once. After that, every release reaches installed copies
  by itself.

## When it checks, and what you see

- 1 minute after launch, then once a day (also after the Mac wakes, if a day has passed). Never
  while a photo is being turned into a bust.
- Settings › About, under the version: "Up to date (checked 2 hours ago)", or "Version 1.10 is
  available" with **Install and Relaunch** and **What's New**. Below: a **Check for Updates…**
  button and an **Automatically update** switch (on by default).
- Automatically update **on**: Marble downloads and checks the update in the background and
  installs it when you're away (no keyboard or mouse for 10 minutes, or the screens asleep),
  never while Settings is open. Afterwards the menu bar menu says "Updated to 1.10 · What's New"
  for a few days.
- **Off**: Marble only tells you: a dot on the menu bar icon and "Update to 1.10…" at the top of
  its menu. Nothing installs until you click.
- "Check for Updates…" is also in the app menu, so it works while Settings is in front.

## How a download is checked before it replaces the app

1. Its size matches the release asset.
2. **Ed25519 signature** of the zip's exact bytes, checked against the public key in Marble's
   Info.plist (CryptoKit), before the zip is even opened. This is the same format as Sparkle's
   EdDSA signatures, so the key carries over if we ever switch to Sparkle.
3. Unzipped with `ditto` into a new folder on the same disk as the app. It must hold exactly one
   `Marble.app`.
4. The new app must have the same bundle id, a higher build number (no downgrades), a minimum
   macOS this Mac meets, and an intact code signature with that bundle id (Security framework,
   `SecStaticCodeCheckValidity`, strict). It need not be the same Apple team: the release is
   signed with the maintainer's certificate, which other people's copies don't share, so the
   Ed25519 signature (step 2) is what proves it's ours.

If any check fails, the download is thrown away, the app stays as it is, and About says why. It
tries again the next day.

The private signing key never goes in the repo. It lives in your login Keychain ("Marble update
signing key"), made once with `Marble --update-keygen`, which refuses to replace an existing key.
If it's lost, installed copies can't take updates until they're reinstalled by hand, so keep a
backup (Time Machine covers the Keychain).

## Gatekeeper and quarantine

- Releases are signed with your Apple Development certificate and aren't notarized (notarizing
  needs the paid Developer Program). A copy downloaded in a browser is quarantined, so the first
  time macOS blocks it and you allow it in System Settings › Privacy & Security › Open Anyway.
  That's the same as v1.0 today; the README will say so.
- Updates are downloaded by Marble itself (URLSession), which doesn't add the quarantine flag, so
  an updated copy opens with no prompt. After its checks pass, Marble also clears any quarantine
  flag from the new copy: its own checks have done Gatekeeper's job.
- A quarantined app opened straight from Downloads runs from a hidden read-only copy (App
  Translocation). Marble notices and says "Move Marble to Applications to get updates" instead of
  failing. The same for a folder it can't write to.
- The same certificate means the same code identity, so macOS keeps Marble's permissions
  (Automation for lyrics, audio for the beat) after an update. That's why package.sh will refuse
  to make a release signed ad hoc.

## Swapping and relaunching

1. Wait until no bust is being built.
2. Swap the new Marble.app in for the running one in one step (`FileManager.replaceItemAt`, an
   exchange on the same disk). The running copy carries on from the files it already has open.
   If the swap fails, the old app is untouched.
3. Open the new copy as a new instance (`NSWorkspace.openApplication`, not brought forward). As
   every Marble does when it starts, it quits the other copy; the old one also quits by itself 15 s
   later in case. (Built this way instead of the planned `/bin/sh` helper: a helper started by the
   app can be ended along with it, and Marble already quits other copies when it starts.) The
   static backup wallpaper covers the desktop for the moment in between. Settings, photos, Launch
   at Login and permissions all stay (same bundle id, path and certificate).
4. The new copy reads a note the old one left and shows "Updated to 1.10".

## Sparkle or our own?

**Recommendation: a small updater of our own** (about 500 lines), built on Sparkle's design.

- Marble never quits: it's the wallpaper. Sparkle's silent updates install when the app quits, so
  we'd have to override that anyway, and its update window is separate from the About tab.
- Marble is plain SwiftPM and shell scripts, with no third-party code. Sparkle ships as a
  prebuilt framework with helper apps and XPC services that build-app.sh would have to embed,
  link and sign piece by piece.
- What Sparkle's safety rests on is public Apple API: CryptoKit's Ed25519 and the Security
  framework's code-signature checks. We use Sparkle's signature format, so moving to Sparkle
  later keeps the same key.
- Every step can be run from the command line against a copy in a scratch folder, so testing
  never quits or relaunches your running Marble.

What we give up: Sparkle's admin-password prompt for apps in folders you can't write to (we show
a download link instead), delta updates (each update is the full ~50 MB zip), and Sparkle's
years of hardening against odd cases.

## What a release needs (`scripts/package.sh`)

- Refuses to package unless the app is signed with a certificate (not ad hoc) and Info.plist has
  the public key.
- Makes `dist/Marble-<v>.zip` (as now), `dist/Marble-<v>.zip.sig` (signed with the Keychain key,
  then checked against Info.plist's public key so a wrong key can't ship) and the DMG.
- Prints the `gh release create v<v> …` command for those three files. It never runs it:
  publishing is your step.

## Stages (a commit after each; `swift test` before each)

1. `UpdateCore` (Foundation and CryptoKit only, with tests): comparing versions ("1.10" is newer
   than "1.9") and builds, reading GitHub's release JSON, picking the zip and its `.sig` (not the
   DMG, not another version's file, nothing without a signature), the signature check.
2. The updater in the app: check, download, the checks above, swap, relaunch. Command-line tools:
   `Marble --update-check [--feed <url>]`, `--update-install [--feed <url>]` (never opens the new
   copy), `--update-keygen`, `--sign-update <zip>`, `--verify-update`, `--update-relaunch-test`.
3. Settings › About, the menu items, the daily schedule, installing while you're away.
4. package.sh, README, STATUS.
5. End to end, in a scratch folder: a copy of the app as "1.9" and a signed "1.9.1" behind a fake
   feed (`file://` links) with a throwaway key. The copy updates itself; a tampered zip, a wrong
   key, an ad hoc app and an older version are each refused. Relaunching is checked with a fake
   app under another bundle id, so your Marble is never quit. Plus one read-only check against the
   real GitHub (it sees v1.0 and says up to date).
6. Make the real signing key in your login Keychain and put its public half in Info.plist.

Not part of this: bumping the version, publishing a release, installing. Those stay with you and
the main session.
