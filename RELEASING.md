# Releasing QuickScribe

A release is a GitHub release on `aaramos/quickscribe` with two files:

| File | Who uses it |
|---|---|
| `QuickScribe.dmg` | People installing for the first time, and anyone updating by hand |
| `QuickScribe.zip` | The in-app installer: the signed app, zipped with `ditto` |

Copies already installed find a release through GitHub's "latest release" API. They read
`tag_name` (the version, with or without a leading `v`), `html_url` (the release page)
and, from 2.1 on, the asset named exactly `QuickScribe.zip` with its `digest`. A release
without the zip is still announced, and installed by hand from its page.

## Why the signature matters

The in-app installer accepts a download only if the new app meets the running app's own
designated requirement. From 2.2 on, signed with an Apple Developer ID, that is:

```
identifier "local.quickscribe.native" and anchor apple generic and ... and certificate leaf[subject.OU] = "<the Apple developer team id>"
```

That is the same rule macOS uses to treat an update as the same app for Microphone,
Accessibility and the keychain. So:

- Every release must be signed with the **Developer ID Application** certificate of the
  same Apple developer team. `make_release.sh` picks it from the keychain, and refuses
  an ad-hoc build.
- Never change the bundle id or the team. A release signed with anything else is
  refused by every installed copy, which then sends people to the release page to update
  by hand.
- The rule names the team, not one certificate: a renewed Developer ID certificate from
  the same team still passes, so renewing it breaks nothing.
- The certificate's private key stays in the keychain. Back it up somewhere safe, offline
  (Keychain Access > My Certificates > export as .p12).

The SHA-256 digest that GitHub records for each uploaded file is checked too, but only as
a check on the transfer: the signature is what makes a download trusted.

The app and the disk image are notarised by Apple and stapled, so a first install opens
with the ordinary "downloaded from the internet" question and no Open Anyway step, even
on a Mac that is offline. Notarising needs the hardened runtime, which `build_app.sh`
turns on for a Developer ID build; the three entitlements it signs with (microphone,
Apple events, outgoing network) are what the app needs under it.

### Releases up to 2.1.1, and the change at 2.2

Releases up to 2.1.1 were signed with a self-made certificate, **QuickScribe Release**
(made by `app/make_signing_identity.sh`), and their rule names that one certificate:

```
identifier "local.quickscribe.native" and certificate leaf = H"<the QuickScribe Release certificate>"
```

A copy on 2.1.1 or earlier therefore refuses a Developer ID release and sends its user to
the release page. The first Developer ID release is a hand install for everyone, once,
and macOS asks them for Microphone and Accessibility again because the signer changed.
Say so at the top of that release's notes. Nothing can avoid this: an old copy trusts
only the old certificate. Keep the old certificate in the keychain anyway; it is still
what `rehearse_update.sh` signs with by default, and
`CODESIGN_IDENTITY="QuickScribe Release" ./make_release.sh` still builds the old way,
without notarising.

## Once per Mac

A release Mac needs two things in its login keychain. Both need a paid Apple Developer
membership.

1. The **Developer ID Application** certificate. In Xcode: Settings > Accounts > your
   Apple ID > Manage Certificates > **+** > Developer ID Application. Only the
   membership's Account Holder can make one. Check it is there:

   ```bash
   security find-identity -v -p codesigning | grep "Developer ID Application"
   ```

2. A login for Apple's notary service, saved under the name `quickscribe-notary`. Make an
   app-specific password at account.apple.com (Sign-In and Security), then run this and
   paste the password when asked. It goes into the keychain and nowhere else:

   ```bash
   xcrun notarytool store-credentials quickscribe-notary --apple-id <your Apple ID> --team-id <your team id>
   ```

   Another profile name works too: pass it as `NOTARY_PROFILE=<name> ./make_release.sh`.

## Steps

1. Set the new version in `app/Sources/QuickScribe/AppInfo.swift` (`version`), commit.
2. Run the tests:

   ```bash
   cd app && swift test
   ```

3. Rehearse the update on this Mac (optional for small changes, required after any change
   to the update code). It builds an old and a new copy as a separate app named
   "QuickScribe Rehearsal", serves the new one from a local feed, and waits for you to
   choose **Install version 9.0.1 and Relaunch** in its menu (the second QuickScribe icon):

   ```bash
   cd app && ./rehearse_update.sh
   ```

   It prints `PASS` when the installed copy is the new version, still validly signed, and
   running again. Then clean up:

   ```bash
   cd app && ./rehearse_update.sh --clean
   ```

4. Build and check the release files. This publishes nothing:

   ```bash
   cd app && ./make_release.sh
   ```

   It checks the notary login, builds and signs the app, has Apple notarise it and
   staples the answer, builds `build/QuickScribe.dmg` from that app, signs, notarises and
   staples the disk image, asks Gatekeeper for its verdict on both, then makes
   `build/QuickScribe.zip`, unpacks it the way the installer will, checks the signature
   against the designated requirement and the version against `AppInfo.swift`, and
   prints the publish commands. It needs the network, and Apple usually answers each of
   the two submissions within a few minutes. If Apple turns one down, the script stops
   and prints the command that shows Apple's reasons.

5. Write the release notes in `release-notes/<version>.md`, with the two SHA-256 lines
   from step 4. Do not rebuild after that: a rebuild changes the hashes.

6. Publish, only when you mean to. Every installed copy sees the release from its next
   check:

   ```bash
   git tag v2.1.0 && git push origin v2.1.0
   ```

   ```bash
   gh release create v2.1.0 app/build/QuickScribe.dmg app/build/QuickScribe.zip --title "QuickScribe 2.1.0" --notes-file release-notes/2.1.0.md
   ```

   Both files must be uploaded in the same release, and the zip's name must stay
   `QuickScribe.zip`.

7. Check it from a real copy: on a Mac running the previous version, open the menu and
   choose Install. To check the release answer without a copy:

   ```bash
   gh api repos/aaramos/quickscribe/releases/latest --jq '.tag_name, (.assets[] | .name + " " + .digest)'
   ```

## The first release with the installer

Copies on 2.0.2 or earlier only announce a release and link to its page. Their users
install the first release that has the installer by hand, from the disk image, once.
Say so in that release's notes. From then on updates are one click.

## Testing against a local feed

The app reads `QUICKSCRIBE_UPDATE_FEED` from its environment at launch. When set, it must
be an `http` or `https` address on `127.0.0.1` or `localhost`; the app then asks
`<address>/releases/latest` instead of GitHub, and accepts pages and downloads only under
that address. A value that is not local disables the check rather than falling back to
GitHub. The download must still meet the running app's designated requirement, so a test
feed cannot install anything a real release could not. `rehearse_update.sh` sets it with
`open --env`.
