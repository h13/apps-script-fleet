# Governance Guide

[日本語](governance.ja.md)

A catalog of the **controls the fleet provides** and example ways to combine
them. Apart from the CI-only mode's required controls (prerequisites of that
mode, see
[secret-manager.md](secret-manager.md#ci-only-mode-required-controls)),
nothing here is prescriptive: each organization picks what matches its own
policy.

## 1. Controls the fleet provides

| Control | What it governs | Reference |
| --- | --- | --- |
| **CI-only deploy identity mode** | Who can read the shared deploy token: only CD deploy-environment jobs (GitHub: `cd.yml` on `main` started via `workflow_run`; GitLab: protected refs). Required controls: WIF attribute condition, deployment branch policies, org-wide branch protection, WIF itself. | [secret-manager.md — Deploy Identity Modes](secret-manager.md#deploy-identity-modes-ci-only-vs-permissive) |
| **Personal sandbox** | Local clasp development without the shared identity, so CI-only mode costs developers nothing day to day. | README "Personal Sandbox", `scripts/init-sandbox.sh` |
| **Web App exposure policy gate** | `appsscript.json` web-app `access` / `executeAs` checked against an org ceiling right before deploy; exceptions live in org-admin-only custom properties. | [webapp-policy.md](webapp-policy.md) |
| **Environment protection options** | Required reviewers and prevent-self-review on `production` / `development`, plus deployment branch policies, set at init time. | `scripts/init.sh --production-reviewers/--development-reviewers/--prevent-self-review/--branch-policy`, `scripts/configure-environments.sh` |
| **Fleet ledger** | A listing of each repo's exposure policy exception and actual manifest values, generated from custom properties + `appsscript.json`. | [Example below](#ledger-generation-example) |

## 2. Combination examples

Examples, not recommendations.

- **Small team, trust-based**: Permissive mode, nothing else. The template's
  defaults (no `deploy:prod` script, CD through environments) already apply.
- **Audit-focused**: CI-only mode + personal sandboxes. Every production
  change is a reviewed merge; the shared token never leaves CI.
- **Handles external exposure**: the above + the Web App policy gate
  (`WEBAPP_ACCESS_POLICY=DOMAIN` org-wide, exceptions via the
  `webapp-access-allow` custom property) + `init.sh` with
  `--production-reviewers` and `--prevent-self-review`.

## 3. Platform features (one line each)

- **GitHub org rulesets** — org-wide branch protection for `dev` / `main` and
  required CODEOWNERS review; can target repos by custom property.
  [Docs](https://docs.github.com/en/organizations/managing-organization-settings/managing-rulesets-for-repositories-in-your-organization)
- **CODEOWNERS** — require a named team's review for specific files, e.g.
  `/appsscript.json @your-org/script-admins`.
  [Docs](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners)
- **GitLab protected branches** — group-level merge-request-required
  protection. [Docs](https://docs.gitlab.com/ee/user/project/repository/branches/protected.html)
- **GitLab protected environments** — deploy-approval rules per environment.
  [Docs](https://docs.gitlab.com/ee/ci/environments/protected_environments.html)
- **GitLab compliance pipelines** — group-enforced jobs that project members
  cannot override; the enforcement-grade home for the policy gate on GitLab.
  [Docs](https://docs.gitlab.com/ee/user/group/compliance_pipelines.html)

## 4. Decisions each organization must make

This guide deliberately does not pick values for these:

- Who approves Web App exposure exceptions (= who can edit the
  `webapp-access-allow` custom property / group allowlist variable).
- Who reviews production deployments (environment required reviewers).
- Admin redundancy — can approvals and rotations proceed when one admin is
  unavailable?
- Where the ledger output goes, who reads it, and how it relates to any
  existing request/approval workflow.

## 5. Other guidance (unchanged template defaults)

- **executeAs**: prefer `USER_ACCESSING` for internal web apps; reserve
  `USER_DEPLOYING` for the cases that genuinely need it (the policy gate
  warns on risky combinations — see
  [webapp-policy.md](webapp-policy.md)).
- **Logs**: use Cloud Logging via the GCP project binding instead of
  `clasp logs`; developers need only viewer IAM on the central project, not
  script access.

## Ledger generation example

Illustrative only — adapt names and output to your environment. Lists, per
fleet repo, the exposure-policy custom properties and the actual manifest
values on the default branch (GitHub):

```bash
ORG=your-org
printf 'repo\tpolicy-prop\tallow-prop\tmanifest-access\tmanifest-executeAs\n'
gh api --paginate "orgs/${ORG}/properties/values" --jq '
  .[] | [
    .repository_name,
    ((.properties[] | select(.property_name == "webapp-access-policy") | .value) // "-"),
    ((.properties[] | select(.property_name == "webapp-access-allow")  | .value) // "-")
  ] | @tsv' |
while IFS=$'\t' read -r repo policy allow; do
  manifest=$(gh api "repos/${ORG}/${repo}/contents/appsscript.json" --jq .content 2>/dev/null | base64 -d) || manifest='{}'
  fields=$(node -e '
    let m = {};
    try { m = JSON.parse(require("fs").readFileSync(0, "utf8")); } catch {}
    process.stdout.write(`${m.webapp?.access ?? ""}\t${m.webapp?.executeAs ?? ""}`);
  ' <<<"$manifest")
  printf '%s\t%s\t%s\t%s\n' "$repo" "$policy" "$allow" "$fields"
done
```

On GitLab, iterate the group's projects (`glab api "groups/<id>/projects"`),
read each `appsscript.json` from the repository files API, and take the
allowlist from the group variable `WEBAPP_ACCESS_ALLOWLIST` instead of custom
properties.

Note the ledger reads the **committed** manifest; what actually deploys is the
built `dist/appsscript.json`, which the CD gate checks. Treat the ledger as an
inventory, the gate as the control.
