#!/usr/bin/env bash
set -euo pipefail

# Apps Script Fleet — Personal Sandbox Init
#
# Creates a personal Apps Script project under YOUR OWN Google account and
# writes .clasp-sandbox.json (gitignored). For organizations running CI-only
# mode, this is the standard way to iterate locally without the shared deploy
# identity. It does NOT set CI/CD variables and does NOT bind a GCP project.
#
# Prerequisites:
#   - clasp authenticated with your PERSONAL account:
#       pnpm exec clasp login
#   - Node.js + pnpm installed
#
# Usage:
#   ./scripts/init-sandbox.sh [--title "Project Name"] [--type standalone|sheets|docs|slides|forms]
#
# Optional guard:
#   FLEET_DEPLOY_ACCOUNT=<shared-deploy-account email>
#     When set, this script refuses to run while clasp is authenticated as the
#     shared deploy account (prevents sandbox projects being created under the
#     shared identity).

TITLE=""
SCRIPT_TYPE="standalone"
VALID_TYPES="standalone sheets docs slides forms"

while [[ $# -gt 0 ]]; do
  case $1 in
    --title)
      TITLE="$2"
      shift 2
      ;;
    --type)
      SCRIPT_TYPE="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

die() {
  echo "Error: $*" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "$1 is required but not installed."
}

validate_type() {
  local type="$1"
  for valid in $VALID_TYPES; do
    [[ "$type" == "$valid" ]] && return 0
  done
  die "Invalid --type '${type}'. Must be one of: ${VALID_TYPES}"
}

json_value() {
  node -e "process.stdout.write(String(JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))[process.argv[2]]))" "$1" "$2"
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

echo "=== Apps Script Fleet — Personal Sandbox Init ==="
echo ""

require_cmd pnpm
require_cmd node
validate_type "$SCRIPT_TYPE"
[[ -f "$HOME/.clasprc.json" ]] || die "$HOME/.clasprc.json not found. Authenticate with your personal account: pnpm exec clasp login"
[[ -f .clasp-sandbox.json ]] && die ".clasp-sandbox.json already exists. Remove it first if you want to create a new sandbox project."

guard_not_shared_account

if [[ -z "$TITLE" ]]; then
  TITLE=$(basename "$(pwd)")
fi

echo "Title: ${TITLE} (sandbox)"
echo "Type: ${SCRIPT_TYPE}"
echo ""

echo "Creating personal Apps Script project..."
rm -f .clasp.json
pnpm exec clasp create --title "${TITLE} (sandbox)" --type "$SCRIPT_TYPE" --rootDir dist 2>&1

[[ -f .clasp.json ]] || die "clasp create failed — .clasp.json not generated."
mv .clasp.json .clasp-sandbox.json

SCRIPT_ID=$(json_value .clasp-sandbox.json scriptId)
echo "  Script ID: ${SCRIPT_ID}"

mkdir -p dist
cp appsscript.json dist/appsscript.json
echo "  Pushing initial manifest..."
pnpm exec clasp -P .clasp-sandbox.json push -f 2>&1

echo ""
echo "Done! Personal sandbox is ready (.clasp-sandbox.json, gitignored)."
echo ""
echo "  sandbox script: https://script.google.com/d/${SCRIPT_ID}/edit"
echo ""
echo "  Push your code:   pnpm run sandbox"
echo "  Open the editor:  pnpm exec clasp -P .clasp-sandbox.json open-script"
echo "  Run a function:   pnpm exec clasp -P .clasp-sandbox.json run <fn>"
echo "  Tail logs:        pnpm exec clasp -P .clasp-sandbox.json logs"
