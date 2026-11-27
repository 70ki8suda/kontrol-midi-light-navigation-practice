# 実機確認チェックリスト / Hardware test checklist

Kontrol S61 MK3 を接続した Mac で、上から順に確認してください。結果（✅/❌、気づいたこと、`kontrol-probe` のログ）は Issue に貼ってもらえると助かります。

## 0. 準備

- Komplete Kontrol のアプリ・プラグインと、NI連携しているDAWをすべて終了します。アクティビティモニタで `Komplete Kontrol` が残っていないか確認してください。
- 鍵盤のオクターブシフトを 0 にします。

## 1. 検出（読み取りのみ）

```sh
swift run kontrol-probe status --hello
```

- [ ] `KONTROL S61 MK3 Main` が MIDI ソースに出る
- [ ] `Devices reported by the service` に `KONTROL S61 MK3 pid=0x2110` が出る
- [ ] `symbols ODRSymbols(...)` が表示され、エラーが出ない

## 2. 色見本

```sh
swift run kontrol-probe palette --seconds 15
```

C2 から順に、各色を4段階（下位2bitの強度 0〜3）で表示します。ログの `C2 ← 0x4` などと、実際の色を見比べてください。

- [ ] C2〜 の鍵盤が光る
- [ ] 赤・橙・黄・緑・青・紫・ピンク・白の順に見える
- [ ] 強度 0/1/2/3 の見え方をメモする。このアプリは「明るい = 下位bit 0」「薄い = 下位bit 1」と仮定しています
- [ ] 15秒後に全部消える

## 3. ド→レ→ミ プローブ（LEDとMIDI入力の両立）

> 2026-11-27 の実機結果: ログ上は完走しました（C4→C5 の8ステップ、LED接続を維持したまま打鍵31回がすべて届き、終了時に消灯）。光った位置を目で確認した結果は未記録です。

```sh
swift run kontrol-probe scale --sound
```

- [ ] C4 だけが青く光る
- [ ] C4 を弾くと C4 が消えて D4 が光る（ログに `MIDI note-on C4 (60) …` が出る）
- [ ] 間違った鍵盤を弾くと `✗` が出て、光っている鍵盤は変わらない
- [ ] C5 まで進むと `finished` と表示され、LEDが消える
- [ ] 途中で `Ctrl-C` を押すとLEDが消える
- [ ] 速く弾いても取りこぼさない（ログの ms 値もメモ）

## 4. 和音・同音連打・ペダル

```sh
swift run kontrol-probe practice sample:3 --sound    # 両手の和音
swift run kontrol-probe practice sample:2 --sound    # 同音連打
swift run kontrol-probe practice sample:3 --hold     # 同時押さえモード
```

- [ ] 和音は全部の音を押すまで進まない
- [ ] 同音連打は、押し直すたびに1つずつ進む
- [ ] サステインペダルを踏んだままでも、勝手に進まない

## 5. 抜き差し

- [ ] `scale` の実行中に USB を抜くと、ログに `MIDI sources` の変化と `light guide` の状態変化が出る
- [ ] 挿し直すと、また光り、入力も届く

## 6. アプリ

```sh
swift run KontrolPractice
```

- [ ] ライトが「Kontrol MK3 (NI service, unofficial)」になり、`connected: Kontrol S61 MK3 …` と表示される
- [ ] 開始すると実機と画面の両方が光る
- [ ] アプリを終了するとLEDが消える
