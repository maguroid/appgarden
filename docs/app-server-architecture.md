# Codex App Serverの技術設計

## 目的

Codex App Serverを、会話、エージェント実行、承認、ストリーミングイベントのカーネルとして使い、
その上へAppgarden固有のアプリホーム、生成アプリ実行環境、データ、版、権限を構築する。

App Server自体をアプリ生成基盤全体とみなさない。App Serverのスレッドやターンは実行履歴であり、
アプリと利用データの正本はAppgardenが所有する。

## App Serverを選ぶ理由

Appgardenは、最終的なテキスト応答だけでなく、次の実行状態を専用UIへ統合する必要がある。

- スレッドの開始、再開、分岐
- ターンの開始、途中の追加指示、中断
- エージェントメッセージ、コマンド、ファイル変更、ツール実行のストリーム
- ファイル変更や外部操作に対する承認
- 作業ディレクトリ、サンドボックス、モデルなどの実行条件

単発ジョブやCIではなく、人間が生成物を触りながらエージェントと往復するリッチクライアントなので、
SDKによる一方向の実行よりApp Serverの責務と合う。

## 全体構成

```mermaid
flowchart TB
    U["ユーザー"] --> H["Appgardenホスト"]
    H --> V["SwiftUI管理画面"]
    H <-->|"Foundation Process / JSONL stdio"| S["Codex App Server"]
    S --> W["隔離された生成作業領域"]
    H --> R["中心状態 SQLite"]
    H --> C["不変のコード版と別candidate"]
    H --> D["version付きJSONデータ"]
    H <--> X["アプリ別WKWebView"]
    X -->|"許可されたHost APIのみ"| H
```

## 責務分担

| 層 | 所有するもの |
| --- | --- |
| Codex App Server | 認証、スレッド、ターン、実行イベント、runtime承認要求、Codexのツール実行 |
| SwiftUIホスト | 中心状態、画面遷移、アプリホーム、変更候補、採用承認、権限、評価指標 |
| App Serverアダプター | 子プロセス、JSONL、request ID、狭い`Codable`、ドメインイベントへの正規化 |
| 生成作業領域 | Codexが読み書きする候補版のコード、テスト、ビルド結果 |
| アプリコード領域 | 不変version directoryごとのmanifest、ソース、静的資産 |
| アプリデータ領域 | 人が読めるversion付きJSON、添付、移行前backup |
| WKWebView | 生成UIの描画と、許可されたHost APIの呼び出し |

## App Server接続

MVPではSwiftUIホストが`Foundation.Process`で、利用者の端末へインストール済みの
`codex app-server --stdio`を子プロセスとして起動する。`Pipe`でstdin、stdout、stderrを分け、
JSONL over `stdio`で接続する。WebSocket transport、remote control、常駐daemonは初期前提にしない。

Codexは候補pathを検出するか、利用者が実行ファイルを明示選択する。起動前に`codex --version`を
実行してversionを診断表示するが、文字列の不一致だけでは止めない。initializeと利用時の必須method・
response shapeで互換性を判定する。AppgardenによるCodexのinstall、同梱、
再配布、更新はMVPで行わない。

起動後は`initialize`と`initialized`を一度行い、新規作成では`thread/start`、生成または変更では
`turn/start`を使う。実行中の追加情報は`turn/steer`、中断は`turn/interrupt`で扱う。

App ServerアダプターはSwift actorとし、request IDと未完了responseを直列管理する。stdoutの
notificationだけでなく、`item/commandExecution/requestApproval`などserverからclientへのrequestへ
同じIDで応答できるようにする。SwiftUIとWKWebViewへraw messageを渡さない。

固定したCodex版から`generate-json-schema`で得たJSON SchemaとJSON fixtureをprotocol契約とする。
Swift側はenvelopeと利用するmethodだけを手書き`Codable`で扱い、巨大な全protocolを別のgeneratorで
自動変換しない。version更新時はschema差分、fixture、実CLIのsmoke testを一つの変更として確認する。
`initialize`で`experimentalApi`を有効にせず、未知のserver requestは自動承認せずfail closedする。

クライアントはApp Serverの通知を、そのままログ欄へ流すのではなく、少なくとも次へ正規化する。

- AIが整理している
- ファイルを作成・変更している
- ビルドまたはテストを実行している
- ユーザーの承認を待っている
- 再試行している
- 何を作っているかの短い説明
- 初回生成が完成し、初期版を格納した
- 変更候補を操作できる
- 失敗し、現在版へ影響せず終了した

失敗イベントは人が理解できる原因へ正規化し、通常UIではそれを主メッセージにする。raw event、stderr、
処理段階などの技術情報は、初期状態で閉じた詳細へ渡す診断情報として分離する。

Codexが求めるruntime承認は、候補領域でコマンド、ファイル変更、追加能力を実行してよいかの判断である。
完成した候補版を現在版へ切り替える採用承認と、利用データを移行する承認はAppgardenが別に扱う。
runtime承認や`turn/completed`を採用意思として解釈しない。

## 実行環境の分離

Appgarden専用の`CODEX_HOME`を`Application Support`配下へ用意し、認証、設定、状態DB、Skill、MCPを
普段使いのCodex環境から分離する。普段使いの認証ファイルをコピーしない。未認証ならApp Serverの
login flowからbrowser OAuthを開き、必要な場合はdevice codeを代替導線にする。

各アプリの生成・変更では、候補版専用の絶対パスを`cwd`として渡す。MVPではほかのアプリ、
Appgarden本体、既存の個人ワークスペースを既定で読み書きさせない。

App Serverの設定による指示注入の抑制は、読み取り可能なファイルを隔離するセキュリティ境界ではない。
ファイルシステム上の作業領域とサンドボックス自体を分ける。

## 生成アプリの契約

生成アプリは、少なくとも次のmanifestを持つ。

```json
{
  "id": "travel-packing-board",
  "name": "旅行パッキングボード",
  "version": "1",
  "entry": "dist/index.html",
  "dataSchemaVersion": "1",
  "capabilities": ["data.read", "data.write"]
}
```

具体的なスキーマは実装前に固定する。manifestは、表示名、起動点、コード版、データ形式の版、
要求する能力をホストが機械的に検証できることを目的とする。

生成アプリはAppgardenのSwiftUI管理画面と別のWKWebViewで動かし、Foundation API、任意のファイル、
任意のネットワークへ直接アクセスさせない。JavaScript bridgeはHost APIのallowlistだけを公開し、
データの読み書き、現在文脈の受け渡し、将来の外部サービス連携は、app IDと権限を検査してから行う。
App Server method、認証状態、thread ID、filesystem pathはWKWebViewへ公開しない。

MVPで提供する能力は次に絞る。

- `data.read`: 自分のアプリに属するデータを読む
- `data.write`: 自分のアプリに属するデータを書く
- `app.context`: 現在画面と選択項目を、ユーザー操作で会話へ渡す

ネットワーク、クリップボード、端末内ファイル、MCP、外部サービスは後から個別能力として追加し、
生成コードが要求しただけでは付与しない。

## コードとデータの分離

アプリコードと利用データを同じ版管理操作で巻き戻さない。Gitは開発者がAppgarden本体を管理する
道具として使えても、製品状態の正本にはしない。

- 採用済みコードは不変のversion directoryへ保存し、現在版はSQLiteの参照で示す。
- 作業中のコードは採用済み版と別のcandidate directoryへ置き、生成中も現在版を変更しない。
- 利用データはコードと別領域の、人が読めるversion付きJSONとする。
- JSON更新は同じdirectory内の一時ファイルへ書き、flush後にrenameするatomic writeを使う。
- データ形式を変える場合は、移行前バックアップ、移行内容、戻せる条件を記録する。
- コードだけを旧版へ戻すとき、旧版が現在のデータ形式を読めるかを先に検査する。
- 旧版が認識しない新しいfieldはHost APIが保持し、旧版での編集を理由に削除しない。旅行パッキング
  ボードv1ではv2の`bag`と`weightG`を非表示のまま保持し、v2再復元時に再表示する。`bag`は
  `スーツケース`、`バックパック`、`手荷物`だけの固定enumとしてHost APIでも検証し、自由文字列を
  保存しない。コード復元をまたいでも元のenum valueを保持する。
- 破壊的なデータ移行はMVPでは自動採用しない。

生成アプリにとっての契約は保存形式でなくHost APIである。将来、アプリ別データをSQLite等へ変更しても、
生成コードを変更しなくてよい構造にする。

## 変更の流れ

```mermaid
flowchart LR
    A["現在版と利用データ"] --> B["候補用コピー"]
    B --> C["Codexが変更"]
    C --> D["ビルド・テスト"]
    D --> E["隔離プレビュー"]
    E --> F["コード・権限・データ影響を確認"]
    F -->|採用| G["新しい現在版"]
    F -->|却下| A
```

候補版の生成中とプレビュー中は、現在版を引き続き利用できる。採用操作だけが現在版を切り替える。
データ移行が必要な場合は、コードの採用と移行の実行を一つの確認画面で扱うが、内部では別処理として
記録する。

## スレッドとプロダクト状態

アプリ作成または一連の変更ごとにApp Serverスレッドを関連付ける。ただし、スレッドを再開できなくても
採用済みアプリと利用データは失わない。

Appgardenの中心状態はSQLiteへ保存する。少なくとも次を含む。

- アプリID、名前、説明
- 現在のコード版とデータ形式の版
- 要求・付与されている能力
- 作成および変更に使ったスレッドID
- 候補版の状態と最後の失敗
- 各版の採用日時、変更要約、戻せる条件

SQLiteはアプリホーム、現在版、候補状態、権限、承認履歴を一貫して更新するために使う。アプリ別の
利用データそのものはSQLiteへ混ぜず、本人が読めて移動できるJSONを正本とする。App Serverの
スレッドDBもAppgardenの中心状態の正本にしない。

## macOSホストと配布

MVPはApple Silicon上のmacOS専用とする。ホストはSwift 6とSwiftPMで管理し、M0aの自己完結HTMLで
IAを確定してからM0bでSwiftUIへ実装する。生成WebアプリのJavaScript / TypeScript依存だけをpnpmで
管理する。

配布はDeveloper IDで署名し、Hardened Runtimeを有効にしてnotarizationを通し、ticketをstapleした
DMGとする。App SandboxとAppgarden自身の自動更新はMVPに含めない。App Sandboxを使わないことを
端末全体への暗黙アクセスの根拠にせず、Codexの候補専用`cwd`、sandbox、runtime承認と、WKWebViewの
Host API allowlistで境界を作る。

## 初期の技術検証

1. インストール済みCodexの検出、明示選択、厳密version checkを通す。
2. 固定したCodex版からJSON Schemaを生成し、SwiftのJSON fixture契約テストを通す。
3. 専用`CODEX_HOME`でlogin、`initialize`、`thread/start`、`turn/start`、イベント表示を通す。
4. Swift actorでnotificationと双方向のruntime承認requestを扱う。
5. 隔離したcandidate領域だけを読み書きできることを確認する。
6. 旅行パッキングボードの静的アプリを別WKWebViewで表示する。
7. Host APIを通じ、アプリ別version付きJSONをatomicに読み書きする。
8. SQLiteの現在版を維持したままcandidateを生成し、二つを切り替えて操作する。
9. 採用、却下、再試行、中断、コード版の復元を実行する。
10. 観測結果を[実モデル較正ログ](./model-calibration.md)へ記録する。

## 技術リスク

- App Serverは変更の可能性があるため、Codexバージョン固定と生成スキーマの差分確認が必要。
- reference versionとの差はwarningとして説明し、実行可否は必須App Server契約で判定する。
- 自由なWebアプリ生成と安全な実行環境の両立が、MVP最大の技術リスク。
- 生成コードのビルド時間と依存導入が、会話からすぐ触れる体験を損なう可能性がある。
- データ形式の変更をAIへ任せすぎると、コードのロールバックだけでは復旧できない。
- 生成UIの品質を無制限に扱うと、中心仮説よりデザイン生成の評価が支配的になる。

## 公式資料

- [Codex App Server](https://learn.chatgpt.com/docs/app-server.md)
- [Codex Skills](https://learn.chatgpt.com/docs/build-skills.md)
