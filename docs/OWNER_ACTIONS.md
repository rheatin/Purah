# Owner Actions

`README.md` is for people installing Purah. This file is for the person
shipping it: things only you can do, decisions that are waiting on you, and
known gaps. Product-level gaps live in [`ROADMAP.md`](ROADMAP.md).

Last reviewed: 2026-12-06 (v0.10.0)

---

## 1. Homebrew tap (self-hosted) — published

**Decision (2026-10-30): self-hosted tap, no Apple Developer Program.** Purah
is not notarized, so the official `homebrew/cask` tap will not carry it —
Homebrew quarantines cask downloads on purpose and removes casks that fail
Gatekeeper. A personal tap is not audited that way, so it can.

Live at [`github.com/rheatin/homebrew-tap`](https://github.com/rheatin/homebrew-tap),
installed with:

```bash
brew install --cask rheatin/tap/purah
```

The three parts are `user/tap/cask` — Homebrew's fully qualified form, which
also taps the repo on the way in, so it is the single command to publish.
Homebrew 5 asks users to trust a third-party tap first (`brew trust rheatin/tap`),
and answers that with an error rather than a prompt, so both READMEs document
that step upfront.

**Every release:** nothing to do by hand. `release.sh` publishes `dist/purah.rb`
(written with the version and ZIP checksum filled in) as a release asset and
then dispatches `purah-release` to the tap, whose workflow copies that asset into
`Casks/purah.rb` and commits it. The generated file is the only place those two
values are written — never hand-edit the tap copy.

The dispatch is what makes it immediate; the workflow also runs on
`workflow_dispatch`, so a missed notification is one click away. It needs no
secret: the default token reads the public release and pushes to its own repo.
Verified end to end on 2026-10-30 (v0.7.8): a rolled-back cask was restored by
the bot within a minute.

The step does not trust the dispatch's exit code. It reads `Casks/purah.rb` back
for up to thirty seconds until its version line names the release, and if that
never happens it writes the file through the contents API itself (the current
file's `sha`, the base64 of `dist/purah.rb`). A flaky endpoint or a paused
workflow therefore leaves the tap correct instead of silently one release
behind — the failure that motivated the check was `brew` still installing the
previous version while the release page showed the new one. Only when both
paths fail does the script print a red warning, and the release is already
public by then.

Homebrew 5 rejected three stanzas the first time the cask was installed, so the
template now uses the current forms and should not drift back:
`depends_on macos: :sonoma` (not `">= :sonoma"`), no `verified:` on `url`, and
`postflight_steps do run … end` (not `postflight do system_command … end`). Paths
inside that block are `{{appdir}}` template tokens, not Ruby `appdir` — the Ruby
constant does not exist in the steps DSL and fails at cask load.

**What the cask does to Gatekeeper, and why.** Its `postflight` removes
`com.apple.quarantine` from the installed app. Homebrew applies that flag
deliberately so Gatekeeper can judge a download — but a self-signed build has
no notarization for Gatekeeper to accept, so the verdict would always be
"cannot be opened". Clearing it leaves the app in the same state as one built
locally. The DMG path from the Releases page still goes through Gatekeeper
normally. The `postflight` block stays in place as long as releases ship with
the pinned self-signed certificate rather than Apple notarization.

---

## 2. Code signing — pinned self-signed certificate (Apple Silicon only, no Developer ID long-term)

**Decision: Apple Silicon only, pinned self-signed certificate long-term (no $99/year Apple Developer ID).**
Shipped releases target Apple Silicon (`arm64`) Macs on macOS 14.0+ and are
signed with the pinned self-signed `Purah Local` certificate whose SHA-1
fingerprint is locked in `SigningIdentity.lock`.

This already buys full TCC stability: the self-signed `Purah Local` identity
gives a stable designated requirement that survives in-place updates, so
Calendar and Reminders grants are not re-prompted on every release. On a fresh
or migrated release Mac, provision or import the identity once with:

```bash
./scripts/setup-local-signing.sh
```

External contributors building from source do not hold the release certificate
in `SigningIdentity.lock`, so they should run:

```bash
# Optional: provision a personal local signing cert once to keep TCC grants across rebuilds
./scripts/setup-local-signing.sh
PURAH_ALLOW_IDENTITY_CHANGE=1 ./build.sh --configuration release
```

Optional notarization hooks (`APPLE_SIGNING_IDENTITY` / `PURAH_SIGN_IDENTITY`
and `PURAH_NOTARY_PROFILE`) remain supported in `signing-identity.sh` and
`release.sh`, but no Developer ID subscription is planned.

### The signing identity is pinned, and the scripts enforce it

`SigningIdentity.lock` holds the SHA-1 of the one certificate every artifact
must use (`Purah Local` today). `build.sh` and `release.sh` both call
`purah_require_pinned_identity` and exit when the resolved identity is ad-hoc or
a different certificate — including `release.sh` without `--publish`, because a
local DMG replaces an installed app just as surely as a published one.

Rules for a release machine:

- Import and retain the certificate named in `SigningIdentity.lock`. Never
  delete it from the login keychain; a release signed after its removal falls
  back to ad-hoc and resets every user's grants.
- Keep the private key exportable and backed up. Losing it means a fleet-wide
  identity change, which is the migration below.
- Never ship `--allow-unsigned` for a public release. It still has to clear the
  pinned gate; changing the identity needs `PURAH_ALLOW_IDENTITY_CHANGE=1`,
  which is a deliberate fleet migration and nothing else.
- The in-app installer independently compares the downloaded bundle's leaf
  certificate with the running build's and refuses the swap on a mismatch
  (`UpdateInstallScript` step 4b). It is the last line of defence for a user who
  updates outside the release pipeline.

### One-time migration for existing ad-hoc users

Builds up to and including v0.9.1 were ad-hoc signed, so their designated
requirement is the cdhash. The first certificate-signed release therefore looks
like a different app to macOS and Calendar/Reminders prompt **once** more. That
cannot be avoided from the app side — TCC will not transfer a grant between
designated requirements. After that first update, every later release uses the
same certificate and the prompts do not return.

---

## 3. Release runbook

```bash
./build.sh --configuration release      # build/Purah.app
PURAH_SIGN_IDENTITY="Developer ID Application: …" \
PURAH_NOTARY_PROFILE="purah-notary" \
  ./release.sh --publish                # bump, build, sign, notarize, publish
```

Both environment variables are optional. Without them the build is signed with
the local `Purah Local` identity (provisioned once via
`./scripts/setup-local-signing.sh`) and is not notarized.

`release.sh --publish` refuses to run unless the **pinned** signing identity
resolves (see §2), the tree is clean, the branch is `main`, and local `main`
contains `origin/main` — a release tagged from an unmerged branch ships assets
that do not match the commit its tag points at.

The DMG carries `Install Purah.command` and `Read Me.txt` from `packaging/`.
The script is what makes an unnotarized build openable: it copies the app into
Applications and clears the quarantine flag, and it says so in the file where
anyone can read it before running it.

Signing decides what the in-app updater can do:

| Build | Self-update | Why |
|---|---|---|
| Developer ID + notarized | Installs in place and relaunches | The download's Team ID and Gatekeeper verdict can both be checked |
| Developer ID only | Installs in place | The download is matched against the published SHA-256; the publisher is known, the app is not notarized |
| Self-signed (pinned certificate) | Installs in place; the installer also requires the same leaf certificate | The SHA-256 gates the download; the certificate match keeps TCC grants |
| Ad-hoc (legacy only) | Installs in place; the dialog says the publisher cannot be proven | There is no Team ID or certificate to compare, so the SHA-256 is the whole guarantee |

---

## 4. Purah-Market registry — live

Official themes and future community plugins are distributed through
[`github.com/rheatin/Purah-Market`](https://github.com/rheatin/Purah-Market).
Purah fetches `catalog.json` from `raw.githubusercontent.com` via
`ReleaseMirror.candidates(for:)` and verifies optional `sha256` digests before
importing downloaded `.purahtheme` files.

- Built into Purah: `liquid-native`, `sheikah-slate`, `daylight-paper`, `tactile-studio`.
- Official example theme in `Purah-Market`: `themes/obsidian-mono.purahtheme`.
- Before merging any catalog PR on `Purah-Market`, GitHub Actions runs
  `python3 scripts/validate_catalog.py` to enforce schema, 2 MB cap, HTTPS URLs,
  and exact SHA-256 parity.

---

## 5. Known gaps nobody outside can see

- **No crash reporting.** `LaunchHealthMarker` tells the next launch that the
  last one ended badly, and `DiagnosticLogger` writes a local log — but nothing
  comes back to you. Every bug report is someone's description.
- **No telemetry.** Deliberate. It also means the idle CPU and memory figures
  in `ROADMAP.md` are one machine's.
