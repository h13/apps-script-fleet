# Governance ガイド

[English](governance.md)

**Fleet が提供する統制手段**と、その組み合わせ例のカタログです。CI-only
モードの必須要件(そのモードの前提条件 —
[secret-manager.ja.md](secret-manager.ja.md#ci-only-モード-必須要件) 参照)
を除き、ここに「必須」「すべき」はありません。各組織が自分のポリシーに
合わせて選びます。

## 1. 統制手段一覧(Fleet が提供するもの)

| 統制手段 | 何を制御するか | 参照 |
| --- | --- | --- |
| **CI-only デプロイ ID モード** | 共有デプロイトークンを読める主体を CD の deploy 環境ジョブに限定(GitHub: `workflow_run` 起動の `main` 上 `cd.yml`、GitLab: 保護 ref)。必須要件: WIF attribute condition / deployment branch policy / org 全体のブランチ保護 / WIF 必須。 | [secret-manager.ja.md — デプロイ ID の運用モード](secret-manager.ja.md#デプロイ-id-の運用モード-ci-only--permissive) |
| **個人 sandbox** | 共有 ID を使わない手元 clasp 開発。CI-only モードでも開発者の日常は変わらない。 | README「個人 Sandbox」、`scripts/init-sandbox.sh` |
| **Web App 公開範囲ポリシーゲート** | `appsscript.json` の web app `access` / `executeAs` をデプロイ直前に組織の上限と照合。例外は org 管理者のみ編集できる custom property で付与。 | [webapp-policy.ja.md](webapp-policy.ja.md) |
| **environment 保護オプション** | `production` / `development` の required reviewers・prevent self-review・deployment branch policy を初期化時に設定。 | `scripts/init.sh --production-reviewers/--development-reviewers/--prevent-self-review/--branch-policy`、`scripts/configure-environments.sh` |
| **台帳生成** | custom properties と各リポの `appsscript.json` から、公開範囲の例外と実際のマニフェスト値の一覧を出力。 | [下記の例](#台帳生成の例) |

## 2. 組み合わせ例

いずれも例示であり、推奨ではありません。

- **小規模・信頼ベース**: Permissive モードのみ。テンプレのデフォルト
  (`deploy:prod` スクリプト無し、environment 経由の CD)がそのまま効きます。
- **監査重視**: CI-only モード + 個人 sandbox。production の変更はすべて
  レビュー済みマージになり、共有トークンは CI の外に出ません。
- **外部公開を扱う**: 上記 + ポリシーゲート(org 全体に
  `WEBAPP_ACCESS_POLICY=DOMAIN`、例外は custom property
  `webapp-access-allow`)+ `init.sh` の `--production-reviewers` と
  `--prevent-self-review`。

## 3. GitHub / GitLab 側の機能(各一行)

- **GitHub org ルールセット** — `dev` / `main` のブランチ保護と CODEOWNERS
  レビュー必須を org 全体で強制。custom property でリポを絞り込めます。
  [公式ドキュメント](https://docs.github.com/en/organizations/managing-organization-settings/managing-rulesets-for-repositories-in-your-organization)
- **CODEOWNERS** — 特定ファイルの変更に指名チームのレビューを要求。例:
  `/appsscript.json @your-org/script-admins`。
  [公式ドキュメント](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/customizing-your-repository/about-code-owners)
- **GitLab protected branches** — group レベルの MR 必須保護。
  [公式ドキュメント](https://docs.gitlab.com/ee/user/project/repository/branches/protected.html)
- **GitLab protected environments** — environment ごとのデプロイ承認ルール。
  [公式ドキュメント](https://docs.gitlab.com/ee/ci/environments/protected_environments.html)
- **GitLab compliance pipelines** — プロジェクトメンバーが上書きできない
  group 強制ジョブ。GitLab でポリシーゲートを強制力のある形にする置き場所。
  [公式ドキュメント](https://docs.gitlab.com/ee/user/group/compliance_pipelines.html)

## 4. 組織ごとに決めること

このガイドでは意図的に値を決めません:

- 公開範囲の例外を誰が承認するか(= custom property `webapp-access-allow` /
  group の allowlist 変数を編集できる人)
- production デプロイの承認者(environment の required reviewers)
- 管理者の冗長性 — 1人が不在でも承認とローテーションが止まらないか
- 台帳の出力先と閲覧者、既存の申請・承認フローとの関係

## 5. その他の指針(現行どおり)

- **executeAs**: 社内向け web app は極力 `USER_ACCESSING`。
  `USER_DEPLOYING` は本当に必要なものに限定します(危険な組み合わせは
  ポリシーゲートが警告 — [webapp-policy.ja.md](webapp-policy.ja.md) 参照)。
- **ログ**: `clasp logs` ではなく GCP プロジェクト紐付けによる Cloud
  Logging を使います。開発者に必要なのは中央プロジェクトの閲覧 IAM だけで、
  スクリプトへのアクセス権は不要です。

## 台帳生成の例

例示です — 名前や出力先は環境に合わせて調整してください。フリート各リポの
公開範囲 custom property と、デフォルトブランチ上の実際のマニフェスト値を
一覧します(GitHub):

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

GitLab では group のプロジェクトを列挙し(`glab api "groups/<id>/projects"`)、
各リポの `appsscript.json` を repository files API から読み、許可値は custom
property の代わりに group 変数 `WEBAPP_ACCESS_ALLOWLIST` から取ります。

台帳が読むのは**コミットされた**マニフェストです。実際にデプロイされるのは
ビルド後の `dist/appsscript.json` で、そちらは CD のゲートが検査します。
台帳は棚卸し、ゲートが統制、と使い分けてください。
