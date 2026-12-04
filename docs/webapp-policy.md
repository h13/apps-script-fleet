# Web App Access Policy Gate

[日本語](webapp-policy.ja.md)

An opt-in CI/CD check that stops a repo from widening `webapp.access` in
`appsscript.json` beyond what the organization allows. Without it, a merged PR
that sets `access: ANYONE` is immediately exposed to the internet — and because
the fleet shares one deploy identity, one compromised public web app
(`executeAs: USER_DEPLOYING`) can reach everything that identity can.

**Opt-in**: if `WEBAPP_ACCESS_POLICY` is not set, `scripts/check-webapp-policy.sh`
does nothing and every pipeline behaves exactly as before.

## How it works

`scripts/check-webapp-policy.sh` reads `webapp.access` / `webapp.executeAs`
from `appsscript.json` and compares them against:

| Variable | Where it lives | Meaning |
| --- | --- | --- |
| `WEBAPP_ACCESS_POLICY` | GitHub: custom property `webapp-access-policy` (recommended) with an org variable as fallback / GitLab: group variable | Max allowed access for repos without an exception: `MYSELF` < `DOMAIN` < `ANYONE` < `ANYONE_ANONYMOUS` |
| `WEBAPP_ACCESS_ALLOW_RESOLVED` | Resolved by the pipeline per repo (see below) | Per-repo exception; replaces the limit for this repo |
| `WEBAPP_EXECUTE_AS_POLICY` | GitHub: custom property `webapp-execute-as-policy` with an org variable as fallback / GitLab: group variable (optional) | `fail` escalates the `USER_DEPLOYING` warning to an error |
| `WEBAPP_POLICY_HELP_URL` | Org/group variable (optional) | Shown on violation: who to ask for an exception |

> **Why custom properties and not just an org variable?** GitHub resolves
> `vars.X` as environment > repository > organization, so a repo admin can
> shadow an org-level `WEBAPP_ACCESS_POLICY` with a repo-level variable and
> raise their own ceiling. Custom properties can only be edited by org admins,
> so the pipelines read the properties first and fall back to the variable
> only when no property is set.

If `webapp.access` exceeds the effective limit, the check fails and the deploy
stops. If `executeAs` is `USER_DEPLOYING` while access is wider than `DOMAIN`,
the check warns (or fails with `WEBAPP_EXECUTE_AS_POLICY=fail`) — prefer
`USER_ACCESSING` for anything externally visible.

## Where exceptions live (and why not repo variables)

A repo-level variable is **self-attestation**: a repo admin could grant their
own repo `ANYONE` and walk through the gate. Exceptions must live somewhere
only org admins can edit:

- **GitHub (recommended): custom properties**
  - Org settings → Custom properties → create (edit access restricted to org
    admins):
    - `webapp-access-policy` (single select: `MYSELF` / `DOMAIN` / `ANYONE` /
      `ANYONE_ANONYMOUS`, with an org-wide default) — the ceiling itself
    - `webapp-access-allow` (single select: `DOMAIN` / `ANYONE` /
      `ANYONE_ANONYMOUS`, no default) — the per-repo exception
    - `webapp-execute-as-policy` (single select: `fail`, optional)
  - The pipeline resolves them via
    `gh api repos/{owner}/{repo}/properties/values` and passes them to the
    script.
- **GitLab: group variable `WEBAPP_ACCESS_ALLOWLIST`** (JSON):

  ```json
  { "group/repo-a": "ANYONE", "group/repo-b": "DOMAIN" }
  ```

  The pipeline looks up `$CI_PROJECT_PATH` in this map.

The script never fetches anything itself — the thin resolve step lives in the
CI definitions, so the script stays platform-neutral and template-synced.

## Trust model: the CD check is the gate

- **`cd.yml` (GitHub) / `.gitlab/cd.yml` deploy jobs — authoritative.**
  On GitHub the CD workflow is started by `workflow_run`, which always executes
  the reviewed definition from the default branch. The gate runs the **default
  branch's copy** of `check-webapp-policy.sh` (separate sparse checkout) and
  resolves the custom properties **inside the enforce step** (shell variables,
  not `GITHUB_ENV`), so neither the check script nor its inputs can be changed
  by the branch being deployed. On GitLab the deploy jobs run the pipeline
  definition of the protected branch.
- **The CD check inspects `dist/appsscript.json`** — the manifest clasp
  actually pushes — and runs *after* the build and the pre-deploy hook, so a
  later step cannot rewrite the manifest behind the gate. With `--normalize`
  (CD default) the gate rewrites the manifest as the exact object it parsed,
  so duplicate JSON keys cannot show the gate one value and the Apps Script
  API another.
- **Resolution fails closed.** A custom-property API error or an invalid
  payload fails the deploy instead of silently falling back. The only
  exception is HTTP 404 on a **user-owned** repo (custom properties
  unavailable) — on an org repo, where the policy may live solely in
  properties, a 404 also fails the deploy.
- **`ci.yml` PR check — advisory only.** It gives early feedback, but a PR can
  modify its own CI definition, so it does not count as a control.
- **Residual risk (GitHub)**: build scripts and hooks from the deployed branch
  still run in the same job — before the gate (runner tampering via
  `GITHUB_PATH`/`BASH_ENV`) and after it (the post-deploy hook runs while the
  job can still mint OIDC tokens). Merged code is review-gated, but if the
  gate must survive a hostile merge, extend CODEOWNERS to `scripts/` and
  `.github/hooks/`, or move the check to a separate job.
- **GitLab caveat**: project-level CI/CD variables override group variables,
  so a project maintainer can shadow `WEBAPP_ACCESS_POLICY` /
  `WEBAPP_ACCESS_ALLOWLIST`. The in-repo gate is defense in depth on GitLab;
  the enforcement-grade control is a compliance pipeline / pipeline execution
  policy whose values the project cannot override (see below).

## Enforcing on existing repos

CI files are not template-synced, so existing repos adopt this per repo. To
enforce org-wide regardless:

- **GitHub**: require a policy-check reusable workflow for all repos via an
  org ruleset ([required workflows](https://docs.github.com/en/enterprise-cloud@latest/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-workflows-to-pass-before-merging)),
  and/or require admin review on `appsscript.json` via CODEOWNERS:

  ```
  /appsscript.json @your-org/script-admins
  ```

- **GitLab**: [compliance pipelines / pipeline execution policies](https://docs.gitlab.com/ee/user/application_security/policies/pipeline_execution_policies.html)
  can inject the check into every project in the group.

## Verifying the setup

With `WEBAPP_ACCESS_POLICY=DOMAIN` set and no exception registered:

1. A PR setting `webapp.access: ANYONE` fails the advisory CI check.
2. Removing the check from `ci.yml` **or editing
   `scripts/check-webapp-policy.sh`** in the same PR and merging it still
   stops at the CD gate — the CD job runs the default branch's copy of the
   script, and the deploy fails before credentials are fetched.
3. After an org admin sets `webapp-access-allow: ANYONE` on the repo
   (GitHub) or adds the repo to `WEBAPP_ACCESS_ALLOWLIST` (GitLab), the same
   deploy passes.
