# Clasp Credentials via Secret Manager + Workload Identity Federation

[日本語](secret-manager.ja.md)

This is the single source of truth for the fleet's credential architecture. It
replaces the legacy "org secret + password manager" distribution of
`CLASPRC_JSON`.

## Architecture

**clasp authentication itself does not change.** clasp keeps using a
`~/.clasprc.json` produced by `clasp login` (a user OAuth refresh token) —
the Apps Script API does not support service accounts for script push/deploy,
so this cannot be replaced with GCP-native auth. What changes is where that
token is **stored** (Secret Manager) and how it is **delivered** (WIF for CI,
personal gcloud for developers).

Authentication is two-tier:

1. **Getting `.clasprc.json` out of Secret Manager** — WIF (CI) or personal
   gcloud (developers). This tier is where IAM gives you scoping, audit logs,
   and rotation.
2. **clasp deploying to Apps Script** — the fetched `.clasprc.json`, exactly as before.

Everything is centralized — **zero per-repo setup**:

| Resource | Count | Scope |
| --- | --- | --- |
| Secret `clasp-credentials` | 1 | Central GCP project; CI always reads `latest` |
| WIF pool `apps-script-fleet` | 1 | Providers `github` + `gitlab` under it |
| IAM binding | org/group-wide | `principalSet://…/attribute.repository_owner/<org>` (GitHub) / `attribute.namespace_path/<group>` (GitLab) |
| CI variables `GCP_WIF_PROVIDER`, `CLASPRC_SECRET` | org/group-level | Inherited by every repo |

Direct WIF is used — **no service-account impersonation**. Secret Manager
accepts federated tokens directly, so the pool's `principalSet://` gets
`roles/secretmanager.secretAccessor` with no intermediate service account, and
audit logs record `attribute.repository` / `project_path` per access.

### Dual-mode rule (both CI platforms)

- `GCP_WIF_PROVIDER` set → Secret Manager path. A fetch failure **fails the
  job** — there is no silent fallback to the legacy secret.
- `GCP_WIF_PROVIDER` unset → legacy `CLASPRC_JSON` (kept for air-gapped GitLab).
- Neither → explicit error.

## Deploy Identity Modes: CI-only vs Permissive

The fleet has exactly one security boundary: **who can read the shared token**
(IAM on `roles/secretmanager.secretAccessor`). Choose one of two modes
explicitly — both are first-class, supported configurations:

| | **CI-only (recommended)** | **Permissive** |
| --- | --- | --- |
| Who can read the secret | **GitHub**: only deploy-environment jobs executed from `cd.yml` on `main` (started via `workflow_run`). **GitLab**: only deploy-environment jobs on protected refs. | Every workflow in the org/group, plus the developer Google group. |
| Local deploy with the shared identity | Impossible. Develop against a personal sandbox: `./scripts/init-sandbox.sh` (see README). | `./scripts/fetch-clasp-credentials.sh`, then clasp as usual. |
| Review bypass | Deploys happen only through the reviewed `cd.yml` after a branch-protected merge. | A developer can deploy anything from their machine, bypassing CI and review. |
| Audit trail | "Who deployed what" = PR / pipeline history. Secret access logs contain only CI principals (per repo + per environment). | Secret Manager logs the fetch, but what the token does locally afterwards is invisible. |
| Emergency deploys | Also through CI (revert / roll-forward merge). | Possible locally. |
| Setup | Base setup (§1–7) **plus the four required controls below**. WIF is mandatory. | Base setup (§1–7) as written. |

Permissive is this template's historical default and remains supported — a
small team whose developers are all effectively admins may reasonably keep it.
Pick CI-only whenever "production deploys go through review" is meant to be a
**guarantee** rather than a convention.

### CI-only mode: required controls

All four are required — each closes a real bypass. (1) replaces the §3a/§3b
provider conditions and the §4 grants; (3) and (4) are organizational
prerequisites, not gcloud commands.

#### 1. Restrict the WIF provider to the reviewed CD workflow

GitHub. A `workflow_run`-started job always executes the `cd.yml` from the
default branch, so pinning `workflow_ref` to `main` means "the reviewed
definition"; the `environment` claim narrows it to the deploy jobs:

```bash
gcloud iam workload-identity-pools providers update-oidc github \
  --location=global --workload-identity-pool=apps-script-fleet \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.environment=assertion.environment" \
  --attribute-condition="assertion.repository_owner == '${ORG}' && assertion.event_name == 'workflow_run' && assertion.workflow_ref.endsWith('/.github/workflows/cd.yml@refs/heads/main') && assertion.environment in ['development', 'production']"
```

GitLab. There is no `workflow_run` equivalent; the reviewed-definition
guarantee comes from pinning `ref` to `dev` / `main`, from `ref_protected`
(protected refs only accept reviewed merges when combined with control 3) and
from the `environment` claim. The pin matters: a project Maintainer can mark
**any** branch protected, so `ref_protected` alone lets every Maintainer in
the group mint a token from a branch they protected themselves — protecting
`dev` / `main` at group level does not close that path:

```bash
gcloud iam workload-identity-pools providers update-oidc gitlab \
  --location=global --workload-identity-pool=apps-script-fleet \
  --attribute-mapping="google.subject=assertion.sub,attribute.project_path=assertion.project_path,attribute.namespace_path=assertion.namespace_path,attribute.environment=assertion.environment" \
  --attribute-condition="(assertion.namespace_path == '${GROUP}' || assertion.namespace_path.startsWith('${GROUP}/')) && assertion.ref_type == 'branch' && assertion.ref in ['dev', 'main'] && assertion.ref_protected == 'true' && assertion.environment in ['development', 'production']"
```

(The GitLab `ref` claim is the bare branch name — no `refs/heads/` prefix.)

Grant `secretAccessor` on the `environment` attribute instead of the org/group
attribute (replaces the §4 bindings — remove those if present):

```bash
POOL="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/apps-script-fleet"
for e in development production; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --role=roles/secretmanager.secretAccessor --condition=None \
    --member="principalSet://iam.googleapis.com/${POOL}/attribute.environment/${e}"
done
```

The attribute condition already filters every token the pool issues, so the
environment-scoped grant is defense in depth: a later provider
misconfiguration alone does not silently re-open org-wide access.

#### 2. Deployment branch policies on both environments

Without a branch policy, a workflow on **any** branch can claim
`environment: production` and mint an OIDC token carrying that claim.

- **GitHub**: `workflow_run`-started jobs are evaluated against the default
  branch, so allow **`main` as the only deployment branch for both**
  `development` and `production` (dev vs prod is distinguished inside `cd.yml`
  by `head_branch` and the environment name — current behaviour, unchanged).
- **GitLab**: protected environments, as usual.

On GitHub, `./scripts/configure-environments.sh --branch-policy` sets `main`
as the only deployment branch for both environments. On GitLab the flag is a
no-op; restrict deployments with protected branches (`dev`/`main`) and
protected environments — the script creates the latter when
`--development-reviewers` / `--production-reviewers` are passed (GitLab
Premium).

#### 3. Branch protection for `dev` and `main`, org-wide

The WIF provider trusts the whole org/group. Without org-wide protection, any
repo in it — fleet or not — could direct-push a `cd.yml` to its own `main`
and satisfy control 1. Enforce PR-required protection for `dev` and `main`
via **org-wide rulesets** (GitHub) / group-level protected branches (GitLab).
If org-wide rulesets are not feasible, narrow the provider trust to a
fleet-only org/group instead (`assertion.repository_owner == '<fleet-only-org>'`).

Note that `cd.yml` checks out the `head_branch` code, so what protects the
**deployed code** on dev is `dev`'s own branch protection.

#### 4. WIF is mandatory

The legacy `CLASPRC_JSON` org secret is readable by any workflow in any repo
of the org and cannot express any of the conditions above. CI-only mode
therefore requires the Secret Manager + WIF path. Keep the legacy path only
for air-gapped Permissive setups.

> **To be field-verified** (tracked in
> [h13/apps-script-fleet#212](https://github.com/h13/apps-script-fleet/issues/212)):
> the
> `workflow_ref` / `event_name` / `environment` claims of a
> `workflow_run`-started job and the deployment-branch-policy evaluation ref
> (`main`) match GitHub's documented behaviour but have not yet been confirmed
> against live tokens. Run the verification below before relying on the
> boundary.

### Verifying the CI-only boundary

**Must succeed** — the existing `cd.yml`, started via `workflow_run`:

1. Merge any change to `dev` → CI → the CD `development` job fetches the
   secret and deploys.
2. Merge `dev` into `main` → the CD `production` job fetches the secret and
   deploys.

**Must fail** — each of these must be rejected (STS 403 "rejected by the
attribute condition", or blocked before a token exists):

1. A workflow on a **feature branch** of a fleet repo calling
   `google-github-actions/auth` with the fleet provider (no `environment`).
2. The same workflow claiming `environment: development` / `production` —
   blocked by the deployment branch policy (control 2) before any token is
   issued.
3. An `on: push` workflow on a feature branch with `environment: production`
   — blocked by control 2, and by `event_name == 'workflow_run'` even if the
   policy were missing.
4. A **modified `cd.yml` on a feature branch** — `workflow_run` always
   executes the `main` definition, so the modification never runs in the
   privileged context; triggering the modified copy directly fails
   `event_name` / `workflow_ref`.
5. A workflow in a repo **outside the fleet** (same org) claiming a
   not-yet-created `production` environment (environments auto-create on
   first use). This is exactly the bypass control 3 closes: with org-wide
   PR-required rulesets the attacker cannot get a `cd.yml` onto `main`
   without review; without control 3, this case **succeeds** — treat that as
   a failed verification.

GitLab mirror: a job on an unprotected ref (any `environment`) must fail
`ref_protected`; a job on a protected ref without `environment:` must fail the
`environment` condition; and a job claiming `environment: production` on a
**protected branch other than `dev` / `main`** must fail the `ref` condition.

## One-Time Organization Setup

All commands run against the central GCP project (the same one used for Cloud
Logging / `clasp run`). Billing must be enabled.

```bash
PROJECT_ID=your-central-project        # alphanumeric project ID
ORG=your-github-org                    # GitHub organization
GROUP=your-gitlab-group                # GitLab top-level group
GITLAB_URL=https://gitlab.example.com  # or https://gitlab.com
gcloud config set project "$PROJECT_ID"
PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')

# 0. Enable APIs (cloudresourcemanager is used by the GitHub Action to
#    resolve the project — without it the secret fetch fails at run time)
gcloud services enable secretmanager.googleapis.com sts.googleapis.com \
  iam.googleapis.com cloudresourcemanager.googleapis.com
```

### 1. Create the secret

With the dedicated deploy Google account (e.g. `apps-script-deploy@yourcompany.com`):

First enable the **Apps Script API** for that account at
[script.google.com/home/usersettings](https://script.google.com/home/usersettings)
— it is a per-account setting, and `clasp create`/`push` fails with
`User has not enabled the Apps Script API` without it (propagation can take
a few minutes).

```bash
npx @google/clasp login            # writes ~/.clasprc.json

# VERIFY the account before storing it — this file defines the fleet-wide
# deploy identity, and a stale ~/.clasprc.json left over from earlier work
# is easy to store by accident:
node -e 'const rc=JSON.parse(require("fs").readFileSync(process.env.HOME+"/.clasprc.json","utf8"));const t=rc.tokens?.default??{client_id:rc.oauth2ClientSettings?.clientId,client_secret:rc.oauth2ClientSettings?.clientSecret,refresh_token:rc.token?.refresh_token};fetch("https://oauth2.googleapis.com/token",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:new URLSearchParams({client_id:t.client_id,client_secret:t.client_secret,refresh_token:t.refresh_token,grant_type:"refresh_token"})}).then(r=>r.json()).then(x=>fetch("https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)",{headers:{Authorization:"Bearer "+x.access_token}})).then(r=>r.json()).then(w=>console.log("deploy account:",w.user?.emailAddress))'

gcloud secrets create clasp-credentials --replication-policy=automatic
gcloud secrets versions add clasp-credentials --data-file="$HOME/.clasprc.json"
```

> If your organization enforces `constraints/gcp.resourceLocations`, the
> `automatic` (global) replication is rejected with `FAILED_PRECONDITION`.
> Pin the replica to an allowed region instead — resource name, access path,
> and IAM are unchanged:
>
> ```bash
> gcloud secrets create clasp-credentials \
>   --replication-policy=user-managed --locations=asia-northeast1
> ```

### 2. Create the WIF pool

```bash
gcloud iam workload-identity-pools create apps-script-fleet \
  --location=global --display-name="Apps Script Fleet CI"
```

### 3a. GitHub provider

The attribute condition is **required**: `token.actions.githubusercontent.com`
is a multi-tenant issuer shared by every GitHub org.

```bash
gcloud iam workload-identity-pools providers create-oidc github \
  --location=global --workload-identity-pool=apps-script-fleet \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner" \
  --attribute-condition="assertion.repository_owner == '${ORG}'"
```

> This org-only condition is the **Permissive-mode** form. In CI-only mode use
> the stricter condition from
> [CI-only mode: required controls](#ci-only-mode-required-controls) instead.

### 3b. GitLab provider

```bash
gcloud iam workload-identity-pools providers create-oidc gitlab \
  --location=global --workload-identity-pool=apps-script-fleet \
  --issuer-uri="${GITLAB_URL}" \
  --allowed-audiences="${GITLAB_URL}" \
  --attribute-mapping="google.subject=assertion.sub,attribute.project_path=assertion.project_path,attribute.namespace_path=assertion.namespace_path" \
  --attribute-condition="assertion.namespace_path == '${GROUP}' || assertion.namespace_path.startsWith('${GROUP}/')"
```

`--allowed-audiences` must equal the `aud` of the CI JWT, which the template
sets to `$CI_SERVER_URL` (scheme included, no trailing slash).

### 4. Grant CI access (org/group-wide — Permissive mode)

In CI-only mode, grant on the `environment` attribute instead — see
[CI-only mode: required controls](#ci-only-mode-required-controls).

Grant at the **project level**, not on the secret resource:

```bash
POOL="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/apps-script-fleet"

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --role=roles/secretmanager.secretAccessor --condition=None \
  --member="principalSet://iam.googleapis.com/${POOL}/attribute.repository_owner/${ORG}"

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --role=roles/secretmanager.secretAccessor --condition=None \
  --member="principalSet://iam.googleapis.com/${POOL}/attribute.namespace_path/${GROUP}"
```

> **Field note — why project level:** granting `secretAccessor` to the
> `principalSet://` on the secret alone (`gcloud secrets
> add-iam-policy-binding`) was observed to keep returning `PERMISSION_DENIED`
> for federated CI principals even 30+ minutes after binding, while the same
> member granted at project level became effective within minutes. The central
> project holds only fleet secrets, so the project-level grant does not widen
> access in practice — but if you later add unrelated secrets to this project,
> revisit this and re-test the secret-scoped grant.
>
> Also note: `principalSet://` IAM changes can take a few minutes to
> propagate. A `PERMISSION_DENIED` on the very first CI run right after this
> step usually just means "wait and retry".

### 5. Grant human access

**CI-only mode (recommended)**: do **not** grant the developer group. Grant
only the admins who run `init.sh` and rotations — individually, or via a small
admin group:

```bash
gcloud secrets add-iam-policy-binding clasp-credentials \
  --role=roles/secretmanager.secretAccessor \
  --member="user:fleet-admin@yourcompany.com"   # or group:apps-script-admins@…
```

**Permissive mode**: grant the developer group — every member can then deploy
locally with the shared identity:

```bash
gcloud secrets add-iam-policy-binding clasp-credentials \
  --role=roles/secretmanager.secretAccessor \
  --member="group:apps-script-developers@yourcompany.com"
```

### 6. Enable Data Access audit logs

**Off by default and billed** — required if you want per-access audit trails.
In [IAM → Audit Logs](https://console.cloud.google.com/iam-admin/audit), enable
**Data Read** for **Secret Manager API**, or scriptably (merges `DATA_READ`
into the project IAM policy without clobbering existing audit configs):

```bash
gcloud projects get-iam-policy "$PROJECT_ID" --format=json > /tmp/policy.json
python3 - <<'EOF'
import json
p = json.load(open("/tmp/policy.json"))
a = p.setdefault("auditConfigs", [])
e = next((x for x in a if x.get("service") == "secretmanager.googleapis.com"), None)
if e is None:
    a.append({"service": "secretmanager.googleapis.com", "auditLogConfigs": [{"logType": "DATA_READ"}]})
elif not any(c.get("logType") == "DATA_READ" for c in e.setdefault("auditLogConfigs", [])):
    e["auditLogConfigs"].append({"logType": "DATA_READ"})
json.dump(p, open("/tmp/policy.json", "w"), indent=2)
EOF
gcloud projects set-iam-policy "$PROJECT_ID" /tmp/policy.json
```

Afterwards every `AccessSecretVersion` appears in Cloud Logging with the
federated principal — including `attribute.repository` (GitHub) /
`project_path` (GitLab), so access is traceable per repo even with the
org-wide grant.

### 7. Set CI variables (org/group-level, same names on both platforms)

| Variable | Value |
| --- | --- |
| `GCP_WIF_PROVIDER` | `projects/<PROJECT_NUMBER>/locations/global/workloadIdentityPools/apps-script-fleet/providers/github` (GitHub) / `…/providers/gitlab` (GitLab) |
| `CLASPRC_SECRET` | `projects/<PROJECT_ID>/secrets/clasp-credentials` |

- **GitHub**: Organization → Settings → Actions → Variables (not secrets —
  these values are not sensitive), or via CLI — note the `admin:org` scope
  (`gh auth refresh -h github.com -s admin:org` first if you get a 403):

  ```bash
  gh variable set GCP_WIF_PROVIDER --org "$ORG" --visibility all \
    --body "projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/apps-script-fleet/providers/github"
  gh variable set CLASPRC_SECRET --org "$ORG" --visibility all \
    --body "projects/${PROJECT_ID}/secrets/clasp-credentials"
  ```

  If `GH_TOKEN` is exported in your environment it overrides the stored
  credential and blocks both `gh auth refresh` and the new scope — prefix
  the commands with `env -u GH_TOKEN` in that case.

  On a personal account (no org), set them as repository variables instead.
- **GitLab**: Group → Settings → CI/CD → Variables. Set them **unprotected**:
  protected variables are invisible on `dev` pipelines, which would silently
  drop dev deploys into legacy mode.

## Developer Access

Applies to **Permissive mode** (and to admins in CI-only mode). In CI-only
mode, developers never fetch the shared token — day-to-day development uses a
personal sandbox instead: `./scripts/init-sandbox.sh` (see README).

```bash
gcloud auth login          # personal account, once per machine
./scripts/fetch-clasp-credentials.sh
```

- `~/.clasprc.json` lives in `$HOME`, so one fetch covers **every repo on the
  machine**.
- The script is idempotent: if the file exists it does nothing without
  `--force` (use `--force` after a rotation).
- The GCP project is resolved from `--project` → `$CLASP_SECRET_PROJECT` →
  `projectId` in `.clasp-dev.json` / `.clasp.json`.
- Offboarding = remove the person from the Google group. After the next
  rotation their local copy stops working too.

## Rotation

Impossible under the legacy model; now routine:

1. `clasp login` again with the deploy account, then
   `gcloud secrets versions add clasp-credentials --data-file="$HOME/.clasprc.json"`.
   CI reads `latest`, so this takes effect immediately — zero repo-side work.
   Run the account-verification one-liner from §1 first — the same rotation
   flow is also how you *replace* the deploy account, and storing the wrong
   machine-local `~/.clasprc.json` silently changes the fleet's identity.
2. Verify with any repo's dev deploy.
3. `gcloud secrets versions disable <old>` → after a grace period
   `gcloud secrets versions destroy <old>`.
4. Developers re-fetch with `./scripts/fetch-clasp-credentials.sh --force`.

## Migrating an Existing Fleet off CLASPRC_JSON

1. Complete the one-time setup above, including the CI variables. Old `cd.yml`
   revisions ignore unknown variables, so setting them early is harmless.
2. Wait for template-sync PRs/MRs to deliver the new `cd.yml` + scripts (or
   sync manually).
3. Confirm a few repos deploy via WIF — check Audit Logs for
   `AccessSecretVersion` with a federated principal.
4. Delete the org secret / group variable `CLASPRC_JSON` and the password
   manager entry. The `secrets: inherit` exposure in `publish.yml` disappears
   with it.

## Hardening: Per-Repo Grants (Optional)

Instead of the org/group-wide `principalSet`, grant per repo (still at
project level — see the field note in §4):

```bash
# GitHub — one repo only
--member="principalSet://iam.googleapis.com/${POOL}/attribute.repository/${ORG}/critical-repo"
# GitLab — one project only
--member="principalSet://iam.googleapis.com/${POOL}/attribute.project_path/${GROUP}/critical-repo"
```

Trade-off: every new repo needs an explicit IAM grant. You can also pin GitHub
tokens to a deployment environment via
`sub = repo:ORG/REPO:environment:production` — but note this template deploys
from a `workflow_run` trigger, where `ref`-based conditions are unreliable;
prefer `repository` / `environment` claims.

## Scope Boundary (Known Limitation)

The fetched `.clasprc.json` is still a user OAuth token that can operate on
**every** Apps Script project in the fleet. This migration improves distribution,
storage, revocation, and audit — not the blast radius of the token itself,
which the Apps Script API makes unavoidable.

## Troubleshooting

| Symptom | Likely cause |
| --- | --- |
| STS 403 `unable to acquire impersonated credentials` / `The given credential is rejected by the attribute condition` | Provider `--attribute-condition` does not match (wrong org/group), or the JWT `aud` differs from `--allowed-audiences`. JWT `aud` = `$CI_SERVER_URL` with scheme, no trailing slash. |
| STS 400 `Invalid value for "audience"` | STS request `audience` must be `//iam.googleapis.com/projects/<NUM>/…/providers/<name>` — **no `https:` prefix**, and it uses the project **number**. |
| STS 400 `mapped attribute google.subject exceeds the 127 bytes limit` | The JWT `sub` is too long (deeply nested GitLab groups; long GitHub repo/environment names). Remap `google.subject` to a shorter claim, e.g. `assertion.project_path` (GitLab) — IAM here binds on attributes, not subject, so nothing else changes. |
| `secrets create` fails with `FAILED_PRECONDITION` on `constraints/gcp.resourceLocations` | Org policy forbids global replication. Create with `--replication-policy=user-managed --locations=<allowed-region>` (check `gcloud org-policies describe gcp.resourceLocations --project=… --effective`). |
| `cloud Resource Manager API has not been used in project …` during the CI secret fetch | Enable `cloudresourcemanager.googleapis.com` on the central project — `get-secretmanager-secrets` uses it to resolve the project. |
| Secret Manager 403 `PERMISSION_DENIED` (CI) — right after setup | `principalSet` IAM bindings take a few minutes to propagate. Wait 2–5 minutes and retry before changing anything. |
| Secret Manager 403 `PERMISSION_DENIED` (CI) — persistent | Either the `principalSet` binding is missing/wrong (check the attribute name — `repository_owner` vs `namespace_path` — and value), **or the grant is on the secret resource only — move it to project level** (field-verified, see §4). |
| `PERMISSION_DENIED` (developer) | Not in the developer Google group, or the group lacks `secretAccessor`. |
| Scripts are owned by the wrong account | The secret was seeded from a stale machine-local `~/.clasprc.json`. Scripts cannot change owners across domains and the clasp token cannot even trash them (`drive.file` scope; scripts are created via the Apps Script API, so they are not "app files"). Fix: `clasp login` with the right account → rotate the secret → re-run `init.sh` per repo → the old owner deletes the orphaned scripts manually. |
| GitLab job fails before script with `id_tokens` error | GitLab < 16.1 (variable expansion in `aud`) or < 15.7 (`id_tokens` itself). Upgrade or stay on legacy mode with an older template revision. |
| WIF works on `main` but not `dev` (GitLab) | `GCP_WIF_PROVIDER` / `CLASPRC_SECRET` set as **protected** variables. Make them unprotected. |
| Air-gapped GitLab | WIF needs egress to `sts.googleapis.com` + `secretmanager.googleapis.com`. Keep using legacy `CLASPRC_JSON`. |
