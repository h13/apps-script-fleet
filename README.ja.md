# Apps Script Fleet

[![CI](https://github.com/h13/apps-script-fleet/actions/workflows/ci.yml/badge.svg)](https://github.com/h13/apps-script-fleet/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://github.com/h13/apps-script-fleet/blob/main/LICENSE)
[![Toolchain: mise](https://img.shields.io/badge/toolchain-mise-green.svg)](https://mise.jdx.dev/)
[![Node.js](https://img.shields.io/badge/dynamic/toml?url=https%3A%2F%2Fraw.githubusercontent.com%2Fh13%2Fapps-script-fleet%2Fmain%2F.mise.toml&query=%24.tools.node&label=node&logo=nodedotjs&color=green)](https://nodejs.org/)
[![pnpm](https://img.shields.io/badge/dynamic/toml?url=https%3A%2F%2Fraw.githubusercontent.com%2Fh13%2Fapps-script-fleet%2Fmain%2F.mise.toml&query=%24.tools.pnpm&label=pnpm&logo=pnpm&color=green)](https://pnpm.io/)
[![TypeScript](https://img.shields.io/badge/TypeScript-strict-blue.svg)](https://www.typescriptlang.org/)
[![Google Apps Script](https://img.shields.io/badge/Google%20Apps%20Script-Template-4285F4.svg)](https://developers.google.com/apps-script)

[English](README.md)

**Google Apps Script を組織全体でスケールさせるためのインフラ。**

既存の Apps Script テンプレートは「1 つのプロジェクトをモダンに開発する方法」を提供します。Apps Script Fleet はその先にある問題を解決します — このテンプレートからリポジトリを作成して Script ID を設定すれば、CI/CD パイプラインがすでに動いている状態でスタートできます。GitHub でも GitLab でも、クラウドでも Self-Managed でも動作します。

**[→ クイックスタート](#クイックスタート)** · [含まれるもの](#含まれるもの) · [他のテンプレートとの違い](#他のテンプレートとの違い) · [FAQ](#faq)

## 課題

Apps Script プロジェクトは小さく始まりますが、増殖します。Slack 通知、レポート自動生成、フォーム処理、Drive のファイル整理 — 気づけば組織に十数個のスクリプトが存在しています。それぞれに必要なもの：

- TypeScript の設定
- バンドラ（Rollup, Webpack, Vite）
- リント・フォーマッタ
- テスト環境とカバレッジ設定
- dev / prod の CI/CD ワークフロー
- clasp の認証管理
- 依存関係の継続的な更新

1 プロジェクトあたりのセットアップに 2〜4 時間。10 プロジェクトなら丸 1 週間がボイラープレートに消えます。さらにその後も、10 個の異なる設定を個別にメンテナンスし続けることになります。

## 解決策：1 リポ = 1 機能

![アーキテクチャ — 1 リポ 1 機能 + 共有インフラ](docs/architecture.png)

Apps Script Fleet は各 Apps Script 機能を独立したリポジトリとして扱い、組織レベルの共有インフラで支えます：

- **初回のみの設定**: `CLASPRC_JSON` を組織/グループレベルのシークレットに追加（[GitHub](https://docs.github.com/ja/actions/security-for-github-actions/security-guides/using-secrets-in-github-actions#creating-secrets-for-an-organization) または [GitLab](https://docs.gitlab.com/ci/variables/#for-a-group)）。このテンプレートから作成されたすべてのリポが自動的に利用します。
- **プロジェクトごとの設定（約 5 分）**: テンプレートからリポを作成 → Script ID を設定 → 完了。PR/MR で CI が走り、マージで本番デプロイ。
- **一括メンテナンス**: [Renovate](https://docs.renovatebot.com/) が全リポの依存関係と CI 内の actions バージョンを自動更新。[Template Sync](.github/workflows/sync-template.yml) がツール設定・スクリプト・ドキュメントを上流テンプレートから自動伝播。CI ワークフローのロジック自体は各リポで意図的に取り込む方式（GitHub の Actions トークンはワークフローファイルを push できないため。GitLab も一貫性のため同じ方針）。

違いを一目で：

![Before / After 比較](docs/before-after.png)

## 含まれるもの

| カテゴリ   | ツール                                                 |
| ---------- | ------------------------------------------------------ |
| 言語       | TypeScript 7（strict モード）                          |
| バンドラ   | Rollup（Apps Script 互換出力）                         |
| デプロイ   | clasp（dev / prod 環境）                               |
| テスト     | Jest（カバレッジ閾値 80%）                             |
| リント     | Oxlint, Oxfmt, Stylelint, HTMLHint                     |
| Git フック | husky + lint-staged                                    |
| CI/CD      | GitHub Actions + GitLab CI（PR で CI、マージで CD）    |
| 依存管理   | Renovate（自動更新 + オートマージ）                    |
| 同期       | Template Sync ワークフロー（上流の設定変更を自動反映） |

その結果 — 開発者の1日はこう変わります：

![開発者の1日：Apps Script Fleet なし vs あり](docs/before-after-human.png)

## 他のテンプレートとの違い

|                    | [Apps Script Engine](https://github.com/WildH0g/apps-script-engine-template) | Apps Script Fleet                                    |
| ------------------ | ---------------------------------------------------------------------------- | ---------------------------------------------------- |
| 設計思想           | 機能豊富な DX                                                                | 最小限の制約                                         |
| 最適な用途         | 単一の複雑なプロジェクト                                                     | 多数の小さな自動化                                   |
| フロントエンド開発 | Vite + Alpine.js + Tailwind                                                  | 基本的な HTML（Apps Script 組み込み）                |
| テスト             | Vitest（任意）                                                               | Jest（80% カバレッジ必須）                           |
| テンプレート同期   | —                                                                            | 週次（自動 PR）                                      |
| 組織レベルの認証   | —                                                                            | Secret Manager + WIF、キーレス CI（GitHub + GitLab） |

> リッチな UI をクライアントサイドフレームワークで構築する場合は、[Apps Script Engine](https://github.com/WildH0g/apps-script-engine-template) が適しています。
> 組織全体で 5 つ以上の小さな Apps Script 自動化を管理する場合は、Apps Script Fleet の出番です。

## 組織セットアップ（初回のみ）

チームが Apps Script Fleet を使い始める前に、組織の管理者が clasp の共有認証情報を **Google Cloud Secret Manager** に格納します。CI は **Workload Identity Federation (OIDC)** でキーレス取得します（Permissive モードでは開発者も個人の `gcloud` ログインで取得できます）。secret 1つ + WIF プール1つ + org/group 単位 IAM = **リポごとの認証設定ゼロ**。旧方式には無かったローテーション・失効・監査ログが手に入ります。

詳細な手順（**CI-only / Permissive** のデプロイ ID 運用モード選択を含む）: **[docs/secret-manager.ja.md](docs/secret-manager.ja.md)**。概要:

1. **認証情報の格納**: デプロイ用アカウントの [Apps Script API を有効化](https://script.google.com/home/usersettings)し、そのアカウントで `clasp login` → `gcloud secrets versions add clasp-credentials --data-file="$HOME/.clasprc.json"`
2. **WIF プール `apps-script-fleet` を作成**し、`github` / `gitlab` プロバイダを org/group に attribute 制限
3. **`roles/secretmanager.secretAccessor` を付与** — **CI-only モード（推奨）**: CD の deploy 環境プリンシパルと、`init.sh` を実行する少数の管理者のみへ。**Permissive モード**: org/group 全体の CI `principalSet://` と開発者 Google グループへ
4. **org/group の CI 変数** `GCP_WIF_PROVIDER` + `CLASPRC_SECRET` を設定（両プラットフォーム同名）
5. **開発者** — **CI-only モード**: 共有トークンは取得せず、個人 sandbox（`./scripts/init-sandbox.sh`）で開発。**Permissive モード**: 各開発者がマシンごとに1回 `./scripts/fetch-clasp-credentials.sh` を実行 — `~/.clasprc.json` は全リポで共有されます

> **clasp の認証そのものは変わりません。** clasp は今後も `~/.clasprc.json` の OAuth トークンを使います（Apps Script API は push/deploy にサービスアカウント非対応）。変わるのはトークンの保管場所と配送経路だけです。

<details>
<summary><strong>Legacy / エアギャップ向けフォールバック: <code>CLASPRC_JSON</code> 共有シークレット</strong></summary>

エアギャップ GitLab（`sts.googleapis.com` / `secretmanager.googleapis.com` への egress が無い環境）向け。`GCP_WIF_PROVIDER` 未設定時、CI は自動的にこちらを使います:

1. **clasp にログイン**（CI/CD 用 Google アカウントで）: `npx @google/clasp login` → `~/.clasprc.json` が生成されます
2. **組織のパスワードマネージャーに保存** — `~/.clasprc.json` の内容を共有クレデンシャルとして登録（例: 「clasp CI/CD — Apps Script Fleet」）
3. **`CLASPRC_JSON` を組織レベルの CI/CD シークレットに設定**:
   - **GitHub**: [Organization secrets](https://docs.github.com/en/actions/security-for-github-actions/security-guides/using-secrets-in-github-actions#creating-secrets-for-an-organization) → `CLASPRC_JSON` を追加（値は JSON 全体）
   - **GitLab**: グループ → Settings → CI/CD → Variables → `CLASPRC_JSON` を追加（protected, masked）
4. **各開発者**はパスワードマネージャーから `~/.clasprc.json` をローカルマシンにコピー

</details>

### GCP プロジェクトの設定（任意、推奨）

全 Apps Script プロジェクトを 1 つの標準 GCP プロジェクトに紐付けることで、Cloud Logging / Error Reporting / API 使用量の一元管理と、CI/CD からの `clasp run` による Script Properties 自動注入が可能になります。

**前提条件：**

1. **標準 GCP プロジェクトを作成**（または既存のものを使用）: [Google Cloud Console](https://console.cloud.google.com/)
2. **Apps Script API を有効化**: [API とサービス → API を有効化](https://console.cloud.google.com/apis/library/script.googleapis.com)
3. **OAuth 同意画面を設定**: [API とサービス → OAuth 同意画面](https://console.cloud.google.com/apis/credentials/consent) — Workspace 組織は「内部」を選択
4. **プロジェクト番号を確認**（プロジェクト ID ではなく番号）: [プロジェクト設定](https://console.cloud.google.com/iam-admin/settings) → プロジェクト番号
5. **`GCP_PROJECT_NUMBER` を組織レベルの CI/CD 変数に設定**：
   - **GitHub**: Organization variable → `GCP_PROJECT_NUMBER`
   - **GitLab**: グループ → Settings → CI/CD → Variables → `GCP_PROJECT_NUMBER`

### プロジェクトごとの初期化

`~/.clasprc.json` がローカルにある状態で、init スクリプトを実行すると Apps Script プロジェクトの作成と CI/CD 変数の設定を自動で行います：

```bash
./scripts/init.sh \
  --title "My Script" \
  --gcp-project 123456789
```

プラットフォーム（GitHub / GitLab）は git remote のホストに対して認証済みの CLI（`gh` または `glab`）から自動判定されます。

オプション：

- `--title "名前"` — Apps Script プロジェクト名（デフォルト: ディレクトリ名）
- `--type standalone|sheets|docs|slides|forms` — Apps Script プロジェクトタイプ（デフォルト: `standalone`）
- `--gcp-project <番号>` — 紐付ける GCP プロジェクト番号（Cloud Logging + `clasp run` が有効に）
- `--production-reviewers <team-slug|user>[,...]` / `--development-reviewers …` — デプロイ environment の required reviewers
- `--prevent-self-review` — デプロイを起こした本人は承認できないようにする
- `--branch-policy` — 両 environment のデプロイを `main` のみに制限（`workflow_run` 起動の cd.yml に合わせた設定）

スクリプトは dev/prod の Apps Script プロジェクトを作成し、初回デプロイを行い、`CLASP_JSON` + `DEPLOYMENT_ID` を CI/CD プラットフォームに設定します。`--gcp-project` を指定した場合、Apps Script プロジェクトが GCP プロジェクトに紐付けられ、`GCP_PROJECT_NUMBER` が CI/CD 変数として設定されます。

environment の保護設定はリポ単位の設定（org ルールセットでは一括適用不可）のため、保護オプションは既存リポ向けに単体でも実行できます:

```bash
./scripts/configure-environments.sh --production-reviewers script-admins --prevent-self-review --branch-policy
```

### CI/CD 経由の Script Properties 注入

GCP プロジェクト統合が設定されている場合、デプロイ時に Script Properties を自動注入できます：

1. **`SCRIPT_PROPERTIES`** を CI/CD シークレットとして設定（環境ごとの JSON 文字列）：

   ```json
   { "API_KEY": "xxx", "SLACK_WEBHOOK": "https://hooks.slack.com/..." }
   ```

2. `GCP_PROJECT_NUMBER` と `SCRIPT_PROPERTIES` の両方が設定されている場合、`clasp deploy` 後に自動的にプロパティが注入されます
3. hook ベースの代替方法は `.github/hooks/post-deploy.sh.example` または `.gitlab/post-deploy.yml.example` を参照

## クイックスタート

- **GitHub / GitHub Enterprise Server**: [docs/setup-github.ja.md](docs/setup-github.ja.md)
- **GitLab.com / GitLab Self-Managed**: [docs/setup-gitlab.ja.md](docs/setup-gitlab.ja.md)

### ローカル開発

```bash
git clone <your-repo> && cd <your-repo>
mise install      # .mise.toml にピン留めされた Node.js と pnpm をインストール
pnpm install
pnpm run check    # lint + 型チェック + テスト
```

clasp の認証と dev へのデプロイは上記セットアップガイドを参照してください。

#### 個人 sandbox（CI-only モード）

共有デプロイ ID を CI/CD 専用に制限する組織（「CI-only モード」）では、開発者は自分の Google アカウント配下の **個人 sandbox** プロジェクトで手元開発を行います:

```bash
pnpm exec clasp login              # 自分のアカウントで認証
./scripts/init-sandbox.sh          # sandbox プロジェクトを作成（.clasp-sandbox.json、gitignore 済み）
pnpm run sandbox                   # check + build + 自分の sandbox に push
```

`clasp` のサブコマンドは `-P` で sandbox に対して実行できます:

```bash
pnpm exec clasp -P .clasp-sandbox.json open-script
pnpm exec clasp -P .clasp-sandbox.json run <fn>
pnpm exec clasp -P .clasp-sandbox.json logs
```

sandbox は個人の権限で実行されます。デプロイ ID との権限差は再現しないため、最終確認は dev 環境（`dev` への merge）で行ってください。環境変数 `FLEET_DEPLOY_ACCOUNT=<共有アカウントの email>` を設定すると、clasp が共有デプロイアカウントで認証されている間は sandbox コマンドが停止します。

## CI/CD パイプライン

GitHub Actions と GitLab CI の両方の設定が含まれています。push 先のプラットフォームで同じパイプラインが動きます。CI/CD 変数の設定以外の追加セットアップは不要です。

組織単位で [Web App 公開範囲ポリシーゲート](docs/webapp-policy.ja.md)（`WEBAPP_ACCESS_POLICY`）を有効化すると、許可範囲を超えて `webapp.access` を広げるデプロイをブロックできます。

### GitHub Actions

```
Push / PR  →  CI (ci.yml)  →  CD (cd.yml)
               ├── Lint          └── Build
               ├── Typecheck         └── clasp push
               ├── Test                  └── clasp deploy
               └── Build
```

| トリガー            | パイプライン   | 動作                                         |
| ------------------- | -------------- | -------------------------------------------- |
| `main` への PR      | CI のみ        | lint → typecheck → test → build              |
| `dev` へのプッシュ  | CI → CD (dev)  | cancel-in-progress（後続が先行をキャンセル） |
| `main` へのプッシュ | CI → CD (prod) | queued（順次実行、スキップなし）             |

### GitLab CI

`.gitlab-ci.yml` は `.gitlab/` 内の分割設定ファイル（ci.yml, cd.yml, sync-template.yml）をインクルードします。変数設定や Self-Managed runner の要件は [docs/setup-gitlab.ja.md](docs/setup-gitlab.ja.md) を参照してください。

| ジョブ          | ステージ | トリガー            |
| --------------- | -------- | ------------------- |
| `check`         | check    | push / MR           |
| `deploy_dev`    | deploy   | `dev` への push     |
| `deploy_prod`   | deploy   | `main` への push    |
| `template_sync` | sync     | スケジュール / 手動 |

### Pre/Post-Deploy フック

テンプレート管理ファイルを変更せずにデプロイパイプラインをカスタマイズ：

- **GitHub Actions**: `.github/hooks/pre-deploy.sh` または `.github/hooks/post-deploy.sh` を作成
- **GitLab CI**: `.gitlab/pre-deploy.yml` または `.gitlab/post-deploy.yml` を作成

これらのファイルはテンプレートからの同期対象外です。

## プロジェクト構成

```
your-project/
├── src/
│   ├── index.ts           # Apps Script エントリポイント（doGet 等）
│   ├── greeting.ts        # ビジネスロジック（サンプル）
│   └── app.html           # Web UI（サンプル）
├── test/
│   └── greeting.test.ts
├── .github/workflows/
│   ├── ci.yml             # CI: lint → typecheck → test → build
│   ├── cd.yml             # CD: CI 成功後にデプロイ
│   └── sync-template.yml  # 上流テンプレートとの同期
├── .gitlab-ci.yml         # GitLab CI/CD ルート（.gitlab/*.yml をインクルード）
├── .gitlab/
│   ├── ci.yml             # CI: lint → typecheck → test → build
│   ├── cd.yml             # CD: clasp push + deploy
│   └── sync-template.yml  # テンプレート同期（スケジュール実行）
├── rollup.config.mjs
├── tsconfig.json
├── jest.config.json
├── .oxlintrc.json
├── .oxfmtrc.json
├── renovate.json          # 自動更新設定
└── .templatesyncignore    # プロジェクト固有のコードは上書きされない
```

## 開発ワークフロー

### 日常の開発

```
# src/ を編集 → チェック → dev にデプロイ → 動作確認
pnpm run check
pnpm run deploy
```

### PR フロー

1. feature ブランチを作成
2. コミット — husky が lint-staged を自動実行
3. プッシュして PR を作成 — CI が自動実行
4. `main` にマージ — CD が本番にデプロイ

### 利用可能なコマンド

| コマンド                   | 説明                                                |
| -------------------------- | --------------------------------------------------- |
| `pnpm run check`           | lint + lint:css + lint:html + 型チェック + テスト   |
| `pnpm run build`           | TypeScript をバンドル + アセットを `dist/` にコピー |
| `pnpm run deploy`          | check → build → dev にデプロイ                      |
| `pnpm run test -- --watch` | Jest のウォッチモード                               |

## リポジトリの同期

### Template Sync

- **GitHub**: `sync-template.yml` ワークフローが週次で上流テンプレートの更新をチェック。更新がある場合、`template-sync` ラベル付きの PR が自動作成されます。
- **GitLab**: Group 内に Template Project を作成し、「Create from template」で各 Apps Script プロジェクトを作成。User Project は `TEMPLATE_REPO_URL`（Group Variable）経由で Template Project から同期します。詳細は [docs/setup-gitlab.ja.md](docs/setup-gitlab.ja.md) を参照。

`.templatesyncignore` はホワイトリスト形式を採用しています — `:!` プレフィックス付きのファイルのみが同期対象です。プロジェクト固有のファイル（`src/`, `test/`, `README.md` 等）は自動的に除外されます。

CI/CD ファイル（`.github/workflows/`, `.gitlab-ci.yml`, `.gitlab/*.yml`）は同期対象外です。GitHub は Actions の既定トークンによるワークフローファイルの push を拒否するため同期が失敗し、GitLab も一貫性のため同じ方針を取ります。CI ファイル内のバージョン更新（actions の SHA、image タグ）は Renovate が担い、CI ロジック自体の変更は各リポで意図的に取り込みます。

### Renovate

[`h13/renovate-config:node`](https://github.com/h13/renovate-config) の共有プリセットで設定：

- minor / patch: オートマージ
- major: 手動レビュー用の PR を作成（`breaking` ラベル付き）
- devDependencies: グループ化してオートマージ
- リリースから 7 日間の安定性バッファ
- 毎週日曜 21 時以降に実行

このテンプレートから作成したリポジトリでは [Renovate アプリ](https://github.com/apps/renovate) のインストールが必要（[導入手順](https://docs.renovatebot.com/getting-started/installing-onboarding/)）。

## カスタマイズ

### OAuth スコープの追加

デフォルトでは `appsscript.json` に `oauthScopes` フィールドは含まれていません。これにより、Apps Script が実行時に必要最小限のスコープを自動推論するため、個人 Google アカウントでの OAuth 同意画面ブロックを回避できます（一般ユーザーアカウントは Google の [OAuth アプリ確認要件](https://support.google.com/cloud/answer/9110914) の対象であり、明示的なスコープは「確認されていないアプリ」警告を発生させることがあります）。

プロジェクトで特定のスコープが必要な場合（例: `UrlFetchApp`、スプレッドシート、Drive）、`appsscript.json` に `oauthScopes` フィールドを追加してください：

```json
{
  "oauthScopes": [
    "https://www.googleapis.com/auth/script.external_request",
    "https://www.googleapis.com/auth/spreadsheets"
  ]
}
```

> **注意**: `oauthScopes` を宣言すると、Apps Script はスコープの自動推論を停止します。プロジェクトが必要とするすべてのスコープを明示的にリストする必要があります。

### ソースファイルの追加

1. `src/` にモジュールを作成（例: `src/utils.ts`）
2. `src/index.ts` でインポート — Rollup がすべてをバンドル
3. `test/` にテストを追加

> Apps Script から呼び出せるのは `src/index.ts` のトップレベルに定義された関数のみです。

### カバレッジ閾値の調整

`jest.config.json` の `coverageThreshold` を編集。デフォルトは全メトリクス 80% です。スコープの小さなプロジェクト（関数 5〜10 個）では 100% への引き上げを推奨します。

### Web App の設定

プロジェクトで `doGet` や `doPost` を Web App として使用する場合、`appsscript.json` に `webapp` セクションを追加してください：

```json
{
  "webapp": {
    "access": "ANYONE",
    "executeAs": "USER_ACCESSING"
  }
}
```

| プロパティ  | 選択肢                                           |
| ----------- | ------------------------------------------------ |
| `access`    | `MYSELF`, `DOMAIN`, `ANYONE`, `ANYONE_ANONYMOUS` |
| `executeAs` | `USER_ACCESSING`, `USER_DEPLOYING`               |

詳細は[公式ドキュメント](https://developers.google.com/apps-script/manifest/web-app)を参照してください。

## テスト

テストは `test/` に配置し、Jest で実行します。`src/index.ts` はカバレッジ対象外です（`HtmlService` 等の Apps Script グローバルは Node.js で実行できないため）。

```
pnpm run test              # カバレッジ付きで実行
pnpm run test -- --watch   # ウォッチモード
```

## Example プロジェクト

Apps Script Fleet で構築された実プロジェクト:

| プロジェクト                                                                        | パターン     | 説明                                                                             |
| ----------------------------------------------------------------------------------- | ------------ | -------------------------------------------------------------------------------- |
| [custom-functions](https://github.com/h13/apps-script-custom-functions)             | カスタム関数 | Google Sheets データ検証（メール、電話番号、郵便番号）                           |
| [form-mailer](https://github.com/h13/apps-script-form-mailer)                       | Web App      | お問い合わせフォーム + Gmail 通知                                                |
| [slack-channel-archiver](https://github.com/h13/apps-script-slack-channel-archiver) | 時限トリガー | 非アクティブな Slack チャンネルを自動アーカイブ（パブリック + プライベート対応） |
| [slack-notifier](https://github.com/h13/apps-script-slack-notifier)                 | 時限トリガー | スプレッドシートの新規行を Slack Bot Token 経由で通知                            |

各リポジトリが「1 リポ = 1 機能」パターンを CI/CD・テスト・デプロイ付きで実演しています。

## FAQ

### なぜモノレポではなく 1 リポ 1 機能？

Apps Script プロジェクトは基本的に小さく自己完結した自動化です。モノレポはワークスペースツーリングや選択的デプロイなど、このスケールでは割に合わない複雑さを持ち込みます。リポを分けることで、独立した CI/CD、明確なオーナーシップ、シンプルなメンタルモデルが得られます。Template Sync と Renovate がメンテナンスのオーバーヘッドを吸収します。

### なぜデフォルトでカバレッジ 80%？

小さく焦点の絞られた Apps Script 関数であれば、高いカバレッジは現実的に達成可能で、本番に届く前に微妙なバグを捕捉します。80% は採用障壁を低く保ちつつ、意味のある品質ゲートとして機能します。スコープが小さなプロジェクト（関数 5〜10 個）では、`jest.config.json` で 100% への引き上げを検討してください。

## ライセンス

[MIT](LICENSE)
