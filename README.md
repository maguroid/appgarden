# appgarden

Appgardenは、会話から生まれた小さな個人用アプリを、その場限りで終わらせず、使いながら育てる
ローカルファーストのAIワークスペースです。

ユーザーが必要を言葉で伝えると、Codexが隔離された作業領域にアプリを作ります。作ったものは
GUIとして繰り返し使え、データとともに手元へ残ります。変更するときは再び会話し、差分を確認して
採用または取り消します。

```mermaid
flowchart LR
    A["必要を話す"] --> B["小さなアプリが生まれる"]
    B --> C["GUIとして使う"]
    C --> D["会話で直す"]
    D --> C
```

現在は企画・検証準備段階です。最初のMVPでは、一つのアプリを会話から作り、データを保存し、
使ったあとに改造して、再起動後も使い続けられるところまでを縦断します。

## 起動方法（macOS）

前提はmacOS 15以降、Swift 6を含むCommand Line Tools、インストール済みのCodexです。
Xcode本体は必要ありません。

### 推奨：アプリとして起動

リポジトリのルートで次を実行します。

```sh
./scripts/build-app.sh
open dist/Appgarden.app
```

2回目以降は、ビルドし直す必要がなければ次だけで起動できます。

```sh
open dist/Appgarden.app
```

初回起動時はCodexを自動検出します。接続されない場合だけ、画面右上の「Codexを選択…」から
インストール済みの`codex`実行ファイルを選んでください。「OpenAIにログイン」が表示された場合は、
ボタンを押してブラウザでログインを完了し、Appgardenへ戻ります。

起動後は、画面下の入力欄へ作りたいアプリを入力すると生成が始まります。

### 開発時：SwiftPMから起動

```sh
swift run Appgarden
```

アプリの実行中はターミナルも動作し続けます。終了後は必要に応じて`Control-C`で停止してください。

`dist/Appgarden.app`はローカル動作確認用で、署名やnotarizationは行いません。配布用の
Developer ID署名は、SwiftPM resource bundleの配置を含めた配布工程として別途扱います。

## ドキュメント

- [プロダクトブリーフ](docs/product-brief.md)
- [中心体験とMVP](docs/experience-model.md)
- [体験設計ブリーフ](docs/design-brief.md)
- [M0a UX仕様](docs/m0a-ux-spec.md)
- [Codex App Serverの技術設計](docs/app-server-architecture.md)
- [実モデル較正ログ](docs/model-calibration.md)

## 位置づけ

Appgardenは、汎用チャット画面、ノーコードアプリビルダー、AIによる無制限な自己改造を
目指すものではありません。中心に置くのは、本人が所有するデータと、本人の必要から生まれ、
本人の承認を経て育つ小さな道具です。
