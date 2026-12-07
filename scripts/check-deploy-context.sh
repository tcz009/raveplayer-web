#!/bin/sh
# Build the deploy payload from the committed tree only, then assert it is safe
# to ship.
#
#   scripts/check-deploy-context.sh              # preflight only (CI/test)
#   scripts/check-deploy-context.sh payload.tgz  # write the payload for deploy
#
# `git archive HEAD` is deliberate: the old `tar -C . .` shipped whatever was
# in the folder, including `.scratch/` (local evidence and device backups), the
# nested `east-london-live/` checkout with its private `.data/settings.json`,
# `node_modules/`, and macOS `._*` files.  It also carried the local file modes
# into the image, which is how a 600 source file once crash-looped the
# container.  An archive of HEAD has none of those properties: tracked files
# only, normalised modes, and a revision label that matches the content.
#
# Set ALLOW_DIRTY=1 only in tests; a real deploy must ship a committed tree.
set -eu
cd "$(dirname "$0")/.."

OUT="${1:-}"

if [ "${ALLOW_DIRTY:-0}" != "1" ]; then
  if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
    echo "refusing to deploy: the working tree is not clean" >&2
    git status --short >&2
    echo "commit or stash first: deploy ships HEAD, not the folder" >&2
    exit 1
  fi
fi

TMP="$(mktemp "${TMPDIR:-/tmp}/raveplayer-deploy.XXXXXX")"
trap 'rm -f "$TMP"' EXIT INT TERM
git archive --format=tar HEAD | gzip -9 > "$TMP"
LIST="$(tar tzf "$TMP")"
SIZE="$(wc -c < "$TMP" | tr -d ' ')"
COUNT="$(printf '%s\n' "$LIST" | wc -l | tr -d ' ')"

# Local-only or secret-bearing paths must never reach the build context.  This
# is belt-and-braces: `git archive` already excludes untracked files, so a hit
# here means something was committed that should not have been.
for pattern in \
  '(^|/)\.scratch(/|$)' \
  '(^|/)east-london-live(/|$)' \
  '(^|/)data(/|$)' \
  '(^|/)\.data(/|$)' \
  '(^|/)node_modules(/|$)' \
  '(^|/)\.venv(/|$)' \
  '(^|/)\.git(/|$)' \
  '(^|/)\.env($|\.)' \
  '(^|/)\._'
do
  if printf '%s\n' "$LIST" | grep -Eq "$pattern"; then
    echo "refusing to deploy: archive contains a local-only path matching $pattern" >&2
    printf '%s\n' "$LIST" | grep -E "$pattern" | head -10 >&2
    exit 1
  fi
done

# A short allow-list catches a truncated or wrongly-filtered archive before it
# reaches the NAS and fails the health check.
for required in \
  app.py \
  core/__init__.py \
  templates/index.html \
  static/app.js \
  static/app.css \
  requirements.txt \
  Dockerfile \
  VERSION \
  filters.json \
  feeds.json \
  soundcloud.json \
  resources/rave-catalog.json
do
  if ! printf '%s\n' "$LIST" | grep -qx "$required"; then
    echo "refusing to deploy: archive is missing $required" >&2
    exit 1
  fi
done

if [ -n "$OUT" ]; then
  mv "$TMP" "$OUT"
  chmod 600 "$OUT"
fi

printf 'deploy context OK: %s files, %s bytes (HEAD %s)\n' \
  "$COUNT" "$SIZE" "$(git rev-parse --short HEAD)"
