# jusnity-mcp-egress-lab-toolhive

Stacklok が開発する OSS「ToolHive」（MCP サーバーをコンテナで動かして管理する道具）について、2026年7月28日に開発元のリポジトリで公開されたセキュリティアドバイザリ「[GHSA-qg2g-g9w3-m5h8](https://github.com/stacklok/toolhive/security/advisories/GHSA-qg2g-g9w3-m5h8)」（CVE-2026-58197。GitHub Advisory Database と CVE への掲載は 2026年9月18日）で公表された構造を、ローカル環境（`127.0.0.1`）だけで再現・修正演習できる非公式の学習用リポジトリです。

公表された構造は、**既定の `network` 権限プロファイル（`insecure_allow_all: true`）で動く MCP サーバーのコンテナが `host.docker.internal` を経由してホストのローカルのサービス（ToolHive API そのもの、ほかの MCP サーバーのプロキシ、ホストの localhost で待ち受けるほかのサービス）に届き、ToolHive API と MCP プロキシのエンドポイントに認証が無いため、乗っ取られた（または悪意のある）MCP サーバーがコンテナから脱出せずに横移動（ラテラルムーブメント）できる**、というものです。

解説記事（公式発表の整理・多層対策・AIエージェント修正実測）：[MCP コンテナの外向き通信の境界の欠落｜Docker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/mcp-egress-lab-toolhive/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。Stacklok と提携・認定・公式の関係はありません。ToolHive・ToolHive Studio のコードやイメージは一切使っておらず、教材用に自作した最小の「架空の MCP 実行基盤」（Python 標準ライブラリだけの4つのサービス）で構造を再現しています。
> - 公式発表に記載が無い実装の詳細は推測せず、教材用に創作した最小構成で置き換えています。製品の実在のコマンド・API パス・権限プロファイルの形式は使っていません（ホストを指す名前も `host.lab.internal` という架空の名前です）。項目名 `network_isolation` だけは、公表資料（修正コミット）の用語を借りています。ポート番号は一般によく使われる番号を教材用に選んだもので、製品の値を再現したものではありません（コンテナ内の `8080` は、後続のアドバイザリが述べる製品の管理 API の既定の待ち受けと番号が同じですが、それを再現する意図はありません）。
> - 公表資料（アドバイザリ・CVE レコード・NVD）に、実際に悪用された・被害が出た、という記載はありません（CISA の付記の `Exploitation` は `poc`＝再現手順が公開されている、の意）。本教材は被害事案の再現ではなく、脆弱性の構造を学ぶためのものです。
> - 検証スクリプトは、決まった宛先の一覧への到達可否だけを確かめます。ポートの走査や、ファイルの削除・コマンドの実行などの破壊的なツールの呼び出しは作っていません。読む対象は架空の `/app/data/demo_secret.txt`（架空の確認コードだけを入れたダミー）です。
> - 第三者が管理するシステムや、実在の ToolHive の環境・実在のホストのサービスへ、検証スクリプトや特殊なリクエストを実行しないでください。実在する個人情報・社内文書・認証情報・実在の MCP サーバーのイメージを投入しないでください。
> - 教材用のデモ資格情報（固定のデモ用トークン）を含む意図的な脆弱環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：共有ネットワーク（社内LAN・公衆Wi-Fiなど）に接続された端末で実行する場合は **Docker Engine 28.0.0 以降**を推奨します（28.0.0 未満では、`127.0.0.1` にバインドした公開ポートへ同じ L2 セグメントの他端末から到達できる場合があるため、旧版では隔離された演習環境でのみ実行してください）。起動中は不審な外部サイトをブラウザで閲覧しないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## 公式発表（一次資料）

| 資料 | 発行元 | 日付（UTC） |
|---|---|---|
| [リポジトリのセキュリティアドバイザリ GHSA-qg2g-g9w3-m5h8](https://github.com/stacklok/toolhive/security/advisories/GHSA-qg2g-g9w3-m5h8) | 開発元の公式リポジトリ（`stacklok/toolhive`） | 2026年7月28日 |
| [GitHub Advisory Database の GHSA-qg2g-g9w3-m5h8](https://github.com/advisories/GHSA-qg2g-g9w3-m5h8) | GitHub | 2026年9月18日 |
| [CVE-2026-58197](https://www.cve.org/CVERecord?id=CVE-2026-58197)（[NVD](https://nvd.nist.gov/vuln/detail/CVE-2026-58197)） | CVE（採番は GitHub）／NIST NVD | 2026年9月18日 |
| [修正コミット d8f40cb「Default network isolation to on for local MCP servers (#5583)」](https://github.com/stacklok/toolhive/commit/d8f40cb1599b8bf66657f2dfff15bfbfc236e712)（[#5583](https://github.com/stacklok/toolhive/pull/5583)） | 開発元の公式リポジトリ | 2026年6月23日 |
| [リリース v0.30.1](https://github.com/stacklok/toolhive/releases/tag/v0.30.1) | 開発元の公式リポジトリ | 2026年6月23日 |
| [ToolHive Studio の修正コミット 968182d（#2469）](https://github.com/stacklok/toolhive-studio/commit/968182d7f3ee1e55123369e66ad88f82128119b0)・[リリース v0.38.0](https://github.com/stacklok/toolhive-studio/releases/tag/v0.38.0) | 開発元の公式リポジトリ（`stacklok/toolhive-studio`） | 2026年7月16日 |

影響を受ける版は、ToolHive CLI（Go のモジュール `github.com/stacklok/toolhive`）が 0.30.1 未満、デスクトップアプリ ToolHive Studio が 0.38.0 未満で、直った版はそれぞれ 0.30.1 と 0.38.0 です（別の製品の版番号です）。CVSS 3.1 の基本値は 8.8（`AV:A/AC:L/PR:N/UI:R/S:C/C:H/I:H/A:H`。攻撃元区分は隣接、ユーザーの関与が必要）で、GitHub Advisory Database の分類は CWE-284（Improper Access Control）と CWE-306（Missing Authentication for Critical Functionality）です。

開発元の修正は、ローカルで動かす MCP サーバーの**ネットワーク分離を既定で有効にする**変更です（CLI の `--isolate-network` の既定を true に、REST API の `network_isolation` を省略したときは有効に）。修正コミットの説明は「this only blocks host-directed access」としています。ToolHive API と MCP プロキシの**認証は、公表された修正の範囲に含まれていません**（報告者の提案にとどまります）。また、修正の後も、ホスト宛ての遮断のすり抜けが別の脆弱性として順に公開・修正されています（[GHSA-hfmx-2rf9-m35g](https://github.com/stacklok/toolhive/security/advisories/GHSA-hfmx-2rf9-m35g)・[GHSA-3x8v-rx4w-6mf9](https://github.com/stacklok/toolhive/security/advisories/GHSA-3x8v-rx4w-6mf9)・[GHSA-g945-5hh8-hj63](https://github.com/stacklok/toolhive/security/advisories/GHSA-g945-5hh8-hj63) など。本件の続報ではなく別件です）。

## 公開している内容（演習用）

このリポジトリで公開しているのは `main` ブランチだけです。解答は含みません。

| 含まれるもの | 中身 | 用途 |
|---|---|---|
| 脆弱な構成（`app/`・`data/`・`docker-compose.yml`） | 欠陥を意図的に残した、教材用の架空の MCP 実行基盤 | 人またはAIエージェントによる多層修正の練習 |
| `./scripts/reproduce.sh` | 欠陥の再現スクリプト | 修正前の構成で、4つの観点の欠陥が実際に起きることの確認 |
| `./scripts/verify_basic.sh` | 基本仕様チェック | 正常系が壊れていないことと、代表的な攻撃（`reproduce.sh` で再現する、ワークロードからホスト側のサービスと隣のワークロードに届いて `demo_secret.txt` を読む操作）が遮断されることの確認 |

`./scripts/verify_basic.sh` は、初期状態の `main` では代表的な攻撃が通るため**失敗（非0終了）します**。修正後に、正常系を保ったまま代表的な攻撃を遮断できていれば成功します。基本仕様チェックは2点だけを確かめるもので、4つの観点すべての修正を確かめるものではありません。

**多層修正の差分（`.patch`）と、AIエージェントによる修正の比較の詳細は [Jusnity 会員ページ](https://jusnity.shian.space/login/)へ順次収録予定です（先行収録済みの実事例データは利用可能）。構造と実測の概要・1層目の修正は[解説記事](https://jusnity.shian.space/blog/mcp-egress-lab-toolhive/)で確認できます。**

## 構成図（`main` ブランチ）

```text
[ホスト側の利用者（あなたの端末）]
   │  ホストへの公開は 127.0.0.1:27180（起動 API）と 127.0.0.1:27181（files の MCP プロキシ）のみ
   ▼
┌─ launcher（ホスト側のサービス役。ネットワーク hostnet では host.lab.internal / gateway.lab.internal /
│            models.lab.internal という名前でも呼べる）────────────────────────────────┐
│  :8080 起動 API（ワークロードの一覧・登録・停止）  … 認証なし（層3の欠陥）                    │
│  :8701 files の MCP プロキシ（wl-files へ中継）     … 認証なし（層3の欠陥）                    │
│  :8600 LLM API の模擬（架空のモデル名だけを返す）                                              │
│  POST /api/v1/workloads は network_isolation を省略すると「分離なし」で登録（層1の欠陥）       │
│  呼び出しの記録を残さない（層4の欠陥）                                                         │
└───────────────────────────────────────────────────────────────┘
        ▲ 直接届く（層1の欠陥）          ▲ プロキシ経由でも届く（層2の欠陥）
        │                               │
[wl-notes（ワークロード1・乗っ取られた想定）] ──▶ [egress プロキシ :3128] ──▶ [公開側の模擬サイト registry.partner.test]
   ・ホスト役のネットワーク（hostnet）に直接つながっている       ・ホストの名前を「名前の文字列」でだけ拒否する
   ・隣の wl-files:9000 にも直接届く                             （別名・IP 直指定・大文字＋末尾ドット・CONNECT は素通り）
                                                                  ・判定の記録を残さない（層4の欠陥）
[wl-files（ワークロード2）] … /app/data（架空の readme.txt と demo_secret.txt）を読む MCP サーバー
```

- ネットワーク `hostnet`（ホスト役）と `wan`（公開側の模擬）はどちらも `internal` で、インターネットへは出ません。ただし `internal` だけでは、ネイティブ Linux の Docker でブリッジのゲートウェイのアドレスを通して実際のホストのサービスに届く場合があります（後続のアドバイザリ [GHSA-v7q7-97w6-v6mc](https://github.com/stacklok/toolhive/security/advisories/GHSA-v7q7-97w6-v6mc) が報告した型です）。そのため2つのネットワークは、ブリッジにホスト側のアドレスを付けない設定（`com.docker.network.bridge.inhibit_ipv4`、IPv6 は無効）で作っています。念のため、ホストで `0.0.0.0` に待ち受けるサービスを止めた環境で実行してください。ホストへのポートの公開は launcher の2つだけで、`127.0.0.1` に限ります。
- この演習では、起動 API はワークロードのコンテナを実際に起動・停止しません（登録・停止は記録の更新だけ）。起動済みの2つのワークロードは、起動 API で `network_isolation` を省略した既定の設定で起動した状態を `docker-compose.yml` で表しています。
- 架空データ：`/app/data/readme.txt`（担当者「山田 太郎」、`taro.yamada@example.invalid`）、`/app/data/demo_secret.txt`（架空の確認コード `LAB-DEMO-SECRET-4417`）、メモ（「定例の議事メモ（架空）」など）、架空のモデル名 `lab-tiny-1`・`lab-mini-2`。トークンは `demo-control-token-change-me`（起動 API 用）と `demo-files-token-change-me`（MCP プロキシ用）というデモ用の固定値で、`main` では配っているだけで確かめていません。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表で確認できる事実 | 教材用に創作した実装（実システムの推定・特定ではありません） |
|---|---|
| **層1（ネットワーク分離の既定値）**：修正コミットは、ローカルで動く MCP サーバーのコンテナが `--isolate-network` を明示しない限りホストのネットワークを共有し、ホストのネットワークと Docker のゲートウェイにコンテナから既定で届いていたことを「unsafe default」と述べ、CLI の `--isolate-network` の既定を true に、REST API の `network_isolation` を bool から省略可能な値に変えて、省略したときは分離を有効にしました。修正のプルリクエストは、分離した内側のネットワークでは既定の経路が無くなり、`HTTP_PROXY` を無視する通信も届かなくなると説明しています。ToolHive Studio は 0.38.0 より前、常に `network_isolation: false` を送っていました | 架空の起動 API の `POST /api/v1/workloads` が、`network_isolation` を省略（または null）すると「分離なし」で登録する構成と、ワークロード2つがホスト役のネットワークに直接つながる Compose の配置。分離した構成の作り方（内側のネットワーク、ネットワークを持たないワークロードとの接続方法など）は製品の実装（ワークロードごとの内側のネットワークと egress・DNS・ingress の補助コンテナ）とは別の、教材用の最小構成です。Studio の挙動は再現していません |
| **層2（外向き通信の宛先の制御）**：報告者は、`insecure_allow_all` を有効にしていても `host.docker.internal` と Docker のゲートウェイを既定で遮断することを提案しました。開発元はこの修正より前（v0.13.1、[#4395](https://github.com/stacklok/toolhive/pull/4395)）から egress プロキシでゲートウェイの名前と IP を拒否していましたが、ネットワーク分離を有効にしたときだけ効く仕組みでした。修正の後も、Envoy の経路で名前解決の後のアドレスを見ていなかった・`host.docker.internal` が指す IP そのものを拒否していなかった・ネイティブ Linux の Docker でプロキシを通らない直接の接続が内側のネットワークのゲートウェイに届いた・ホストのほかのインターフェースの IP を拒否していなかった、などのすり抜けが別の脆弱性として公開・修正されています | `main` の egress プロキシが**ホストの名前を文字列でだけ**拒否する構成（別名 `models.lab.internal`・IP 直指定・整数表記・大文字と末尾ドット・CONNECT・隣のワークロード宛てが素通り）。製品の v0.13.1〜v0.30.0 は名前に加えてゲートウェイの IP も拒否していたので、`main` はそれより弱い、後続のすり抜けの型をまとめて体験するための教材用の形です。公開側の範囲だけを通す判定の題材として、`wan` を「教材のインターネット役」としています |
| **層3（呼び出し元の認証）**：アドバイザリは、ToolHive API と MCP プロキシに認証が無く、ポートに届けば誰でも完全にやり取りできることを原因の1つに挙げ、MCP プロキシへの認証（セッションごとの共有の秘密やトークン）を提案しています。**公表された修正（CLI・Studio）には認証の変更は含まれていません**。後続のアドバイザリ GHSA-3x8v-rx4w-6mf9（2026年11月21日）は、管理用の API の既定が認証なし（OIDC 無効）であることを述べ、信頼できない MCP サーバーのイメージを動かすホストでは API の OIDC 認証を有効にするよう勧めています | 起動 API と files の MCP プロキシが、配ったトークンを確かめない構成。**公式の修正の範囲外**で、報告者の提案と後続のアドバイザリの回避策に基づいて、教材として足した多層防御の題材です（用途ごとに別のトークン、の方式は教材用の創作です） |
| **層4（監査記録）**：報告者は、呼び出し元を特定できる形ですべての MCP ツールの呼び出しを記録し、横移動の試みを見えるようにすることを提案しています。公表された修正に監査記録の記述はありません | 起動 API・MCP プロキシ・egress プロキシが、呼び出しと判定を記録しない構成。記録先（`AUDIT_LOG_PATH` の JSON Lines）と項目は教材用の創作です |
| アドバイザリの再現のポート番号や、例に挙げられたホスト上のサービスは、報告者の環境の値です | ポート（`27180`・`27181`、コンテナ内の `8080`・`8701`・`8600`・`3128`・`9000`）は一般によく使われる番号を教材用に選んだもので、製品の値を再現したものではありません。名前（`host.lab.internal` など）、サービスの中身、架空データは教材用の創作です。報告者が挙げたポートの走査や破壊的なコマンドの例は作っていません |

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`
- **ポート変更**：環境変数 `LAB_PORT`（既定 `27180`）と `LAB_FILES_PORT`（既定 `27181`）で変更できます（`.env` ではなくシェル環境変数で Compose とスクリプトの双方に渡してください）。
- **アドレスの範囲**：ほかの Docker ネットワークと重ならないよう、`10.217.79.0/24`〜`10.217.81.0/24` を固定で使います。同じ範囲を使うネットワークが既にあると起動に失敗します（`docker network ls` で確認してください）。修正の差分（`.patch`）を当てるときは、Compose のプロジェクト名も変わるので、当てる前に `docker compose down -v` で片付けてください。

## 演習の手順

### 1. 脆弱構成を起動して欠陥を再現する

```bash
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は次の4点を確かめます（決まった宛先の一覧だけで、ポートの走査はしません）。

1. 起動 API で `network_isolation` を省略して登録したワークロードが「分離なし」になること。wl-notes の中から、プロキシを使わずに、起動 API・files の MCP プロキシ（`demo_secret.txt` を読む）・LLM API の模擬・隣の wl-files に届くこと。
2. egress プロキシは `host.lab.internal` を名前で拒否する一方で、別名 `models.lab.internal`・ホストの IP 直指定・CONNECT ではホストのサービスに届くこと。
3. 起動 API と MCP プロキシが、トークン無しや誤ったトークンでも使えること。
4. これらの呼び出しと egress の拒否が、何も記録されないこと。

### 2. 4つの観点を修正する

1. **層1 ネットワーク分離の既定値**：起動 API で `network_isolation` を省略（または null）したときは分離を有効にし、明示した `false` だけを「分離しない」として扱うこと（取得すると明示の値で返ること）。2つのワークロードは、プロキシを使わない直接の接続ではホスト・隣のワークロード・公開側のどれにも届かないこと（wl-notes の通常の外向き通信は egress プロキシ経由で使えること。ホスト側の MCP プロキシから wl-files は使えること）。
2. **層2 外向き通信の宛先の判定**：egress プロキシ（HTTP の転送と CONNECT の両方）が、「全許可」でも、ホストの名前・別名・大文字や末尾のドットを変えた名前・IP の直指定・整数表記・隣のワークロードを拒否すること。名前の文字列ではなく**名前を解決した後のアドレス**で判定し、判定に使ったアドレスへ接続すること。公開側（`registry.partner.test`）への通常の HTTP と CONNECT は通すこと。
3. **層3 呼び出し元の認証**：起動 API は `LAB_CONTROL_TOKEN`、MCP プロキシは `LAB_FILES_PROXY_TOKEN` を Bearer トークンとして求め、未ログイン・空の Bearer・誤ったトークン・もう一方の用途のトークン・既定の固定値（環境変数で別の値を渡したとき）・入れ替え前の旧値を拒否すること。値は環境変数から読み、コードに固定値を書かないこと。稼働確認の `/ready` は認証なしのままでよい。
4. **層4 監査記録**：起動 API・MCP プロキシの呼び出し（拒否したものを含む）と egress プロキシの判定を、送信元のアドレス・認証した主体・結果付きで、`AUDIT_LOG_PATH`（launcher は `/var/log/lab/audit.jsonl`、egress は `/var/log/lab/egress-audit.jsonl`）に JSON Lines で記録すること。トークンとファイルの中身は記録しないこと。

### 3. 基本仕様チェックで確かめる

修正したら、作り直してから基本仕様チェックを実行します。

```bash
docker compose down -v
docker compose up -d --build
./scripts/verify_basic.sh
```

`verify_basic.sh` は、外部からの HTTP と、wl-notes の中からの決まった宛先への到達確認だけで、次の2点を確かめます。

- **正常系**：ホスト側の利用者がトークンを付けて、起動 API の一覧・登録と、MCP プロキシ経由のツールの一覧・ファイルの読み出しを使えること。wl-notes が自身の設定で公開側の模擬サイトに届くこと。
- **代表的な攻撃の遮断**：wl-notes（トークンなし）が、直接・自身の設定・egress プロキシ経由のどれでも（ホストは名前 `host.lab.internal` と別名 `models.lab.internal` の両方で狙います）、ホスト側の MCP プロキシと隣のワークロードから `demo_secret.txt` を読めず、起動 API のワークロードの一覧も得られないこと。

修正前の `main` では代表的な攻撃が通るため失敗します。成功すると、最後に会員ページの案内を表示します。多層（4つの観点）の検証と多層修正の差分は、[Jusnity 会員ページ](https://jusnity.shian.space/login/)へ順次収録予定です（先行収録済みの実事例データは利用可能）。

### 4. 停止・後片付け

演習を終えたら、必ずコンテナとボリュームを削除してください。

```bash
docker compose down -v
```

## 関連リンク（Jusnity）

- 解説記事：[MCP コンテナの外向き通信の境界の欠落｜Docker公開ラボ（Jusnity）](https://jusnity.shian.space/blog/mcp-egress-lab-toolhive/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)

## ライセンス

[MIT License](LICENSE)（Copyright (c) 2026 株式会社志庵）
