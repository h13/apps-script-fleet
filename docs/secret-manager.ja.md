# Secret Manager + Workload Identity Federation による clasp 認証情報管理

[English](secret-manager.md)

フリートの認証情報アーキテクチャの single source of truth です。従来の「org
secret + パスワードマネージャー」による `CLASPRC_JSON` 配布を置き換えます。

## アーキテクチャ

**clasp の認証そのものは変わりません。** clasp は今後も `clasp login` が生成する
`~/.clasprc.json`(ユーザー OAuth リフレッシュトークン)を使います — Apps
Script API はスクリプトの push/deploy にサービスアカウントを許可していないため、
GCP ネイティブ認証への置き換えは不可能です。変わるのはトークンの**保管場所**
(Secret Manager)と**配送経路**(CI は WIF、開発者は個人 gcloud)だけです。

認証は二段構えになります:

1. **Secret Manager から `.clasprc.json` を取り出すための認証** — WIF(CI)/
   個人 gcloud(開発者)。IAM によるスコープ制御・監査ログ・ローテーションが
   効くのはこの層です。
2. **clasp が Apps Script へデプロイするための認証** — 取り出した `.clasprc.json`
   (従来どおり・据え置き)。

すべて中央集約されており、**リポ単位のセットアップ作業はゼロ**です:

| リソース | 個数 | スコープ |
| --- | --- | --- |
| Secret `clasp-credentials` | 1 | 中央 GCP プロジェクト。CI は常に `latest` を読む |
| WIF プール `apps-script-fleet` | 1 | 配下にプロバイダ `github` + `gitlab` |
| IAM バインディング | org/group 単位 | `principalSet://…/attribute.repository_owner/<org>`(GitHub)/ `attribute.namespace_path/<group>`(GitLab) |
| CI 変数 `GCP_WIF_PROVIDER`, `CLASPRC_SECRET` | org/group レベル | 全リポに自動継承 |

**直接 WIF(サービスアカウント偽装なし)** を採用しています。Secret Manager は
フェデレーテッドトークンを直接受け付けるため、プールの `principalSet://` に
`roles/secretmanager.secretAccessor` を直付与でき、中間サービスアカウントが
不要です。監査ログにはアクセスごとに `attribute.repository` / `project_path`
が記録されます。

### デュアルモード規則(両 CI プラットフォーム共通)

- `GCP_WIF_PROVIDER` が設定済み → Secret Manager 経路。取得失敗は**ジョブ失敗**
  — legacy secret へのサイレントフォールバックはしません。
- `GCP_WIF_PROVIDER` 未設定 → legacy `CLASPRC_JSON`(エアギャップ GitLab 用に
  存続)。
- どちらも無し → 明示エラー。

## デプロイ ID の運用モード: CI-only / Permissive

このフリートのセキュリティ境界はただ1箇所 — **誰が共有トークンを読めるか**
(`roles/secretmanager.secretAccessor` の IAM)です。次の2モードから明示的に
選択してください。どちらも一級のサポート対象構成です:

| | **CI-only(推奨)** | **Permissive** |
| --- | --- | --- |
| secret を読める主体 | **GitHub**: `main` 上の `cd.yml`(`workflow_run` 起動)から実行された deploy 環境ジョブのみ。**GitLab**: 保護 ref 上の deploy 環境ジョブのみ。 | org/group 内の全ワークフロー + 開発者 Google グループ。 |
| 共有 ID での手元デプロイ | 不可。開発は個人 sandbox で: `./scripts/init-sandbox.sh`(README 参照)。 | `./scripts/fetch-clasp-credentials.sh` 後、従来どおり clasp。 |
| レビューのバイパス | デプロイはブランチ保護されたマージを経た、レビュー済み `cd.yml` 経由のみ。 | 開発者は CI もレビューも経ずに手元から何でもデプロイできる。 |
| 監査粒度 | 「誰が何をデプロイしたか」= PR / パイプライン履歴。secret アクセスログには CI プリンシパルのみ(リポ・環境単位)。 | Secret Manager は取得までは記録するが、その後トークンが手元で何をしたかは見えない。 |
| 緊急デプロイ | CI 経由(revert / roll-forward のマージ)。 | 手元から可能。 |
| セットアップ | 基本セットアップ(§1〜7)**+ 下記の必須要件4つ**。WIF 必須。 | 基本セットアップ(§1〜7)そのまま。 |

Permissive はこのテンプレの歴史的デフォルトで、今後もサポートされます —
開発者全員が実質管理者の小規模チームなら合理的な選択です。「本番デプロイは
必ずレビューを通る」を慣習ではなく**保証**にしたいなら CI-only を選んで
ください。

### CI-only モード: 必須要件

4つすべてが必須です — それぞれが実在するバイパス経路を塞ぎます。(1) は
§3a/§3b のプロバイダ条件と §4 の付与を置き換え、(3)(4) は gcloud コマンド
ではなく組織側の前提条件です。

#### 1. WIF プロバイダをレビュー済み CD ワークフローに限定

GitHub。`workflow_run` 起動のジョブは常にデフォルトブランチの `cd.yml` 定義を
実行するため、`workflow_ref` を `main` に固定すれば「レビュー済みの定義」を
意味します。さらに `environment` クレームで deploy ジョブに絞ります:

```bash
gcloud iam workload-identity-pools providers update-oidc github \
  --location=global --workload-identity-pool=apps-script-fleet \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner,attribute.environment=assertion.environment" \
  --attribute-condition="assertion.repository_owner == '${ORG}' && assertion.event_name == 'workflow_run' && assertion.workflow_ref.endsWith('/.github/workflows/cd.yml@refs/heads/main') && assertion.environment in ['development', 'production']"
```

GitLab。`workflow_run` に相当する仕組みは無いため、「レビュー済み定義」の
保証は `ref` の `dev` / `main` 固定 + `ref_protected`(要件 3 と組み合わせる
ことで保護 ref = レビュー済みマージのみ)+ `environment` クレームで構成
します。ref の固定が重要なのは、プロジェクトの Maintainer は**任意の**
ブランチを protected にできるため: `ref_protected` だけでは、group 内の
どのプロジェクトの Maintainer でも自分で保護したブランチからトークンを
取得できてしまい、group レベルで `dev` / `main` を保護してもこの経路は
塞げません:

```bash
gcloud iam workload-identity-pools providers update-oidc gitlab \
  --location=global --workload-identity-pool=apps-script-fleet \
  --attribute-mapping="google.subject=assertion.sub,attribute.project_path=assertion.project_path,attribute.namespace_path=assertion.namespace_path,attribute.environment=assertion.environment" \
  --attribute-condition="(assertion.namespace_path == '${GROUP}' || assertion.namespace_path.startsWith('${GROUP}/')) && assertion.ref_type == 'branch' && assertion.ref in ['dev', 'main'] && assertion.ref_protected == 'true' && assertion.environment in ['development', 'production']"
```

(GitLab の `ref` claim はブランチ名そのもの — `refs/heads/` プレフィックスは
付きません。)

`secretAccessor` は org/group 属性ではなく `environment` 属性に付与します
(§4 のバインディングを置き換えます — 既存のものがあれば削除):

```bash
POOL="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/apps-script-fleet"
for e in development production; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --role=roles/secretmanager.secretAccessor --condition=None \
    --member="principalSet://iam.googleapis.com/${POOL}/attribute.environment/${e}"
done
```

attribute condition がプールの発行する全トークンを既にフィルタしているため、
environment 単位の付与は多層防御です: 将来プロバイダ設定を誤っても、それ
単独で org 全体へのアクセスが静かに復活することはありません。

#### 2. 両 environment の deployment branch policy

branch policy が無いと、**任意の**ブランチ上のワークフローが
`environment: production` を宣言して、そのクレーム入り OIDC トークンを
入手できてしまいます。

- **GitHub**: `workflow_run` 起動のジョブはデフォルトブランチを基準に評価
  されるため、`development` / `production` **両方とも許可ブランチを `main`
  のみ**にします(dev / prod の区別は `cd.yml` 内の `head_branch` 判定と
  environment 名で行う — 現行どおり・変更なし)。
- **GitLab**: 従来どおり protected environments。

GitHub では `./scripts/configure-environments.sh --branch-policy` が両
environment のデプロイブランチを `main` のみに制限します。GitLab ではこの
フラグは何も設定しないため、protected branches(`dev`/`main`)と protected
environments で制限してください — 後者は `--development-reviewers` /
`--production-reviewers` を渡すとスクリプトが作成します(GitLab Premium)。

#### 3. `dev` / `main` のブランチ保護を org 全体で強制

WIF プロバイダは org/group 全体を信頼します。org 全体の保護が無いと、フリート
内外を問わず org 内のどのリポでも、自分の `main` に `cd.yml` を直 push して
要件 1 を満たせてしまいます。`dev` / `main` の PR 必須保護を **org 全体の
ルールセット**(GitHub)/ group レベルの保護ブランチ(GitLab)で強制して
ください。org ルールセットが難しい場合は、代わりにプロバイダの信頼範囲を
fleet 専用 org/group に限定します
(`assertion.repository_owner == '<fleet専用org>'`)。

なお `cd.yml` は `head_branch` のコードを checkout するため、dev で**デプロイ
されるコード**を守るのは `dev` 自身のブランチ保護です。

#### 4. WIF 必須

legacy の `CLASPRC_JSON` org secret は org 内の任意リポの任意ワークフローから
読め、上記の条件を一切表現できません。したがって CI-only モードは Secret
Manager + WIF 経路が必須です。legacy 経路はエアギャップ環境の Permissive
構成にのみ残してください。

> **実機検証が未了**([h13/apps-script-fleet#212](https://github.com/h13/apps-script-fleet/issues/212)
> で追跡):`workflow_run`
> 起動ジョブの `workflow_ref` / `event_name` / `environment` クレームと、
> deployment branch policy の評価 ref が `main` になる挙動は GitHub の
> ドキュメントどおりですが、実トークンでの確認はまだです。境界に依存する
> 前に下記の検証を実施してください。

### CI-only 境界の検証

**成功すべきもの** — 既存の `cd.yml`(`workflow_run` 起動):

1. `dev` への任意の変更のマージ → CI → CD の `development` ジョブが secret を
   取得してデプロイできる。
2. `dev` を `main` にマージ → CD の `production` ジョブが secret を取得して
   デプロイできる。

**失敗すべきもの** — 以下はすべて拒否されること(STS 403 "rejected by the
attribute condition"、またはトークン発行前にブロック):

1. フリートリポの**フィーチャーブランチ**上のワークフローが、フリートの
   プロバイダで `google-github-actions/auth` を呼ぶ(`environment` 無し)。
2. 同じワークフローがフィーチャーブランチで `environment: development` /
   `production` を宣言 — deployment branch policy(要件 2)により、トークン
   発行前にブロックされる。
3. フィーチャーブランチ上の `on: push` + `environment: production` の
   ワークフロー — 要件 2 でブロック。policy が無くても
   `event_name == 'workflow_run'` で拒否される。
4. **フィーチャーブランチで改変した `cd.yml`** — `workflow_run` は常に
   `main` の定義を実行するため、改変は特権コンテキストでは動かない。改変版を
   直接トリガーしても `event_name` / `workflow_ref` で拒否される。
5. 同じ org の**フリート外リポ**のワークフローが、未作成の `production`
   environment を宣言する(environment は初回使用時に自動作成される)。
   これこそ要件 3 が塞ぐバイパス: org 全体の PR 必須ルールセットがあれば
   レビュー無しで `main` に `cd.yml` を置けない。要件 3 が無いとこのケースは
   **成功してしまう** — その場合は検証失敗として扱うこと。

GitLab 版: 非保護 ref 上のジョブ(`environment` の有無を問わず)は
`ref_protected` で失敗し、保護 ref 上でも `environment:` 無しのジョブは
`environment` 条件で失敗すること。さらに **`dev` / `main` 以外の保護
ブランチ**上で `environment: production` を宣言したジョブは `ref` 条件で
失敗すること。

## 一度きりの組織セットアップ

コマンドはすべて中央 GCP プロジェクト(Cloud Logging / `clasp run` と同じもの)
に対して実行します。課金の有効化が前提です。

```bash
PROJECT_ID=your-central-project        # 英数字のプロジェクト ID
ORG=your-github-org                    # GitHub organization
GROUP=your-gitlab-group                # GitLab トップレベルグループ
GITLAB_URL=https://gitlab.example.com  # または https://gitlab.com
gcloud config set project "$PROJECT_ID"
PROJECT_NUMBER=$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')

# 0. API の有効化(cloudresourcemanager は GitHub Action がプロジェクト解決に
#    使用 — 無いと secret 取得が実行時に失敗する)
gcloud services enable secretmanager.googleapis.com sts.googleapis.com \
  iam.googleapis.com cloudresourcemanager.googleapis.com
```

### 1. secret の作成

デプロイ専用 Google アカウント(例: `apps-script-deploy@yourcompany.com`)で:

まずそのアカウントの **Apps Script API** を
[script.google.com/home/usersettings](https://script.google.com/home/usersettings)
で有効化します — アカウント単位の設定で、無効のままだと `clasp create`/`push`
が `User has not enabled the Apps Script API` で失敗します(反映まで数分
かかる場合あり)。

```bash
npx @google/clasp login            # ~/.clasprc.json を生成

# 格納前にアカウントを検証する — このファイルがフリート全体のデプロイ主体を
# 決める。過去の作業で残った古い ~/.clasprc.json を誤って格納しやすい:
node -e 'const rc=JSON.parse(require("fs").readFileSync(process.env.HOME+"/.clasprc.json","utf8"));const t=rc.tokens?.default??{client_id:rc.oauth2ClientSettings?.clientId,client_secret:rc.oauth2ClientSettings?.clientSecret,refresh_token:rc.token?.refresh_token};fetch("https://oauth2.googleapis.com/token",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:new URLSearchParams({client_id:t.client_id,client_secret:t.client_secret,refresh_token:t.refresh_token,grant_type:"refresh_token"})}).then(r=>r.json()).then(x=>fetch("https://www.googleapis.com/drive/v3/about?fields=user(emailAddress)",{headers:{Authorization:"Bearer "+x.access_token}})).then(r=>r.json()).then(w=>console.log("deploy account:",w.user?.emailAddress))'

gcloud secrets create clasp-credentials --replication-policy=automatic
gcloud secrets versions add clasp-credentials --data-file="$HOME/.clasprc.json"
```

> 組織ポリシー `constraints/gcp.resourceLocations` が有効な組織では、
> `automatic`(global)レプリケーションは `FAILED_PRECONDITION` で拒否され
> ます。許可リージョンにレプリカを固定してください — リソース名・アクセス
> パス・IAM は変わりません:
>
> ```bash
> gcloud secrets create clasp-credentials \
>   --replication-policy=user-managed --locations=asia-northeast1
> ```

### 2. WIF プールの作成

```bash
gcloud iam workload-identity-pools create apps-script-fleet \
  --location=global --display-name="Apps Script Fleet CI"
```

### 3a. GitHub プロバイダ

attribute condition は**必須**です: `token.actions.githubusercontent.com` は
全 GitHub org が共有するマルチテナント issuer のためです。

```bash
gcloud iam workload-identity-pools providers create-oidc github \
  --location=global --workload-identity-pool=apps-script-fleet \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.repository_owner=assertion.repository_owner" \
  --attribute-condition="assertion.repository_owner == '${ORG}'"
```

> この org 限定のみの条件は **Permissive モード**向けです。CI-only モードでは
> [CI-only モード: 必須要件](#ci-only-モード-必須要件)の、より厳しい条件を
> 使ってください。

### 3b. GitLab プロバイダ

```bash
gcloud iam workload-identity-pools providers create-oidc gitlab \
  --location=global --workload-identity-pool=apps-script-fleet \
  --issuer-uri="${GITLAB_URL}" \
  --allowed-audiences="${GITLAB_URL}" \
  --attribute-mapping="google.subject=assertion.sub,attribute.project_path=assertion.project_path,attribute.namespace_path=assertion.namespace_path" \
  --attribute-condition="assertion.namespace_path == '${GROUP}' || assertion.namespace_path.startsWith('${GROUP}/')"
```

`--allowed-audiences` は CI の JWT の `aud` と一致する必要があります。テンプレは
`$CI_SERVER_URL`(スキーム込み・末尾スラッシュ無し)を設定します。

### 4. CI へのアクセス付与(org/group 単位 — Permissive モード)

CI-only モードでは代わりに `environment` 属性へ付与します —
[CI-only モード: 必須要件](#ci-only-モード-必須要件)を参照。

secret リソースではなく、**プロジェクトレベル**で付与します:

```bash
POOL="projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/apps-script-fleet"

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --role=roles/secretmanager.secretAccessor --condition=None \
  --member="principalSet://iam.googleapis.com/${POOL}/attribute.repository_owner/${ORG}"

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --role=roles/secretmanager.secretAccessor --condition=None \
  --member="principalSet://iam.googleapis.com/${POOL}/attribute.namespace_path/${GROUP}"
```

> **フィールドノート — なぜプロジェクトレベルか:** `principalSet://` への
> `secretAccessor` を secret 単体に付与(`gcloud secrets
> add-iam-policy-binding`)した場合、バインディングから30分以上経過しても
> フェデレーテッド CI プリンシパルに対して `PERMISSION_DENIED` が返り続ける
> 事象を実環境で確認しました。同じメンバーをプロジェクトレベルで付与すると
> 数分で有効になります。中央プロジェクトはフリートの secret 専用なので、
> プロジェクトレベル付与でも実質的なアクセス範囲は広がりません — ただし
> 将来このプロジェクトに無関係な secret を追加する場合は、この判断を再検討
> してください。
>
> また、`principalSet://` の IAM 変更は反映まで数分かかることがあります。
> 直後の初回 CI 実行での `PERMISSION_DENIED` は「待ってリトライ」で解決する
> ことが多いです。

### 5. 人間へのアクセス付与

**CI-only モード(推奨)**: 開発者グループには付与**しません**。`init.sh` と
ローテーションを担う管理者のみに、個人単位か少人数の管理者グループで付与
します:

```bash
gcloud secrets add-iam-policy-binding clasp-credentials \
  --role=roles/secretmanager.secretAccessor \
  --member="user:fleet-admin@yourcompany.com"   # または group:apps-script-admins@…
```

**Permissive モード**: 開発者グループに付与します — 全員が共有 ID で手元から
デプロイできるようになります:

```bash
gcloud secrets add-iam-policy-binding clasp-credentials \
  --role=roles/secretmanager.secretAccessor \
  --member="group:apps-script-developers@yourcompany.com"
```

### 6. Data Access 監査ログの有効化

**デフォルト OFF・課金対象**です — アクセス単位の監査証跡が必要なら必須。
[IAM → 監査ログ](https://console.cloud.google.com/iam-admin/audit)で
**Secret Manager API** の **Data Read** を有効化するか、スクリプトで
(既存の audit 設定を壊さずに `DATA_READ` をマージします):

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

以後、すべての `AccessSecretVersion` がフェデレーテッドプリンシパル付きで
Cloud Logging に記録されます — `attribute.repository`(GitHub)/
`project_path`(GitLab)を含むため、org 一括付与のままでもリポ単位で追跡
できます。

### 7. CI 変数の設定(org/group レベル、両プラットフォーム同名)

| 変数 | 値 |
| --- | --- |
| `GCP_WIF_PROVIDER` | `projects/<PROJECT_NUMBER>/locations/global/workloadIdentityPools/apps-script-fleet/providers/github`(GitHub)/ `…/providers/gitlab`(GitLab) |
| `CLASPRC_SECRET` | `projects/<PROJECT_ID>/secrets/clasp-credentials` |

- **GitHub**: Organization → Settings → Actions → Variables(secret ではなく
  variable — 秘密情報ではないため)。CLI の場合は `admin:org` スコープが必要
  です(403 が出たら先に `gh auth refresh -h github.com -s admin:org`):

  ```bash
  gh variable set GCP_WIF_PROVIDER --org "$ORG" --visibility all \
    --body "projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/apps-script-fleet/providers/github"
  gh variable set CLASPRC_SECRET --org "$ORG" --visibility all \
    --body "projects/${PROJECT_ID}/secrets/clasp-credentials"
  ```

  環境変数 `GH_TOKEN` が設定されているとそちらが優先され、`gh auth refresh`
  も新スコープも効きません — その場合はコマンドに `env -u GH_TOKEN` を
  前置してください。

  個人アカウント(org なし)の場合はリポジトリ変数として設定します。
- **GitLab**: Group → Settings → CI/CD → Variables。**unprotected** で設定して
  ください: protected にすると `dev` パイプラインから見えず、dev デプロイが
  気づかないうちに legacy モードに落ちます。

## 開発者のアクセス

**Permissive モード**(と CI-only モードの管理者)向けです。CI-only モード
では開発者は共有トークンを取得しません — 日常の開発は個人 sandbox で行います:
`./scripts/init-sandbox.sh`(README 参照)。

```bash
gcloud auth login          # 個人アカウント、マシンごとに1回
./scripts/fetch-clasp-credentials.sh
```

- `~/.clasprc.json` は `$HOME` 配置なので、1回の取得で**マシン上の全リポ**を
  カバーします。
- スクリプトは冪等です: ファイルが存在すれば `--force` なしでは何もしません
  (ローテーション後は `--force` で再取得)。
- GCP プロジェクトは `--project` → `$CLASP_SECRET_PROJECT` →
  `.clasp-dev.json` / `.clasp.json` の `projectId` の順で解決されます。
- オフボーディング = Google グループから外すだけ。次のローテーション後は
  手元のコピーも無効になります。

## ローテーション

旧方式では不可能でしたが、今後は定常運用です:

1. デプロイ用アカウントで再度 `clasp login` →
   `gcloud secrets versions add clasp-credentials --data-file="$HOME/.clasprc.json"`。
   CI は `latest` 参照なので即時反映 — リポ側の作業はゼロ。
   実行前に §1 のアカウント検証ワンライナーを必ず実行すること — この同じ
   フローは**デプロイアカウントの交換**にも使われるため、マシンに残った
   別アカウントの `~/.clasprc.json` を格納するとフリートのデプロイ主体が
   静かに変わってしまいます。
2. 任意リポの dev デプロイで検証。
3. `gcloud secrets versions disable <old>` → 猶予期間の後
   `gcloud secrets versions destroy <old>`。
4. 開発者は `./scripts/fetch-clasp-credentials.sh --force` で再取得。

## 既存フリートの CLASPRC_JSON からの移行

1. 上記の一度きりのセットアップ(CI 変数含む)を完了する。旧 `cd.yml` は未知の
   変数を無視するため、先行設定は無害です。
2. template-sync の PR/MR で新しい `cd.yml` + スクリプトが行き渡るのを待つ
   (または手動 sync)。
3. 数リポで WIF 経由のデプロイを確認 — Audit Logs にフェデレーテッド
   プリンシパル付きの `AccessSecretVersion` が出ること。
4. org secret / group variable の `CLASPRC_JSON` とパスワードマネージャーの
   エントリを削除。`publish.yml` の `secrets: inherit` による露出も同時に
   消滅します。

## ハードニング: リポ単位付与(オプション)

org/group 一括の `principalSet` の代わりに、リポ単位で付与できます(§4 の
フィールドノートのとおり、こちらもプロジェクトレベルで):

```bash
# GitHub — 特定リポのみ
--member="principalSet://iam.googleapis.com/${POOL}/attribute.repository/${ORG}/critical-repo"
# GitLab — 特定プロジェクトのみ
--member="principalSet://iam.googleapis.com/${POOL}/attribute.project_path/${GROUP}/critical-repo"
```

トレードオフ: 新リポごとに明示的な IAM 付与が必要になります。GitHub では
`sub = repo:ORG/REPO:environment:production` で deployment environment に
ピン留めもできますが、このテンプレは `workflow_run` トリガーでデプロイするため
`ref` ベースの条件は不安定です — `repository` / `environment` クレームを
使ってください。

## スコープの限界(既知の制約)

取り出した `.clasprc.json` は依然としてフリート内の**すべての** Apps Script プロジェクト
を操作できるユーザー OAuth トークンです。この移行で改善されるのは配布・保管・
失効・監査であり、トークン自体の爆発半径ではありません(Apps Script API の
制約上、不可避です)。

## トラブルシューティング

| 症状 | 原因の見立て |
| --- | --- |
| STS 403 `unable to acquire impersonated credentials` / `The given credential is rejected by the attribute condition` | プロバイダの `--attribute-condition` 不一致(org/group 違い)、または JWT の `aud` が `--allowed-audiences` と不一致。JWT の `aud` = `$CI_SERVER_URL`(スキーム込み・末尾スラッシュ無し)。 |
| STS 400 `Invalid value for "audience"` | STS リクエストの `audience` は `//iam.googleapis.com/projects/<NUM>/…/providers/<name>` — **`https:` プレフィックス無し**、プロジェクト**番号**を使う。 |
| STS 400 `mapped attribute google.subject exceeds the 127 bytes limit` | JWT の `sub` が長すぎる(深くネストした GitLab group、長い GitHub repo/environment 名)。`google.subject` を短いクレームに再マップする(例: GitLab は `assertion.project_path`)— IAM は attribute にバインドしているため他は変更不要。 |
| `secrets create` が `FAILED_PRECONDITION`(`constraints/gcp.resourceLocations`) | 組織ポリシーが global レプリケーションを禁止。`--replication-policy=user-managed --locations=<許可リージョン>` で作成(許可リージョンは `gcloud org-policies describe gcp.resourceLocations --project=… --effective` で確認)。 |
| CI の secret 取得時に `cloud Resource Manager API has not been used in project …` | 中央プロジェクトで `cloudresourcemanager.googleapis.com` を有効化 — `get-secretmanager-secrets` がプロジェクト解決に使用。 |
| Secret Manager 403 `PERMISSION_DENIED`(CI)— セットアップ直後 | `principalSet` の IAM バインディングは反映に数分かかる。2〜5分待ってリトライしてから疑うこと。 |
| Secret Manager 403 `PERMISSION_DENIED`(CI)— 継続する場合 | `principalSet` バインディングの欠落・誤り(attribute 名 `repository_owner` / `namespace_path` と値を確認)、**または secret 単体への付与になっている — プロジェクトレベルに移す**(実環境で検証済み、§4 参照)。 |
| `PERMISSION_DENIED`(開発者) | 開発者 Google グループに未所属、またはグループに `secretAccessor` が無い。 |
| スクリプトの所有者が意図しないアカウントになっている | マシンに残っていた古い `~/.clasprc.json` から secret を格納したのが原因。スクリプトの所有権はドメイン跨ぎで移管できず、clasp トークンではゴミ箱送りすらできない(`drive.file` スコープ + スクリプトは Apps Script API 経由作成のため「アプリのファイル」扱いにならない)。対処: 正しいアカウントで `clasp login` → secret をローテーション → 各リポで `init.sh` 再実行 → 孤児スクリプトは旧所有者が手動削除。 |
| GitLab ジョブが script 前に `id_tokens` エラーで失敗 | GitLab < 16.1(`aud` の変数展開)または < 15.7(`id_tokens` 自体)。アップグレードするか、旧テンプレ + legacy モードを継続。 |
| GitLab で `main` は WIF が通るが `dev` で失敗 | `GCP_WIF_PROVIDER` / `CLASPRC_SECRET` が **protected** 変数になっている。unprotected に変更。 |
| エアギャップ GitLab | WIF は `sts.googleapis.com` + `secretmanager.googleapis.com` への egress が必要。legacy `CLASPRC_JSON` を継続使用。 |
