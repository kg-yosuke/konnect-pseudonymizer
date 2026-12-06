# konnect-pseudonymizer

Kong AI Gateway のカスタムポリシーです。データプレーンが Konnect Analytics に送る記録のうち、利用者を特定できる値を仮名にします。HTTP Log などの外部のログには、元の値を残します。

> [!WARNING]
> これは Kong の製品ではありません。Kong のサポートの対象外です。ご自身の責任で使ってください。本番で使う前に、ご自身の環境で動作を確認してください。

## 目次

- [できること](#できること)
- [Konnect に送られる項目と、このポリシーの効果](#konnect-に送られる項目とこのポリシーの効果)
- [仕組み](#仕組み)
- [必要なもの](#必要なもの)
- [導入の手順](#導入の手順)
- [設定](#設定)
- [動作の確認](#動作の確認)
- [仮名から元の値を調べる](#仮名から元の値を調べる)
- [制約と注意](#制約と注意)
- [バージョン](#バージョン)

## できること

- Consumer の ID、credential の ID、OpenID Connect の利用者の ID（`sub` など）を仮名にする。
- MCP のセッション ID と tool 名を仮名にする。MCP の記録を丸ごと送らないこともできる。
- 送信元 IP を固定の値（既定は `0.0.0.0`）に置き換える。
- HTTP Log、OpenTelemetry などの外部のログには、元の値を残す。

同じ値は、いつも同じ仮名になります。そのため、Konnect で「利用者ごとの件数」や「tool ごとの件数」の分析を続けられます。

仮名は `p_` と、HMAC-SHA1(salt, 元の値) の先頭 16 文字（16 進数）からなります。例: `p_d15d3fff6bbf096a`（salt が `example-salt`、元の値が `example-consumer-id` のとき）

## Konnect に送られる項目と、このポリシーの効果

Kong AI Gateway 2.3.1 のデータプレーンのコードで、送られる項目を確認しました。

| 項目 | Konnect に送られる値 | このポリシーを使ったとき |
|---|---|---|
| Consumer の名前（username、custom_id） | 送られない | 対応は不要 |
| Consumer の ID | `consumer.id` | 仮名になる |
| credential の ID / OIDC の利用者の ID | `auth.id` | 仮名になる |
| 送信元 IP | `client_ip` | 固定の値になる |
| MCP のセッション ID | `ai_mcp.mcp_session_id` | 仮名になる（`drop` で送らない） |
| tool 名 | `ai_mcp.rpc[].tool_name` | 仮名になる（`drop` で送らない） |
| Consumer Group | `consumer_groups[].id`（ID だけ） | 変えられない |
| User-Agent | `request.header_user_agent` | 変えられない |
| Kong Identity の principal | `principal.id`、`principal.groups[].id` | 変えられない |

補足:

- **変えられない項目:** Consumer Group、User-Agent、principal は、データプレーンがリクエストの状態から直接読みます。このため、カスタムポリシーでは変えられません。
- **Consumer Group:** 送られるのは ID だけで、名前は送られません。ただし、Konnect の画面は ID から名前を表示します。意味のない名前を付ける運用が有効です。
- **principal:** Kong Identity の principal を使う構成（OpenID Connect の `principals` の設定）でだけ送られます。
- **OpenID Connect:** Consumer に対応づけない場合、`consumer.id` は空です。利用者の ID は `auth.id` で送られます。

## 仕組み

```
リクエスト
  │
  ├─ access         認証（key-auth / OpenID Connect）、上流への転送
  │
  ├─ body_filter    レスポンスの最後に、このポリシーが記録の値を仮名に置き換える
  │                 （AI MCP Server（優先度 820）が MCP の記録を書いた後）
  │
  └─ log
       ├─ 最初に   データプレーンが Konnect Analytics に記録を送る  … 仮名
       ├─ 次に     このポリシー（優先度 500）が記録を元の値に戻す
       └─ その後   HTTP Log（12）、OpenTelemetry（14）が記録を送る … 元の値
```

- データプレーンは、log フェーズの最初に Konnect に送る記録を作ります。この処理は、どのポリシーの log の処理よりも先に動きます。そのため、このポリシーは body_filter で値を置き換えます。
- `restore_for_log_policies: false` にすると、元の値に戻しません。外部のログも仮名になります。

## 必要なもの

- Kong AI Gateway 2.3.x（Konnect）。2.3.1 で確認しました。
- データプレーンの環境変数:
  - `KONG_CUSTOM_PLUGIN_STREAMING_ENABLED=true`（カスタムポリシーを Konnect から配る）
  - `KONG_UNTRUSTED_LUA=on`（このポリシーは `ngx.ctx` を使うため）
- salt を渡す Vault（環境変数、Konnect の Config Store など）。
- 登録の方法に合わせて、kongctl（1.29.0 で確認）、または curl と jq。

## 導入の手順

### 1. データプレーンの環境変数を設定する

```bash
KONG_CUSTOM_PLUGIN_STREAMING_ENABLED=true
KONG_UNTRUSTED_LUA=on
```

設定を変えたら、データプレーンを再起動します。

### 2. salt を用意する

salt は、仮名を作る鍵です。十分に長いランダムな値にします。

```bash
openssl rand -hex 32
```

salt は、ポリシーの設定に平文で書かないでください。Vault の参照で渡します。

**例 A: 環境変数で渡す**

データプレーンに環境変数を設定します。

```bash
KONNECT_PSEUDO_SALT=<作った値>
```

ポリシーの設定では、次のように参照します。

```yaml
salt: "{vault://env/konnect-pseudo-salt}"
```

**例 B: Konnect の Config Store で渡す**

Config Store に値を登録し、その Vault の prefix とキーで参照します。

```yaml
salt: "{vault://<vault-prefix>/<key>}"
```

データプレーンが複数ある場合は、すべてに同じ salt を渡してください。salt が違うと、同じ値でも仮名が変わります。

### 3. カスタムポリシーとポリシーを登録する

**kongctl を使う場合**

[`examples/kongctl.yaml`](examples/kongctl.yaml) の `<...>` を環境に合わせて置き換えます。次に、リポジトリの最上位のフォルダーで、変更の内容を確認してから反映します。

```bash
kongctl plan --mode apply -f examples/kongctl.yaml --base-dir .
```

```bash
kongctl apply -f examples/kongctl.yaml --base-dir .
```

- `--base-dir .` は必須です。kongctl は、既定では YAML のあるフォルダー（`examples/`）の外のファイルを `!file` で読めません。
- 指定した名前の AI Gateway がない場合、kongctl は AI Gateway を新しく作ります。既存の AI Gateway に追加するときは、`plan` の結果で、AI Gateway が `CREATE` になっていないことを確認してください。

**Konnect の API を使う場合**

[`examples/api.sh`](examples/api.sh) を使います。

```bash
export KONNECT_TOKEN=<Personal Access Token>
export KONNECT_REGION=us
export AI_GATEWAY_ID=<AI Gateway の ID>
./examples/api.sh
```

どちらの例も、ポリシーを `global: true` で登録します。すべての通信に適用されます。

### 4. 動作を確認する

「[動作の確認](#動作の確認)」を参照してください。

## 設定

| 項目 | 既定値 | 内容 |
|---|---|---|
| `salt` | （必須） | 仮名を作る鍵。Vault の参照（`{vault://...}`）で渡す。 |
| `consumer` | `true` | Consumer の ID、credential の ID、OIDC の利用者の ID を仮名にする。 |
| `client_ip` | `true` | 送信元 IP を置き換える。 |
| `client_ip_replacement` | `0.0.0.0` | 置き換えた後の値。 |
| `mcp_mode` | `pseudonymize` | MCP の記録の扱い。下の表を参照。 |
| `restore_for_log_policies` | `true` | 外部のログ（HTTP Log など）に元の値を残す。 |

`mcp_mode` の値:

| 値 | 動き |
|---|---|
| `keep` | そのまま送る。 |
| `pseudonymize` | セッション ID と tool 名を仮名にする。 |
| `drop` | MCP の記録（`ai_mcp`）を Konnect に送らない。Konnect で MCP の利用状況は分析できなくなる。 |

送信元 IP は、仮名ではなく固定の値に置き換えます。Konnect が IP の形式を前提にしている可能性があるためです。

## 動作の確認

1. HTTP Log のポリシーを、ログを受けられる場所に向けて追加します。
2. 認証が必要なルート、または MCP Server にリクエストを送ります。
3. 次の 2 つを比べます。
   - **Konnect Analytics:** Consumer、tool 名などが `p_...` の形で表示される。送信元 IP は `0.0.0.0` になる。
   - **HTTP Log:** 元の値が残っている（`restore_for_log_policies: true` の場合）。
4. データプレーンのログに `konnect-pseudonymizer:` で始まるエラーがないことを確認します。

## 仮名から元の値を調べる

仮名から元の値は計算できません。調べるときは、候補の値の仮名を同じ salt で計算し、照合します。

```bash
SALT=<salt の値>
VALUE=<候補の値（Consumer の ID、tool 名など）>
printf 'p_%s\n' "$(printf '%s' "$VALUE" | openssl dgst -sha1 -hmac "$SALT" | awk '{print $NF}' | cut -c1-16)"
```

## 制約と注意

- **サポート:** Kong の製品サポートの対象外です。保守は、利用者が担います。
- **内部の構造への依存:** このポリシーは、公開されていない内部の値を使います。
  - `ngx.ctx.serialize_values`: body_filter では `kong.log.serialize()` を使えないため、AI MCP Server の記録をここから読みます。
  - `ngx.ctx.INSTRUMENTATION_OIDC_CREDENTIAL`: OpenID Connect の利用者の ID を `auth.id` として仮名で送るために書き換えます。
  - Kong AI Gateway のバージョンを上げるたびに、動作を確認してください。
- **エラーのときの動き:** 処理は `pcall` で囲んでいます。エラーが起きても通信は止まりません。ただし、その記録は仮名にならないまま Konnect に送られます。エラーはデータプレーンのログに `konnect-pseudonymizer:` で出ます。
- **salt の管理:**
  - salt と元の値の候補があれば、仮名から元の値を推測できます。salt は秘密として扱ってください。
  - salt を変えると、仮名も変わります。変更の前後で、同じ利用者の記録はつながらなくなります。
- **`KONG_UNTRUSTED_LUA=on`:** 組織のセキュリティの基準で、許されるか確認してください。
- **性能:** リクエストごとに HMAC を数回計算します。本番規模の負荷では確認していません。
- **確認した構成:**
  - key-auth（Consumer、Consumer Group）
  - Entra ID の OpenID Connect（Consumer なし、Kong Identity の principal あり / なし）と Token Vault、リモートの MCP サーバー

## バージョン

| バージョン | 内容 |
|---|---|
| 0.2.0 | OpenID Connect で認証したとき、`auth.id` を仮名で送る。0.1.0 では `auth.id` と `auth.type` が空で送られた。 |
| 0.1.0 | 最初の版。 |
