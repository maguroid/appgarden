# AGENTS.md

## プロジェクトの目的

Appgardenは、会話から生まれた小さな個人用アプリを、その場限りで終わらせず、GUIとして
繰り返し使い、データとともに手元で育てるローカルファーストのAIワークスペースである。

「何でもチャットで操作できること」より、必要から生まれた道具が次回も使える形で残り、
本人の承認のもとで改善されていくことを優先する。

## 正本

- プロダクトの目的、仮説、MVP、成功条件、判断履歴: `docs/product-brief.md`
- Appgarden固有の体験主張、視覚原則、禁止事項、画面案の評価基準: `docs/design-brief.md`
- 代表シナリオ、中心ループ、画面と状態、人間の判断点: `docs/experience-model.md`
- M0aの画面情報、状態責務、IA比較案、検証シナリオ、受け入れ条件: `docs/m0a-ux-spec.md`
- App Server、ホスト、生成アプリ、データの責務と安全境界: `docs/app-server-architecture.md`
- 実モデル接続時の観測、評価結果、移送先: `docs/model-calibration.md`
- 課題・機能仮説と実装単位: GitHub Issues
- 実装の進行状態: GitHub Project「Dev Board」

同じ内容を複数文書へ重複させない。ユーザーのフィードバックで判断が変わった場合は、
該当する正本に「日付、Before、After、理由」を追記する。

## プロダクト原則

- チャットの回答ではなく、次回も使える道具を残す。
- 新規依頼は事前確認を挟まず生成を始め、何を作っているかを短く示し、完成時に初期版を格納する。
- アプリ群は収蔵物でなく起動可能な道具として、viewport最下部にbottom composerを固定した
  アイコングリッド型ホームから開く・新規依頼する。
- bottom composerの可視要素は入力欄と送信操作だけにし、見出しや上端罫線を置かず、入力名は
  非表示labelまたは`aria-label`で保つ。
- 送信buttonは入力surface右下へ内包し、入力textとの余白、textarea伸長への追随、accessible name、
  focus、disabled状態を持たせる。
- 生成中は進捗だけを主表示し、会話とtranscriptを隠す。依頼内容と作業ログは閉じた詳細へ置く。
- 初期・変更生成は汎用screen-headやstep-indexを置かず、具体的なページ見出しと進捗から始める。
- 生成成功時は初期版を格納してホームへ戻り、toastと新規アイコンへのfocus・一時強調で知らせる。
- 完了toastは右上へ画面外から出入りし、focusを奪わない。reduced motionでは移動させず、320px幅でも
  横overflowを発生させない。
- 生成失敗時は原因と「再試行」「ホームに戻る」を主役にし、ログや技術情報は閉じた詳細へ退ける。
- 利用中は生成アプリ本体を利用可能viewportへfull-bleed表示する。boundary label、外枠、外側margin、
  製品側Appgarden header/statusは置かず、通常時に重ねるのは初期closedの右sidebarを開くfloatingの
  最小buttonだけにする。
- 変更chat、現在文脈、版と復元、データと権限は右sidebarへ集約する。desktopでは右slide-over、
  320px幅ではほぼ全幅drawerとし、focus trap、背景操作抑止、Escape close、呼び出し元へのfocus復帰、
  sidebar内部scrollを成立させる。sidebarはoverlayで開き、生成アプリをresizeしない。
- 通常画面は状態と操作ラベルで理解できるようにし、安心訴求、冗長なガイド、実装都合の説明を置かない。
- アプリ、データ、会話履歴を分離し、会話履歴を状態の正本にしない。
- 生成したアプリのコード変更とデータ形式の変更を、人間へ見えないまま確定しない。
- アプリのコードを戻しても、利用データまで失わない構造にする。
- 旧コード版が認識しない新しいデータfieldはHost APIで保持し、コード版の再復元時に再表示できるようにする。
- M0a旅行fixtureの`bag`は`スーツケース`、`バックパック`、`手荷物`だけの固定enumとし、候補版、
  採用後の行内編集、追加・編集formで同じselect options/value semanticsを使う。自由文字列は保存しない。
- データは本人が読めて移動できる形式で、本人の管理下へ置く。
- 生成アプリへ端末全体の権限を与えない。必要な能力だけをホスト経由で渡す。
- AIは選択肢、実装、検証を担うが、公開、外部送信、破壊的変更の承認を推測しない。
- 汎用性を先に作り込まず、一つの実用的なアプリが生まれて育つ縦断体験を先に検証する。

## 企画・設計の進め方

- 画面の造形より先に、情報設計、状態遷移、権限境界、失敗時の戻り方を決める。
- 最初のUIプロトタイプでは、状態を示さない要素をグレースケールにする。有彩色は状態表示に
  限り、色だけに依存せずラベル、アイコン、形、位置を併用する。
- 実モデルへ早期に接続し、生成時間、ストリーミング、出力のばらつき、途中失敗、再試行を
  `docs/model-calibration.md`へ記録する。
- 動くことだけを完了条件にせず、生成したアプリを本人が実際に使い、変更前後を比較して
  専用体験の価値を評価する。

## 実装時の規約

- AppgardenホストはSwift 6とSwiftPMで管理する。生成アプリのJavaScript / TypeScriptだけにpnpmを
  使い、`packageManager`へ正確なバージョンを記録し、`pnpm-lock.yaml`を含める。
- M0aはbuild依存のない自己完結HTMLでIAを比較し、M0bからSwiftUIホストへ実装する。
- Codex App Serverの契約は固定したCodexバージョンのJSON Schemaとfixtureを正本にし、Swift側は
  使用するmethodだけを狭い手書き`Codable`で扱う。`experimentalApi`はMVPで有効にしない。
- Appgarden専用の`CODEX_HOME`を使い、利用者の普段使いのCodex環境へ暗黙に依存しない。
- 利用者がインストール済みのCodexを検出または明示選択し、versionを診断表示する。同梱、再配布、
  自動更新はMVPで行わない。
- Swiftホストが`Foundation.Process`と`Pipe`で`codex app-server`へ`stdio`接続する。WebSocketや
  remote transportをMVPの前提にしない。
- 生成アプリはAppgarden管理UIと別のWKWebViewで動かし、ファイル、ネットワーク、外部サービスへの
  アクセスはホストが明示的に提供したAPIだけを使う。
- アプリコードと利用データを別の保存領域に置き、版管理とバックアップの単位を分ける。
- ホスト中心状態はSQLite、アプリ別利用データはversion付きJSONをatomic writeする。生成アプリは
  保存形式へ直接依存せず、Host APIを契約とする。
- コード版は不変のversion directory、作業中は別candidateへ置く。Gitを製品状態の正本にしない。
- runtime承認と、候補版の採用・データ移行の承認を別の操作として扱う。
- 配布はDeveloper ID署名、Hardened Runtime、notarization、stapling済みDMGを前提とする。
  App Sandboxと自動更新はMVPに含めない。
