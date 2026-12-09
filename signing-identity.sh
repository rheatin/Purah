#!/usr/bin/env bash
# ==============================================================================
# signing-identity.sh - Which codesign identity build.sh and release.sh use
# ==============================================================================
#
# macOS keys every TCC grant (calendar, reminders, microphone) to the app's
# signature. An ad-hoc signature carries no certificate, so the designated
# requirement falls back to the cdhash — a hash of the binary that changes on
# every build. The result is that each update looks like a new app and the
# user is asked to grant access again. One stable certificate fixes that.
#
# Resolution order: APPLE_SIGNING_IDENTITY, PURAH_SIGN_IDENTITY, then the only
# valid codesigning identity on the machine. More than one identity means the
# choice belongs to the machine's owner, so we do not guess.
purah_resolve_signing_identity() {
    if [ -n "${APPLE_SIGNING_IDENTITY:-}" ]; then
        printf '%s' "$APPLE_SIGNING_IDENTITY"
        return
    fi
    if [ -n "${PURAH_SIGN_IDENTITY:-}" ]; then
        printf '%s' "$PURAH_SIGN_IDENTITY"
        return
    fi

    local identities
    identities="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/"/ {print $2}')"
    if [ "$(printf '%s\n' "$identities" | grep -c .)" -eq 1 ]; then
        printf '%s' "$identities"
    fi
}

# Notarization requires Apple's RFC 3161 timestamp server (`--timestamp`).
# Local and self-signed builds carry no notarization ticket, so
# `--timestamp=none` avoids failing offline or waiting on timestamp.apple.com.
purah_codesign_timestamp_arg() {
    if [ -n "${PURAH_NOTARY_PROFILE:-}" ]; then
        printf '%s' "--timestamp"
    else
        printf '%s' "--timestamp=none"
    fi
}

# ==============================================================================
# Pinned identity - the one certificate every release must use
# ==============================================================================
#
# TCC keys grants to the designated requirement. Ad-hoc builds fall back to the
# cdhash, so each rebuild is a different app and re-prompts. A certificate
# makes the requirement stable, but only if *every* release uses the same one:
# a single release signed elsewhere silently resets everyone's permissions.
#
# The fingerprint lives in `SigningIdentity.lock` at the repo root. These two
# helpers are the only readers, so `build.sh` and `release.sh` cannot drift.

purah_pinned_signing_fingerprint() {
    local repo_root="${1:-.}"
    local lock="$repo_root/SigningIdentity.lock"
    [ -f "$lock" ] || return 0
    awk -F= '/^PURAH_SIGNING_FINGERPRINT=/{gsub(/[" ]/, "", $2); print $2}' "$lock" \
        | tr 'A-F' 'a-f' \
        | head -n 1
}

# SHA-1 of the DER leaf certificate behind `identity`. Empty when the identity
# has no certificate (ad-hoc `-`) or cannot be found.
#
# `security find-identity` already prints this digest, and it is the same value
# `codesign -d --extract-certificates` yields, so the build gate and the
# installer agree on what "the same certificate" means. Reading it from the
# identity listing also avoids `find-certificate` matching an expired duplicate
# with the same common name.
purah_signing_identity_fingerprint() {
    local identity="${1:-}"
    [ -n "$identity" ] && [ "$identity" != "-" ] || return 0

    local from_listing
    from_listing="$(security find-identity -v -p codesigning 2>/dev/null \
        | awk -v name="$identity" -F'"' '$2 == name {print $1; exit}' \
        | awk '{print $NF}' \
        | tr 'A-F' 'a-f')"
    if [ -n "$from_listing" ]; then
        printf '%s' "$from_listing"
        return 0
    fi

    # An identity that exists but is not trusted yet is absent from the valid
    # listing; fall back to the certificate itself so the error names the real
    # mismatch instead of "no certificate".
    local pem
    pem="$(security find-certificate -c "$identity" -p 2>/dev/null)"
    [ -n "$pem" ] || return 0
    printf '%s\n' "$pem" \
        | /usr/bin/openssl x509 -outform der 2>/dev/null \
        | shasum -a 1 \
        | awk '{print $1}'
}

# Fails when the resolved identity is not the pinned one. `PURAH_ALLOW_IDENTITY_CHANGE=1`
# is the deliberate escape hatch for the one release that migrates the fleet.
purah_require_pinned_identity() {
    local repo_root="${1:-.}"
    local identity="${2:-}"
    local pinned actual

    pinned="$(purah_pinned_signing_fingerprint "$repo_root")"
    [ -n "$pinned" ] || return 0

    if [ "${PURAH_ALLOW_IDENTITY_CHANGE:-0}" = "1" ]; then
        return 0
    fi

    if [ -z "$identity" ] || [ "$identity" = "-" ]; then
        echo "Error: this repo pins its signing identity, but no certificate was resolved." >&2
        echo "       An ad-hoc build resets every user's Calendar/Reminders grants on update." >&2
        echo "       Provision it once: ./scripts/setup-local-signing.sh" >&2
        return 1
    fi

    actual="$(purah_signing_identity_fingerprint "$identity")"
    if [ "$actual" != "$pinned" ]; then
        echo "Error: signing identity '${identity}' is not the pinned certificate." >&2
        echo "       pinned: ${pinned}" >&2
        echo "       actual: ${actual:-<no certificate>}" >&2
        echo "       Signing with a different certificate resets every user's TCC grants." >&2
        echo "       Set PURAH_ALLOW_IDENTITY_CHANGE=1 only for a deliberate migration." >&2
        return 1
    fi
}

# SHA-1 of the leaf certificate a signed bundle actually carries.
#
# Read from the bundle rather than from the identity listing, because the bundle
# is what ships: this is the digest macOS binds every TCC grant to, and the
# value the in-app updater compares against `signingCertFingerprint` in
# `release-info.json` before it dares to replace the app. Empty for an ad-hoc
# bundle, which has no certificate at all.
purah_bundle_certificate_fingerprint() {
    local bundle="${1:-}"
    [ -n "$bundle" ] && [ -e "$bundle" ] || return 0

    # Absolute before anything changes directory: callers pass a repo-relative
    # path, and `cd` into the scratch dir would otherwise make it unresolvable.
    local bundle_path
    bundle_path="$(cd "$(dirname "$bundle")" 2>/dev/null && printf '%s/%s' "$PWD" "$(basename "$bundle")")" || return 0
    [ -e "$bundle_path" ] || return 0

    local workdir fingerprint=""
    workdir="$(mktemp -d)" || return 0
    # codesign writes `codesign0` into the working directory, so it runs there
    # rather than in the caller's.
    ( cd "$workdir" && /usr/bin/codesign -d --extract-certificates "$bundle_path" >/dev/null 2>&1 ) || true
    if [ -f "$workdir/codesign0" ]; then
        fingerprint="$(shasum -a 1 "$workdir/codesign0" | awk '{print $1}' | tr 'A-F' 'a-f')"
    fi
    rm -rf "$workdir"
    printf '%s' "$fingerprint"
}
