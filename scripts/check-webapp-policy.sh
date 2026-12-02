#!/usr/bin/env bash
set -euo pipefail

# Apps Script Fleet — Web App Access Policy Gate
#
# Checks appsscript.json's webapp.access / webapp.executeAs against an
# organization-level policy. Opt-in: exits 0 immediately unless
# WEBAPP_ACCESS_POLICY is set.
#
# The authoritative gate is the CD pipeline (cd.yml runs a reviewed definition
# from the default branch). The same check on PRs is advisory only — a PR can
# edit its own CI definition.
#
# Usage:
#   ./scripts/check-webapp-policy.sh [--manifest appsscript.json] [--normalize]
#
# --normalize (CD use): on pass, rewrite the manifest as the exact JSON object
# this check parsed, so the uploader cannot see different values via duplicate
# keys (parser differential between JSON.parse and the Apps Script API).
#
# Environment:
#   WEBAPP_ACCESS_POLICY
#     Max allowed access for repos without an exception
#     (MYSELF | DOMAIN | ANYONE | ANYONE_ANONYMOUS).
#     Set as an org/group variable. Unset or empty → this script does nothing.
#   WEBAPP_ACCESS_ALLOW_RESOLVED
#     Per-repo exception, resolved by the CI pipeline from a source only org
#     admins can edit (GitHub: custom property `webapp-access-allow`;
#     GitLab: group-level allowlist). Replaces the limit for this repo.
#     Repo-level variables are NOT a valid source (self-attestation).
#   WEBAPP_EXECUTE_AS_POLICY
#     "fail" escalates the executeAs warning (USER_DEPLOYING + wider than
#     DOMAIN) to an error.
#   WEBAPP_POLICY_HELP_URL
#     Optional URL shown on violation (who to ask for an exception).

MANIFEST="appsscript.json"
NORMALIZE=0

while [[ $# -gt 0 ]]; do
  case $1 in
    --manifest)
      MANIFEST="$2"
      shift 2
      ;;
    --normalize)
      NORMALIZE=1
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

die() {
  echo "webapp-policy: ERROR: $*" >&2
  if [[ -n "${WEBAPP_POLICY_HELP_URL:-}" ]]; then
    echo "webapp-policy: exception process: ${WEBAPP_POLICY_HELP_URL}" >&2
  fi
  exit 1
}

# Access levels ordered from narrowest to widest.
rank() {
  case "$1" in
    MYSELF) echo 0 ;;
    DOMAIN) echo 1 ;;
    ANYONE) echo 2 ;;
    ANYONE_ANONYMOUS) echo 3 ;;
    *) echo -1 ;;
  esac
}

POLICY="${WEBAPP_ACCESS_POLICY:-}"
if [[ -z "$POLICY" ]]; then
  echo "webapp-policy: WEBAPP_ACCESS_POLICY not set — skipping (opt-in)."
  exit 0
fi
[[ "$(rank "$POLICY")" -ge 0 ]] || die "invalid WEBAPP_ACCESS_POLICY '${POLICY}'. Must be MYSELF, DOMAIN, ANYONE or ANYONE_ANONYMOUS."

command -v node >/dev/null 2>&1 || die "node is required but not installed."
[[ -f "$MANIFEST" ]] || die "manifest '${MANIFEST}' not found."

normalize_manifest() {
  [[ "$NORMALIZE" -eq 1 ]] || return 0
  node -e "
    const fs = require('fs');
    const m = JSON.parse(fs.readFileSync(process.argv[1], 'utf8'));
    fs.writeFileSync(process.argv[1], JSON.stringify(m, null, 2) + '\n');
  " "$MANIFEST" || die "failed to normalize ${MANIFEST}."
  echo "webapp-policy: normalized ${MANIFEST} to the parsed object."
}

webapp_field() {
  node -e "
    const m = JSON.parse(require('fs').readFileSync(process.argv[1], 'utf8'));
    const v = m.webapp === undefined ? '__NO_WEBAPP__' : m.webapp[process.argv[2]];
    process.stdout.write(v === undefined ? '' : String(v));
  " "$MANIFEST" "$1"
}

ACCESS=$(webapp_field access) || die "failed to parse ${MANIFEST}."
if [[ "$ACCESS" == "__NO_WEBAPP__" ]]; then
  normalize_manifest
  echo "webapp-policy: no webapp section in ${MANIFEST} — nothing to check."
  exit 0
fi
# Apps Script defaults when the field is omitted.
[[ -n "$ACCESS" ]] || ACCESS="MYSELF"
[[ "$(rank "$ACCESS")" -ge 0 ]] || die "unknown webapp.access '${ACCESS}' in ${MANIFEST}."

EXECUTE_AS=$(webapp_field executeAs)
[[ -n "$EXECUTE_AS" ]] || EXECUTE_AS="USER_DEPLOYING"

ALLOW="${WEBAPP_ACCESS_ALLOW_RESOLVED:-}"
LIMIT="$POLICY"
LIMIT_SOURCE="policy"
if [[ -n "$ALLOW" ]]; then
  [[ "$(rank "$ALLOW")" -ge 0 ]] || die "invalid WEBAPP_ACCESS_ALLOW_RESOLVED '${ALLOW}'. Must be MYSELF, DOMAIN, ANYONE or ANYONE_ANONYMOUS."
  LIMIT="$ALLOW"
  LIMIT_SOURCE="allow"
fi

echo "webapp-policy: access=${ACCESS} executeAs=${EXECUTE_AS} limit=${LIMIT} (source=${LIMIT_SOURCE}, policy=${POLICY}, allow=${ALLOW:-unset})"

if [[ "$(rank "$ACCESS")" -gt "$(rank "$LIMIT")" ]]; then
  die "webapp.access '${ACCESS}' exceeds the allowed maximum '${LIMIT}'. Narrow webapp.access in ${MANIFEST}, or have an org admin register an exception."
fi

if [[ "$EXECUTE_AS" == "USER_DEPLOYING" && "$(rank "$ACCESS")" -gt "$(rank DOMAIN)" ]]; then
  MSG="webapp.executeAs is USER_DEPLOYING while access is '${ACCESS}' — the app runs with the deploy identity's full permissions for external users. Prefer executeAs USER_ACCESSING."
  if [[ "${WEBAPP_EXECUTE_AS_POLICY:-}" == "fail" ]]; then
    die "$MSG"
  fi
  echo "webapp-policy: WARNING: ${MSG}" >&2
fi

normalize_manifest
echo "webapp-policy: OK."
