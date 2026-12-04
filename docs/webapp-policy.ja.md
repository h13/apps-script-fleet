# Web App 公開範囲ポリシーゲート

[English](webapp-policy.md)

`appsscript.json` の `webapp.access` を組織の許可範囲より広げる変更を CI/CD で
止める、opt-in のチェックです。これがないと、`access: ANYONE` にした PR が
マージされた瞬間に外部公開されます。fleet はデプロイ ID を全リポで共有して
いるため、公開 Web App（`executeAs: USER_DEPLOYING`）が 1 つ侵害されると、
その ID が触れるすべてに波及しえます。

**Opt-in**: `WEBAPP_ACCESS_POLICY` が未設定なら `scripts/check-webapp-policy.sh`
は何もせず、既存のパイプラインの挙動は一切変わりません。

## 仕組み

`scripts/check-webapp-policy.sh` が `appsscript.json` の `webapp.access` /
`webapp.executeAs` を読み、次の値と比較します:

| 変数 | 置き場所 | 意味 |
| --- | --- | --- |
| `WEBAPP_ACCESS_POLICY` | GitHub: custom property `webapp-access-policy`（推奨）+ org 変数フォールバック / GitLab: group 変数 | 例外のないリポに許可する最大公開範囲: `MYSELF` < `DOMAIN` < `ANYONE` < `ANYONE_ANONYMOUS` |
| `WEBAPP_ACCESS_ALLOW_RESOLVED` | パイプラインがリポごとに解決（後述） | リポ単位の例外。該当リポの上限を置き換える |
| `WEBAPP_EXECUTE_AS_POLICY` | GitHub: custom property `webapp-execute-as-policy` + org 変数フォールバック / GitLab: group 変数（任意） | `fail` で `USER_DEPLOYING` 警告をエラーに昇格 |
| `WEBAPP_POLICY_HELP_URL` | org/group 変数（任意） | 違反時に表示: 例外を誰に申請するか |

> **なぜ org 変数だけではなく custom properties なのか**: GitHub の `vars.X` は
> environment > repository > organization の順に解決されるため、リポの admin が
> repo 変数で org の `WEBAPP_ACCESS_POLICY` をシャドーイングして自分の上限を
> 引き上げられます。custom properties は org 管理者しか編集できないため、
> パイプラインは property を優先し、property が未設定のときだけ変数に
> フォールバックします。

`webapp.access` が有効な上限を超えるとチェックが fail し、デプロイが止まり
ます。`executeAs` が `USER_DEPLOYING` のまま公開範囲が `DOMAIN` を超える場合は
警告（`WEBAPP_EXECUTE_AS_POLICY=fail` でエラー）します。外部に見えるものは
`USER_ACCESSING` を推奨します。

## 例外の置き場所（repo 変数を使わない理由）

repo 変数は**自己申告**です。リポの admin が自分のリポに `ANYONE` を設定すれば
ゲートを通過できてしまいます。例外は org 管理者しか編集できない場所に置きます:

- **GitHub（推奨）: custom properties**
  - Org settings → Custom properties で作成（編集権限は org 管理者に限定）:
    - `webapp-access-policy`（single select: `MYSELF` / `DOMAIN` / `ANYONE` /
      `ANYONE_ANONYMOUS`、org 全体のデフォルト値付き）— 上限そのもの
    - `webapp-access-allow`（single select: `DOMAIN` / `ANYONE` /
      `ANYONE_ANONYMOUS`、デフォルトなし）— リポ単位の例外
    - `webapp-execute-as-policy`（single select: `fail`、任意）
  - パイプラインが `gh api repos/{owner}/{repo}/properties/values` で取得し、
    スクリプトに渡す。
- **GitLab: group 変数 `WEBAPP_ACCESS_ALLOWLIST`**（JSON）:

  ```json
  { "group/repo-a": "ANYONE", "group/repo-b": "DOMAIN" }
  ```

  パイプラインが `$CI_PROJECT_PATH` でこのマップを引く。

スクリプト自身は何も fetch しません。取得はごく薄いステップとして CI 定義側に
置くことで、スクリプトはプラットフォーム非依存のまま template-sync されます。

## 信頼モデル: 正のゲートは CD 側

- **`cd.yml`（GitHub）/ `.gitlab/cd.yml` の deploy ジョブ — 正のゲート。**
  GitHub の CD は `workflow_run` 起動のため、実行される定義は常にデフォルト
  ブランチ上のレビュー済み `cd.yml`。ゲートは `check-webapp-policy.sh` の
  **デフォルトブランチ側のコピー**（別 sparse checkout）を実行し、custom
  property の解決も **enforce ステップ内**で行う（シェル変数のみ・
  `GITHUB_ENV` 不使用）ため、デプロイ対象ブランチ側からチェックスクリプトも
  その入力も書き換えられない。GitLab の deploy ジョブは保護ブランチ上の
  パイプライン定義で動く。
- **CD のチェックは `dist/appsscript.json`** — clasp が実際に push する
  manifest — を、build と pre-deploy hook の**後**に検査する。後続ステップが
  ゲートの背後で manifest を書き換えることはできない。`--normalize`(CD の
  デフォルト)ではゲートがパースしたオブジェクトそのもので manifest を書き
  戻すため、JSON の重複キーでゲートと Apps Script API に別の値を見せる
  ことはできない。
- **解決は fail-closed。** custom property API のエラーや不正なペイロードは、
  静かなフォールバックではなくデプロイ失敗になる。例外は**ユーザー所有リポ**
  での HTTP 404（custom properties 機能なし）のみ。org リポではポリシーを
  property だけで設定している場合があるため、404 もデプロイ失敗になる。
- **`ci.yml` の PR チェック — 補助のみ。** 早期フィードバック用。PR は自分の
  CI 定義を書き換えられるため、統制としては数えない。
- **残存リスク（GitHub）**: デプロイ対象ブランチの build スクリプトと hook は
  同じジョブ内で動く — ゲートの前（`GITHUB_PATH`/`BASH_ENV` によるランナー
  改変）にも後（post-deploy hook はジョブが OIDC トークンを発行できる間に
  動く）にも。マージ済みコードはレビューを経ているが、敵対的なマージにも
  耐えるゲートが必要なら、CODEOWNERS を `scripts/` と `.github/hooks/` にも
  広げるか、チェックを別ジョブに分離すること。
- **GitLab の注意**: project レベルの CI/CD 変数は group 変数を上書きするため、
  project maintainer が `WEBAPP_ACCESS_POLICY` / `WEBAPP_ACCESS_ALLOWLIST` を
  シャドーイングできる。GitLab ではリポ内ゲートは defense in depth であり、
  強制グレードの統制は project 側が上書きできない compliance pipeline /
  pipeline execution policy（後述）。

## 既存リポへの強制

CI ファイルは template-sync の対象外のため、既存リポへの適用はリポごとの採用に
なります。org 全体で強制するには:

- **GitHub**: org ルールセットの
  [required workflows](https://docs.github.com/en/enterprise-cloud@latest/repositories/configuring-branches-and-merges-in-your-repository/managing-rulesets/available-rules-for-rulesets#require-workflows-to-pass-before-merging)
  でポリシーチェック用 reusable workflow を全リポ必須化する。あわせて
  CODEOWNERS で `appsscript.json` に管理者レビューを要求する:

  ```
  /appsscript.json @your-org/script-admins
  ```

- **GitLab**: [compliance pipeline / pipeline execution policies](https://docs.gitlab.com/ee/user/application_security/policies/pipeline_execution_policies.html)
  で group 内全プロジェクトにチェックを注入する。

## セットアップの確認手順

`WEBAPP_ACCESS_POLICY=DOMAIN` を設定し、例外が未登録の状態で:

1. `webapp.access: ANYONE` にする PR が補助 CI チェックで fail する。
2. 同じ PR で `ci.yml` からチェックを削除、**あるいは
   `scripts/check-webapp-policy.sh` を改変**してマージしても、CD ゲートで
   止まる — CD ジョブはデフォルトブランチ側のスクリプトを実行し、
   credentials 取得より前に fail する。
3. org 管理者がそのリポに `webapp-access-allow: ANYONE`（GitHub）を設定、
   または `WEBAPP_ACCESS_ALLOWLIST`（GitLab）に追加すると、同じデプロイが通る。
