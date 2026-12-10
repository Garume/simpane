<p align="center">
  <img src="docs/logo.svg" width="128" height="128" alt="simpane のロゴ">
</p>

<h1 align="center">simpane</h1>

<p align="center">
  Ghostty のペインに iOS シミュレータや Android エミュレータを映して、そのまま操作する。止まっているあいだは何もしない。
</p>

<p align="center">
  <a href="https://simpane.garume.work/">ドキュメント</a> · <a href="README.md">English</a>
</p>

<p align="center">
  <img src="docs/demo.gif" width="800" alt="Ghostty の分割ペインで simpane を操作している様子。写真アプリを開き、写真をスワイプし、サイドバーからホームに戻る（実時間）">
</p>

---

simpane は、起動中の iOS シミュレータや Android エミュレータをターミナルの中に表示し、マウス・トラックパッド・
キーボードで操作できるようにするツールです。React Native の開発で、アプリをエディタやエージェントと同じウィンドウに
並べておくために作りました。

- **直結**: 1プロセスがシミュレータの画面（エミュレータは自身の gRPC 経由の画面）を直接読み、タッチを直接送ります。常駐プロセス、Python、動画圧縮はありません。
- **その場で反応**: 押す・動かす・離すがそのままシミュレータに届きます。リストは指に付いてきて、フリックは速さを保ちます。
- **静止中は止まる**: 画面が変わったときだけ描きます。止まっているシミュレータにはほぼCPUを使いません。
- **軽い**: メモリは約20MBです。

## 動作条件

- Apple シリコンの Mac、macOS 15.6 以降（Xcode 26 の動作条件。Xcode 27 は macOS 26.6 以降）
- Xcode 26 か 27（26.6 と 27.2 で確認しています）
- Android を使う場合: Android SDK のエミュレータ（Android Studio かコマンドラインツールに含まれるもの）と platform-tools（adb）。SDK は `ANDROID_HOME`、`ANDROID_SDK_ROOT`、`~/Library/Android/sdk` の順に探します。対象はエミュレータだけで、Android の実機には対応していません。
- [Ghostty](https://ghostty.org) 1.3 以降。kitty graphics の共有メモリ転送と、ピクセル単位のマウス報告を使います。ほかのターミナルには対応していません。

## インストール

```sh
brew install garume/tap/simpane
simpane doctor                  # Xcode、Android SDK、ターミナル、起動中のデバイスを確認
```

更新は `brew upgrade simpane` です。ソースからビルドする場合は次のとおりです。

```sh
git clone https://github.com/Garume/simpane.git
cd simpane
swift build -c release
cp .build/release/simpane ~/.local/bin/   # PATH の通った場所ならどこでも
```

## 使い方

```sh
simpane                          # 起動中のデバイスが1台ならそれ、なければ前回のもの
simpane view "iPhone 17"         # シミュレータを名前か UDID で指定
simpane view android:Pixel_8_API_35      # エミュレータを AVD 名（`emulator -list-avds` の表示）で指定
simpane view "iPhone 17" --split right   # Ghostty の隣のペインに開く
simpane list                     # シミュレータと Android 仮想デバイスの一覧
simpane record --duration 30 --output demo.mp4   # .mp4、.mov、.gif
```

simpane はデバイスを作成しません。Xcode や `xcrun simctl boot`、Android Studio や `emulator -avd NAME` で起動済みのデバイス
（`-no-window` を付けるとエミュレータ自身のウィンドウを出さずに済みます）のほか、止まっているデバイスも開けます。
`simpane view NAME` で開くと止まっていることを表示し、`⏎` で起動します。見ている途中でデバイスが落ちたときは、最後の画面を
暗くして残し、同じく `⏎` で起動し直せます。ほかの場所で起動した場合は自動で表示が戻ります。

[SimFleet](https://www.npmjs.com/package/simfleet) が動いていれば、ヘッダーと `⌃P` の一覧に、各デバイスを使っている
エージェントのセッションが表示されます。Tools からは、そのデバイスを SimFleet のダッシュボードや Simulator.app で開けます。

iPhone Duo（Xcode 27）にも対応しています。2つある画面のうち使われている方を映し、内画面の横向きの画面は正しい向きに直して表示します。サイドバーの **Fold** ボタン（Tools にもあります）で、閉じる・開く・半分開くを切り替えられます。Device Hub で折りたたんだ場合も追従します。Duo 対応は**実験機能**です。不具合があれば [Issue](https://github.com/Garume/simpane/issues) で教えてください。`--no-duo` で無効にできます。

### ビューアの操作

画面をクリック・ドラッグ・スクロールで操作できます。下端から上へドラッグするとホームに戻ります。
拡大中はスクロールで表示位置が動き、⌥+スクロールでアプリ側がスクロールします。

iPhone の右には大きなボタンが縦に並んでいます。ホーム、ロック、リロード（⌘R）、スクリーンショット、録画、
拡大・縮小（間の倍率を押すと Fit と等倍を切り替え）、ツール、ログ、操作のオン・オフです。
最上段の › でサイドバーを小さなつまみに畳むと、その分 iPhone が大きくなります。つまみを押すと開き、
開閉の状態は次回も引き継がれます。

上のヘッダーには、デバイスの名前（クリックで起動中のシミュレータ・エミュレータを切り替え）と表示の状態が出ます。
ツールなどのパネルは押したボタンの横にカードとして開き、スクリーンショットの保存などの結果は iPhone の上部に
しばらく表示されます。サイドバーが入らない狭いペインでは、ヘッダーの ⋯ から同じ操作を選べます。

| キー | 動作 |
| --- | --- |
| `⌃]` | 終了 |
| `⌃P` | 別のシミュレータ・エミュレータに切り替え（止まっているものは起動） |
| `⏎` | 止まっているデバイスを起動 |
| `⌃B` / `⌃L` | ホーム / ロック（Android では電源） |
| `esc` | 戻る（Android） |
| `⌃S` / `⌃R` | スクリーンショット / 録画の開始・停止（デスクトップに保存） |
| `⌃T` | ツール: リロード（⌘R）、開発メニュー（⌘D）、シェイク、ステータスバー、ダークモード、文字サイズ、位置情報、スクロール速度、折りたたみ（iPhone Duo）、SimFleet・Simulator.app で開く |
| `⌃O` | ログ（画面の横か下に表示） |
| `⌃F` | 枠の色 |
| `⌃G` | フォーカスモード（ヘッダーとサイドバーを隠す） |
| `⌃N` | 計測値（シミュレータからターミナルまでのどこで時間がかかっているか） |
| `⌃Space` | デバイス側のキーボード切り替え（日本語 ↔ 英字など） |

### 文字入力

英数字と記号は、ハードウェアキーボードと同じくキー入力として送ります。配列は Mac のキーボード（US か JIS）に
合わせます。キーで打てないもの（入力メソッドで確定した日本語、絵文字、ターミナルへの貼り付け）は、
シミュレータのペーストボードと ⌘V で入れます。約0.1秒かかり、シミュレータのペーストボードを上書きします。

シミュレータ側のキーボードが日本語（かな）などになっていて英字が化ける場合は、`⌃Space` で切り替えてください。

### Android

エミュレータでも上の操作はすべて同じように使えます。違いは次のとおりです。

- サイドバーに「戻る」があり、ロックは電源ボタンになります。`esc` も「戻る」です。
- リロードは React Native の Android の作法どおり R を2回送ります。開発メニューはメニューキーです。
- キー入力はエミュレータの仮想キーボードに合わせて US 配列で送り、貼り付けはエミュレータのクリップボードと Ctrl+V で行います。
- 「Enable keyboard input」をオフにして作った仮想デバイス（`config.ini` が `hw.keyboard=no`）は、エミュレータに送ったキーをホームや戻るも含めてすべて無視します。simpane はこれを検出して `adb shell input` でキーを送ります。動きはしますが、キーのまとまりごとに数百ミリ秒かかります。iOS と同じ速さで打ちたい場合は、デバイスの設定でキーボード入力をオンにしてください。
- ツール: ステータスバーは SystemUI のデモモード、文字サイズは Android のフォントサイズの段階、位置情報はエミュレータの GPS、テスト通知はシェルからの通知です。`--app パッケージ名` を付けると権限の許可・取り消し（`pm`）とログの絞り込み（`adb logcat`）が使えます。シェイクはありません。
- エミュレータを回転させる（回転ボタンや `adb emu rotate`）と、端末を横向きに描きます。録画はエミュレータの画面をそのまま動画にするので、screenrecord の3分の制限はありません。

### オプション

| オプション | |
| --- | --- |
| `--split right\|left\|down\|up` | Ghostty の新しいペインに開く |
| `--read-only` | 表示のみ。クリックとキーを無視する |
| `--focus` | フォーカスモードで開く |
| `--frame NAME` | 枠の色: graphite, black, silver, white, gold, orange, red, pink, yellow, green, blue, purple |
| `--app BUNDLE_ID` | 開発中のアプリ（Android ではパッケージ名）。ログを絞り込み、通知や権限のツールを使えるようにする |
| `--max-fps N` | 1秒あたりの最大枚数（既定 60） |
| `--scroll-gain X` | スクロール速度（既定 1。`⌃T` でも変えられ、そちらは保存される） |
| `--typing keys\|keys-us\|keys-jis\|paste` | 文字入力の方法 |
| `--stats` | 5秒ごとに計測値を `~/Library/Logs/simpane/` に記録 |

一覧は `simpane --help` で見られます。

## 仕組み

```
シミュレータの画面バッファ（IOSurface）
   │  SimulatorKit の「画面が変わった」通知
   ▼
描画スレッド ── 縮小と変換（Accelerate） ──► 共有メモリ ──► Ghostty（kitty graphics）
                                                                │
Ghostty のマウス報告（SGR、ピクセル単位） ──► 入力 ──► Indigo HID ──► シミュレータ
```

- 画面は、SimulatorKit が変化を知らせたときに画面バッファからその場で読みます。通知が中身の更新より先に届くことがあるので、少し後に確かめ直して、アニメーションの最後の1枚を取りこぼさないようにしています。
- 1枚ごとにペインの実ピクセル寸法へ縮小し、新しい共有メモリで Ghostty に渡します。送信中は最大1枚で、Ghostty の応答で次を送ります。
- 本体の枠、ヘッダー、サイドバー、開いているパネルはそれぞれ別の画像で、変わったときだけ CoreGraphics で描きます。
- マウスのイベントはすぐタッチに変えます。ホイールの1段ずつは、1本の連続したドラッグにまとめます。指が止まったら「静止した」ことを数回伝えます。伝えないと、iOS が止まる前の速さで内容を流してしまうためです。

simpane は Apple の非公開フレームワーク（CoreSimulator、SimulatorKit）を使います。該当するコードは
`Sources/SimBridge` に集めてあり、この Xcode に必要な機能があるかは `simpane doctor` で確かめられます。
Xcode の更新で動かなくなることがあります。

Android では、エミュレータの gRPC 窓口（Android Studio がエミュレータを埋め込むときに使うもの）に、起動中の
エミュレータが書き出す発見用ファイルを頼りに接続します。画面は、表示する大きさまでエミュレータ側で縮小した
フレームの連続として届くので、小さなペインなら転送量も小さく済みます。タッチとキーは順序が保たれる1本の入力
ストリームで送ります。このための HTTP/2、HPACK、protobuf の実装は `Sources/EmuBridge` にあり、依存ライブラリを
増やさないよう simpane 用に書いています。それ以外（外観、デモモード、権限、ログ）は adb を使います。

## 開発

```sh
swift build                 # デバッグビルド
swift test                  # 単体テスト（シミュレータ不要）
tools/e2e.sh                # 使い捨てのシミュレータで通しテスト
python3 tools/e2e_android.py .build/debug/simpane AVD OUT   # 起動中のエミュレータで通しテスト
python3 tools/e2e_power.py .build/debug/simpane android:AVD OUT   # 使い捨てのエミュレータで起動・停止のテスト
```

`tools/e2e.sh` は新しい iPhone シミュレータを作り、Ghostty の代役をする疑似端末（`tools/fake_terminal.py`）の上で
通しテストを走らせ、終わったらシミュレータを削除します。実際にタッチやキーを送るので、普段使っている
シミュレータには絶対に向けないでください。`tools/e2e_android.py` は起動済みのエミュレータに対して同じことをします。
変更が残らないよう、エミュレータは `-read-only` を付けて起動してください。

| モジュール | 中身 |
| --- | --- |
| `SimpaneCore` | 端末入力の解析、レイアウト、タッチの状態管理、流量制御、統計。シミュレータにも端末にも触れず、単体テストがある |
| `SimBridge` | 非公開フレームワークの呼び出し（画面取得、入力、デバイス一覧） |
| `EmuBridge` | Android エミュレータ（AVD と起動中のエミュレータの検出、小さな gRPC クライアント、画面、入力） |
| `simpane` | 描画スレッド、ビューアとUI、iOS と Android を同じ形で扱うデバイス層（`Device.swift`）、録画、ログ、コマンド |
| `CShim` | Swift から直接呼べない C の API（`shm_open`、作業区間） |

`simpane bench` は決まったスクロール操作を送るコマンドで、同じ負荷でビューアを比べるのに使います。

リリースするときは、`Sources/simpane/main.swift` の `version` を書き換えてコミットし、`v0.2.0` のようなタグを push します。
リリース用のワークフローがビルドとテストを行い、GitHub のリリースにバイナリを載せ、[Homebrew の tap](https://github.com/Garume/homebrew-tap) も更新します。

## 謝辞

simpane は次のプロジェクトの成果の上に作られています。それぞれから何を取り入れたかと、ライセンスは
[NOTICE.md](NOTICE.md) にあります。

- [terminal-phone](https://github.com/govijr/terminal-phone) — ビューアの見た目、レイアウト、キー割り当て
- [serve-sim](https://github.com/EvanBacon/serve-sim) — 画面バッファの読み方と入力の送り方
- [idb](https://github.com/facebook/idb) — シミュレータの非公開インターフェースの最初の地図

## ライセンス

[MIT](LICENSE)
