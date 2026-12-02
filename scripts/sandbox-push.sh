#!/usr/bin/env bash
set -euo pipefail

# Apps Script Fleet — Sandbox Push
#
# Builds and pushes to YOUR personal sandbox project (.clasp-sandbox.json,
# created by ./scripts/init-sandbox.sh). Never touches the shared dev/prod
# projects and never reads .clasp-dev.json / .clasp-prod.json.
#
# Usage:
#   pnpm run sandbox        (wired in package.json)
#   ./scripts/sandbox-push.sh
#
# Optional guard:
#   FLEET_DEPLOY_ACCOUNT=<shared-deploy-account email>
#     When set, the push stops if clasp is authenticated as the shared deploy
#     account, so experimental code never runs with the shared identity.

die() {
  echo "Error: $*" >&2
  exit 1
}

lower() {
  tr '[:upper:]' '[:lower:]'
}

guard_not_shared_account() {
  [[ -n "${FLEET_DEPLOY_ACCOUNT:-}" ]] || return 0

  local info email
  if ! info=$(pnpm exec clasp show-authorized-user --json 2>/dev/null); then
    echo "Warning: could not determine the current clasp account; FLEET_DEPLOY_ACCOUNT guard skipped." >&2
    return 0
  fi
  email=$(printf '%s' "$info" | node -e "const d=JSON.parse(require('fs').readFileSync(0,'utf8'));process.stdout.write(String(d.email||''))")
  if [[ -z "$email" ]]; then
    echo "Warning: clasp did not report an account email; FLEET_DEPLOY_ACCOUNT guard skipped." >&2
    return 0
  fi
  if [[ "$(printf '%s' "$email" | lower)" == "$(printf '%s' "$FLEET_DEPLOY_ACCOUNT" | lower)" ]]; then
    die "clasp is authenticated as the shared deploy account (${email}).
Sandbox commands must use your PERSONAL account. Re-authenticate with:
  pnpm exec clasp login"
  fi
}

[[ -f .clasp-sandbox.json ]] || die ".clasp-sandbox.json not found. Create your sandbox first: ./scripts/init-sandbox.sh"

guard_not_shared_account

pnpm run check
pnpm run build
pnpm exec clasp -P .clasp-sandbox.json push -f
