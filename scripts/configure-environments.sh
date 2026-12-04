#!/usr/bin/env bash
set -euo pipefail

# Apps Script Fleet — Deployment Environment Protection
#
# Configures protection for the 'development' and 'production' deployment
# environments. Environment protection is a per-repo setting (org rulesets
# cannot apply it), so this script makes it repeatable: run it from init.sh
# at project creation, or standalone on an existing repo.
#
# Idempotent, and safe on configured environments: PUT replaces the
# environment's protection settings, so the script reads the current settings
# first and carries everything not overridden by an option into the PUT body.
# Without options it only ensures the two environments exist.
#
# Prerequisites:
#   - GitHub: gh CLI authenticated with repo admin rights
#   - GitLab: glab CLI authenticated (Premium+ for protected environments)
#
# Usage:
#   ./scripts/configure-environments.sh [options]
#
# Options:
#   --production-reviewers <team-slug|user>[,...]
#       Required reviewers for the production environment.
#   --development-reviewers <team-slug|user>[,...]
#       Required reviewers for the development environment.
#   --prevent-self-review
#       The user who triggered the deployment cannot approve it
#       (applies to environments that have reviewers).
#   --branch-policy
#       Restrict both environments' deployment branch policy to 'main' only.
#       Matches the fleet's cd.yml: workflow_run executes on the default
#       branch, so BOTH environments evaluate against 'main' (GitHub).
#
# Notes:
#   - Requires private/internal repos to be on a plan that supports protected
#     environments (GitHub Team/Enterprise, GitLab Premium). On GitLab,
#     unsupported plans produce a warning and the step is skipped.

PRODUCTION_REVIEWERS=""
DEVELOPMENT_REVIEWERS=""
PREVENT_SELF_REVIEW="false"
BRANCH_POLICY="false"

while [[ $# -gt 0 ]]; do
  case $1 in
    --production-reviewers)
      PRODUCTION_REVIEWERS="$2"
      shift 2
      ;;
    --development-reviewers)
      DEVELOPMENT_REVIEWERS="$2"
      shift 2
      ;;
    --prevent-self-review)
      PREVENT_SELF_REVIEW="true"
      shift
      ;;
    --branch-policy)
      BRANCH_POLICY="true"
      shift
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

extract_host() {
  local url="$1"
  if [[ "$url" == git@* ]]; then
    local without_prefix="${url#git@}"
    echo "${without_prefix%%:*}"
  else
    local without_scheme="${url#*://}"
    echo "${without_scheme%%/*}"
  fi
}

extract_path() {
  local url="$1"
  local path
  if [[ "$url" == git@* ]]; then
    path="${url#*:}"
  else
    local without_scheme="${url#*://}"
    path="${without_scheme#*/}"
  fi
  echo "${path%.git}"
}

REMOTE_URL=$(git remote get-url origin 2>/dev/null) || die "No git remote 'origin' found."
REMOTE_HOST=$(extract_host "$REMOTE_URL")

detect_platform() {
  local host="$REMOTE_HOST"
  if command -v gh >/dev/null 2>&1 && gh auth status --hostname "$host" >/dev/null 2>&1; then
    echo "github"
  elif command -v glab >/dev/null 2>&1 && glab auth status --hostname "$host" >/dev/null 2>&1; then
    echo "gitlab"
  else
    die "No authenticated CLI found for ${host}. Run 'gh auth login' or 'glab auth login --hostname ${host}'."
  fi
}

# ---------------------------------------------------------------------------
# GitHub
# ---------------------------------------------------------------------------

# Resolve a reviewer entry (org team slug, or username) to "Type:id".
gh_resolve_reviewer() {
  local owner="$1" entry="$2"
  local id
  if id=$(gh api "orgs/${owner}/teams/${entry}" --jq .id 2>/dev/null); then
    echo "Team:${id}"
  elif id=$(gh api "users/${entry}" --jq .id 2>/dev/null); then
    echo "User:${id}"
  else
    die "Could not resolve reviewer '${entry}' as team '${owner}/${entry}' or as a user."
  fi
}

# Read the environment's current settings; "{}" when it does not exist yet.
gh_current_environment() {
  local repo="$1" env="$2"
  local err current
  err=$(mktemp)
  if current=$(gh api "repos/${repo}/environments/${env}" 2>"$err"); then
    printf '%s' "$current"
  elif grep -q "HTTP 404" "$err"; then
    printf '{}'
  else
    die "could not read environment '${env}': $(cat "$err")"
  fi
}

# Merge the requested changes into the current settings: PUT replaces every
# field it does not receive, so unspecified fields must carry current values.
gh_env_body() {
  local current="$1" reviewers="$2" prevent="$3" branch_policy="$4"
  node -e "
    const [current, reviewers, prevent, branchPolicy] = process.argv.slice(1);
    const cur = JSON.parse(current);
    const body = {};
    const rr = (cur.protection_rules || []).find((r) => r.type === 'required_reviewers');
    if (rr) {
      body.reviewers = (rr.reviewers || []).map((r) => ({ type: r.type, id: r.reviewer.id }));
      if (rr.prevent_self_review) body.prevent_self_review = true;
    }
    const wt = (cur.protection_rules || []).find((r) => r.type === 'wait_timer');
    if (wt && wt.wait_timer) body.wait_timer = wt.wait_timer;
    if (cur.deployment_branch_policy) {
      body.deployment_branch_policy = {
        protected_branches: cur.deployment_branch_policy.protected_branches,
        custom_branch_policies: cur.deployment_branch_policy.custom_branch_policies,
      };
    }
    if (reviewers) {
      body.reviewers = reviewers.split(',').map((r) => {
        const [type, id] = r.split(':');
        return { type, id: Number(id) };
      });
    }
    if (prevent === 'true' && (body.reviewers || []).length) body.prevent_self_review = true;
    if (branchPolicy === 'true') {
      body.deployment_branch_policy = { protected_branches: false, custom_branch_policies: true };
    }
    process.stdout.write(JSON.stringify(body));
  " "$current" "$reviewers" "$prevent" "$branch_policy"
}

gh_configure_environment() {
  local repo="$1" env="$2" reviewers_csv="$3"
  local owner="${repo%%/*}"

  local resolved=""
  if [[ -n "$reviewers_csv" ]]; then
    local entry
    IFS=',' read -ra entries <<< "$reviewers_csv"
    for entry in "${entries[@]}"; do
      local r
      r=$(gh_resolve_reviewer "$owner" "$entry")
      resolved="${resolved:+${resolved},}${r}"
      echo "  ${env}: reviewer ${entry} -> ${r}"
    done
  fi

  local current
  current=$(gh_current_environment "$repo" "$env")

  if [[ -z "$resolved" && "$PREVENT_SELF_REVIEW" != "true" && "$BRANCH_POLICY" != "true" ]]; then
    if [[ "$current" == "{}" ]]; then
      gh api -X PUT "repos/${repo}/environments/${env}" --silent
      echo "  ${env}: environment created"
    else
      echo "  ${env}: exists — no options given, left unchanged"
    fi
    return 0
  fi

  local body
  body=$(gh_env_body "$current" "$resolved" "$PREVENT_SELF_REVIEW" "$BRANCH_POLICY")
  printf '%s' "$body" | gh api -X PUT "repos/${repo}/environments/${env}" --input - --silent
  echo "  ${env}: environment configured (unspecified settings preserved)"

  if [[ "$BRANCH_POLICY" == "true" ]]; then
    local existing
    existing=$(gh api "repos/${repo}/environments/${env}/deployment-branch-policies" \
      --jq '[.branch_policies[].name] | join(" ")' 2>/dev/null || echo "")
    if [[ " ${existing} " == *" main "* ]]; then
      echo "  ${env}: branch policy 'main' already present"
    else
      gh api -X POST "repos/${repo}/environments/${env}/deployment-branch-policies" \
        -f name=main --silent
      echo "  ${env}: deployments restricted to 'main'"
    fi
  fi
}

setup_github() {
  require_cmd gh
  require_cmd node
  local repo
  repo=$(gh repo view --json nameWithOwner -q '.nameWithOwner')

  echo "Configuring GitHub environments for ${repo}..."
  gh_configure_environment "$repo" "development" "$DEVELOPMENT_REVIEWERS"
  gh_configure_environment "$repo" "production" "$PRODUCTION_REVIEWERS"
}

# ---------------------------------------------------------------------------
# GitLab
# ---------------------------------------------------------------------------

gl_encoded_path() {
  local path
  path=$(extract_path "$REMOTE_URL")
  echo "${path//\//%2F}"
}

gl_resolve_user_id() {
  local username="$1"
  local id
  id=$(glab api "users?username=${username}" --hostname "$REMOTE_HOST" 2>/dev/null \
    | node -e "
      const chunks=[]; process.stdin.on('data',c=>chunks.push(c)).on('end',()=>{
        try {
          const users=JSON.parse(Buffer.concat(chunks).toString());
          process.stdout.write(users.length ? String(users[0].id) : '');
        } catch { process.stdout.write(''); }
      });
    ")
  [[ -n "$id" ]] || die "Could not resolve GitLab user '${username}'."
  echo "$id"
}

gl_protect_environment() {
  local encoded_path="$1" env="$2" reviewers_csv="$3"
  [[ -n "$reviewers_csv" ]] || return 0

  local args=(--hostname "$REMOTE_HOST" --method POST
    --raw-field "name=${env}"
    --raw-field "deploy_access_levels[][access_level]=40"
    --raw-field "required_approval_count=1")
  local entry
  IFS=',' read -ra entries <<< "$reviewers_csv"
  for entry in "${entries[@]}"; do
    local uid
    uid=$(gl_resolve_user_id "$entry")
    args+=(--raw-field "approval_rules[][user_id]=${uid}")
    echo "  ${env}: approver ${entry} -> user ${uid}"
  done

  if glab api "projects/${encoded_path}/protected_environments" "${args[@]}" >/dev/null 2>&1; then
    echo "  ${env}: protected environment configured"
  else
    echo "  Warning: could not configure protected environment '${env}'." >&2
    echo "  Protected environments with approval rules require GitLab Premium;" >&2
    echo "  if it already exists, update it in Settings > CI/CD > Protected environments." >&2
  fi
}

setup_gitlab() {
  require_cmd glab
  require_cmd node
  local encoded_path
  encoded_path=$(gl_encoded_path)

  echo "Configuring GitLab protected environments..."
  if [[ "$PREVENT_SELF_REVIEW" == "true" ]]; then
    echo "  Warning: --prevent-self-review has no GitLab equivalent for deployment approvals; skipping." >&2
  fi
  if [[ "$BRANCH_POLICY" == "true" ]]; then
    echo "  Note: --branch-policy is GitHub-only. On GitLab, restrict deployments via protected branches (dev/main)." >&2
  fi
  gl_protect_environment "$encoded_path" "development" "$DEVELOPMENT_REVIEWERS"
  gl_protect_environment "$encoded_path" "production" "$PRODUCTION_REVIEWERS"
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

PLATFORM=$(detect_platform)
echo "Platform: ${PLATFORM}"

if [[ "$PLATFORM" == "github" ]]; then
  setup_github
else
  setup_gitlab
fi

echo "Done."
