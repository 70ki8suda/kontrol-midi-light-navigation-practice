# Kontrol MIDI Light Navigation Practice

**Prototype.** A macOS practice app for the Native Instruments **Komplete Kontrol S61 MK3**. It works like a light-up keyboard: the app lights the next key (or chord) on the Light Guide, waits until you play the right notes, and then moves to the next step.

> **Unofficial.** This project is not affiliated with, endorsed by, or supported by Native Instruments. "Native Instruments", "Komplete Kontrol" and "Light Guide" are trademarks of their respective owners. Lighting the keys relies on an undocumented local interface, so an NI software update may break it at any time.

[English summary below](#english)

---

## できること

- **待機練習（Wait mode）**: 次に弾く鍵盤を光らせ、正しい音が来るまで待ち、押したら次へ進みます。
  - 和音は構成音を**全部**押すまで待ちます。順番は自由ですが、「同時に押さえる」モードも選べます。
  - 同じ音が続くときは、押し直すまで進みません。キーを押したままでも、サステインペダルを踏んだままでも進みません。
  - ノートオフが届かなくても（入力の取りこぼし）、次の打鍵はきちんと判定されます。
- **MIDIファイル読み込み**（SMF type 0/1）
  - トラック選択、右手/左手/両手、移調ができます。
  - 鍵盤の範囲外の音があれば警告し、収まる移調を提案します。
- **開始 / 停止 / リセット**、ステップの前後移動、シークバー
- **位置表示**: ステップ数、小節・拍、正解・ミスの数
- **接続選択**: MIDI入力（自動で Kontrol の「Main」ポートを選択）とライト出力（模擬 / 実機）
  - 抜き差しすると自動で再接続します。
- **音を鳴らす**:
  - macOS内蔵のGM音源ピアノで鳴らせます。S61 MK3 は本体から音が出ないためです。
  - 任意のMIDI出力先（DAW、IAC Bus など）にも送れます。
  - 「お手本」ボタンで、次に押す音を聴けます。
- **模擬モード**: 実機がなくても使えます。
  - 画面上の鍵盤をクリックするか、PCキーボードで弾きます（`A W S E D F T G Y H U J K` = C4〜C5、`Z`/`X` でオクターブ移動、`Space` で開始/停止）。
- **停止・終了時の消灯**: アプリを終了するとLEDをすべて消し、鳴っている音も止めます。
- **自作サンプル曲4曲**: スケール、同音連打、両手の和音、オリジナルのワルツ。すべてコードから生成しており、著作権のある曲は含んでいません。

## 動作確認状況（2026-11-27）

確認環境: macOS 26.6 / Apple Swift 6.1.2 (Command Line Tools) / Kontrol S61 MK3 / NIHardwareConnectionService 2.1.5 (R14)

| 項目 | 状態 |
|---|---|
| 練習判定・MIDIファイル解析・サンプル曲 | ✅ 自動テスト済み |
| NIサービスとの通信手順（偽サービス相手） | ✅ 自動テスト済み（接続、フォーカス、LED送信、再接続、終了時の消灯、更新の間引き） |
| CoreMIDI入力（仮想ソース） | ✅ 自動テスト済み（受信順序、和音、抜き差し後の再接続） |
| 実機S61 MK3 のMIDIポート検出 | ✅ `KONTROL S61 MK3 Main / DAW / Ext` を検出 |
| 実機NIサービスへの hello / シンボル表の取得 | ✅ 必要な4シンボルを名前で解決できた |
| 実機への `connect_device` と LED 送信 | ✅ 接続できた。サービスも落ちなかった。⚠️ ただし白（0x44）を含むフレームは、サービスに丸ごと拒否されていた（下記） |
| **白（打鍵済みの鍵）を含むフレーム** | 🔧 **修正済み・実機目視は未確認**: 旧版は白を `0x44` で送っていた。サービスの色表（`NI::NHL2::LEDColor`、バイナリから読み取り: 0〜16、30 Grey、31 White）に色番号17は無い。そのためフレーム全体が `Arguments cannot be parsed` で捨てられ、キーボードは直前のフレームを表示し続けていた（NIサービスのログで469件以上を確認。いずれも0x44〜0x47を含むフレーム）。白を `0x7C`（31）に修正し、全色がこの表に入ることをテストで固定した |
| **LED送信中も鍵盤のMIDI入力が届くか** | ✅ **実機で確認**（`kontrol-probe scale`: 実際の打鍵で C4→D4→…→C5 の8ステップを完走。LED接続を保ったまま31回の打鍵がすべて届き、終了時に消灯） |
| **基本の点灯移動（青いC4を押すとD4へ移る）** | ✅ **実機で目視確認**（ユーザー報告。ログでも C4→C5 の完走と終了時の消灯を確認） |
| 白鍵だけの和音（固定6鍵 C3/E3/G3 緑 + C4/E4/G4 青） | ✅ 6鍵とも点灯（目視） |
| **黒鍵の点灯** | ⚠️ **既知の問題（未解決）**: 黒鍵B♭2/A♯4は送信しても消灯（固定テスト・曲冒頭とも目視）。この時のフレームは白を含まず、サービスに受理されていた（ログにエラー無し）。サービスは受け取った [音番号, 色] をそのままキーボードへ転送しており（`lightguide_observer::model_changed`）、描画はキーボード本体が行う。マニュアルには「Light Guide は Play Assist（Scale）の設定も反映し、スケール外の鍵は消灯する」とある。既定のスケールは C Major で、白鍵だけが点き黒鍵だけが消える今回の現象と一致する。ただし、実機の Scale 状態は読み取り専用では取得できず、**未確認の仮説**。設定は変更していない |
| 全色・強度の見え方、同音連打・ペダル、抜き差し | ⏳ 未確認 |
| S49 / S88 MK3、別バージョンのNIサービス | ❓ 未検証 |

実機での確認手順は [docs/HARDWARE_TESTING.md](docs/HARDWARE_TESTING.md) にまとめています。

## Macのセットアップ

必要なもの:
- macOS 13 以降
- Swift 6 ツールチェーン。Xcode 16 以降、または Command Line Tools（`xcode-select --install`）。Xcode 本体はなくてもビルドできます。
- 実機で光らせる場合:
  - Native Instruments の **Native Access** で入れたドライバと **Hardware Connection Service**（Komplete Kontrol 3 と一緒にインストールされます）
  - Kontrol S61 MK3 を USB で接続

```sh
git clone https://github.com/70ki8suda/kontrol-midi-light-navigation-practice.git
cd kontrol-midi-light-navigation-practice
swift run KontrolPractice          # アプリを起動
# または .app を作る
./scripts/build-app.sh && open "dist/Kontrol Practice.app"
```

**手持ちのMIDIファイルを読み込む方法**（どれでも同じ曲として読み込まれます）

```sh
swift run KontrolPractice "/path/to/song.mid"                    # 起動引数で渡す
KONTROL_MIDI_FILE="/path/to/song.mid" swift run KontrolPractice   # 環境変数で渡す
open -a "dist/Kontrol Practice.app" "/path/to/song.mid"          # .app で開く（Finderの「このアプリケーションで開く」も可）
```

アプリ内の「MIDIファイルを開く…」からも読み込めます。練習は自動では始まらないので、「開始」を押してください。個人の譜面や変換したMIDIは `LocalSongs/` に置くか、リポジトリの外に置いてください。`.gitignore` で PDF / MusicXML / ルート直下の `.mid` を除外しています。

**実機で使うときの注意**
- 練習中は **Komplete Kontrol（アプリ・プラグイン）と、NI連携しているDAWを終了してください**。LEDの「フォーカス」を奪い合うため、光らなくなります。Komplete Kontrol はウィンドウなしでも動いていることがあるので、アクティビティモニタで確認してください。
- 鍵盤のオクターブシフトは 0 のまま使ってください。シフトしたときのLED位置は未確認です。
- 既知の制限: NIサービスとの接続処理の途中でアプリを終了したり、ライトの出力先を切り替えたりすると、最大で数秒待たされることがあります（各通信のタイムアウトは2秒です）。
- このアプリは NI のサービスを停止・再起動しません。SIP の変更、ファームウェアの書き換え、ドライバの差し替えもしません。

## 実機プローブ（CLI）

```sh
swift run kontrol-probe status --hello   # MIDIポートと、NIサービスが認識している機器を表示（読み取りのみ、LEDは触らない）
swift run kontrol-probe scale            # C4を点灯 → C4を弾くとD4を点灯 → … → C5
swift run kontrol-probe scale --sim      # 実機なし。標準入力に C4 / 60 などと打って試す
swift run kontrol-probe palette --seconds 10   # 色見本を表示。--raw 0x2C,0x2D,... で任意のバイト値も送れる
swift run kontrol-probe practice sample:3 --sound
swift run kontrol-probe practice path/to/song.mid --hand right --hold --preview
swift run kontrol-probe samples export ./Samples   # サンプル曲を .mid で書き出す
```

`Ctrl-C` で終了すると、LEDを消してから終わります。ログには、LEDを更新してから打鍵が届くまでの時間（ms）も表示されます。

## 仕組み

```
CoreMIDI (KONTROL S61 MK3 Main) ──► MIDIInput ──► PracticeEngine（判定） ──► LightGuideFrame
                                     │                                      │
                                     └─► SoundEngine / MIDIOutput            ├─► SimulatedLightGuide（画面）
                                                                            └─► ODRLightGuide ─► NIHardwareConnectionService ─► Light Guide
```

| モジュール | 内容 |
|---|---|
| `KontrolPracticeCore` | 純粋なロジック: 待機判定 `PracticeEngine`、SMFの読み書き、曲の組み立て（和音のまとめ、左右の手の推定）、サンプル曲 |
| `KontrolHardware` | CoreMIDI入出力、内蔵音源、MessagePack、NIサービス用クライアント `ODRLightGuide` |
| `KontrolPractice` | SwiftUIアプリ |
| `kontrol-probe` | 実機プローブとターミナルでの練習用CLI |

### 非公式のNI連携について

MK3 の USB デバイスは NIHardwareConnectionService が占有しています。このアプリは NI 純正ソフトと同じく、そのサービスの**クライアントの1つ**として次の手順でLEDを光らせます。
1. ローカルの Unix ソケット `/Users/Shared/Native Instruments/com.native-instruments.odr_agent.kks` に接続します。
2. 長さ付きの msgpack-RPC で `instance_hello` を送り、返ってきた `symbol_registry` から `connect_device`、`client_request_focus`、`client_lightguide_set_leds` のメソッド番号を名前で引きます。
3. 機器に接続し、LEDを書き込むたびに先にフォーカスを要求してから、128音ぶんの色を送ります。

この方式では HID の「legacy LED mode」を使いません。legacy LED mode は鍵盤のMIDI入力を止めてしまう問題があるため、避けています。

プロトコルの知識は、コミュニティによる解析報告 [tillt/KompleteSynthesia discussion #29](https://github.com/tillt/KompleteSynthesia/discussions/29) から得ました（関連: [tillt/KompleteSynthesia](https://github.com/tillt/KompleteSynthesia) (MIT)、[mtibke/kontrol-lightguide](https://github.com/mtibke/kontrol-lightguide) (MIT, Linux/HID)）。実装はこのリポジトリで独自に書いたもので、それらのコードは含んでいません。

### 画面とキーボードの光を一致させる仕組み

画面の鍵盤と実機に送る光は、同じ1つのフレーム（`LightGuideDisplay` / `PracticeLightSession`）から作ります。練習状態を変える操作はすべて新しいフレームを返し、アプリはそれを画面と実機の両方へ同時に渡します。どちらか一方だけが古い表示のまま残ることはありません。各フレームには連番があり、`KONTROL_DIAG_LOG=/path/to/log` を付けて起動すると、画面に出したフレームと実機へ書き込んだフレームを同じ連番で照合できます。サービスからの通知も同じログに記録されます。

ただし、書き込みに成功しても、キーボードがその通りに表示したとは限りません。上の「黒鍵の点灯」の問題を参照してください。

診断用の読み取りコマンド（`kontrol-probe`）:
- `inspect <file.mid>`: 曲 → ステップ → 光 → 送信バイトを表示（読み取りのみ）
- `light <notes…> [--left …]`: 指定した鍵盤だけを光らせる
- `listen`: MIDI入力だけを表示（LEDは触らない）
- `settings`: NIサービスの `get_device_properties` / `get_device_settings` を読む（接続・フォーカス・LED書き込みなし）

## 開発

```sh
swift build
swift test                      # 判定・SMF・msgpack・NIプロトコル（偽サービス）・CoreMIDI（仮想ソース）
KONTROL_FORCE_SIMULATION=1 swift run KontrolPractice   # 実機があっても模擬モードで起動
KONTROL_SNAPSHOT=/tmp/shot.png swift run KontrolPractice  # 自分のウィンドウをPNGに書き出して終了（UI確認用）
```

- 判定ロジックを変えるときは `Tests/KontrolPracticeCoreTests/PracticeEngineTests.swift` にテストを追加してください。
- NIサービスとの通信は `FakeODRService`（テスト用のソケットサーバ）で検証しています。

## ライセンス

[MIT](LICENSE)。同梱のサンプル曲も、このプロジェクトのために作ったオリジナルで、MITライセンスで配布します。

---

## English

A wait-mode practice app for the Komplete Kontrol S61 MK3 on macOS. It lights the next key or chord on the Light Guide and waits until you play it.

**Features**
- Chords: every note is required. Any order is accepted, or you can choose to require holding the notes together.
- Repeated notes need a fresh key strike.
- Dropped note-offs are tolerated.
- Supports MIDI files (type 0/1), track and hand selection, and transposition.
- Start, stop, reset and seeking.
- Shows the position as step, measure and beat.
- MIDI input auto-selects the Kontrol "Main" port and reconnects after the keyboard is unplugged and plugged back in.
- Sound comes from the built-in macOS piano, or can be sent to any MIDI output.
- Simulation mode: use the on-screen keyboard or the computer keyboard.
- All LEDs turn off when you stop or quit.

**How the lights work**
- The app connects to NIHardwareConnectionService's local socket as a client, the same way NI's own software does. MIDI input keeps working through CoreMIDI.
- Status: the protocol handshake and LED writes are accepted by the real service (2.1.5 R14) with a connected S61 MK3.
- Still unverified: whether the LEDs visibly light as intended, and whether key MIDI keeps arriving while they are lit. See [docs/HARDWARE_TESTING.md](docs/HARDWARE_TESTING.md).

**Run it**

```sh
swift run KontrolPractice
swift run kontrol-probe scale
```

You need macOS 13+ and Swift 6 (Xcode 16 or the Command Line Tools). Quit Komplete Kontrol while practising, because it takes Light Guide focus.

**Safety**: the app never stops NI services, never touches SIP or firmware, and never claims the USB/HID interface.

License: MIT. Not affiliated with Native Instruments.
