# 実機確認チェックリスト / Hardware test checklist

Kontrol S61 MK3 を接続した Mac で、上から順に確認してください。結果（✅/❌、気づいたこと、`kontrol-probe` のログ）は Issue に貼ってもらえると助かります。

## 0. 準備

- Komplete Kontrol のアプリ・プラグインと、NI連携しているDAWをすべて終了します。アクティビティモニタで `Komplete Kontrol` が残っていないか確認してください。
- 鍵盤のオクターブシフトを 0 にします。
- 黒鍵が光らない場合は、本体の Play Assist で次の設定にします（2026-11-28 に黒鍵が光った設定）: PLAY ASSIST → SHIFT + Button 7（Keyboard）→ Knob 2（Bank）= Main / Knob 3（Type）= Chrom → PLAY ASSIST 画面を離れる。操作中は練習アプリとプローブを終了しておきます。手順の詳細は README の「キーボード側の設定」を参照してください。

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

> 2026-11-27 の実機結果（S61 MK3、NIサービス 2.1.5 R14）: 青いC4を押すとD4へ光が移ることを目視で確認しました（ユーザー報告）。ログ上も C4→C5 の8ステップを完走し、LED接続を維持したまま打鍵31回がすべて届き、終了時に消灯しています。ミスした鍵盤で光が変わらないかと、速弾きでの取りこぼしは、目視ではまだ確認していません。

```sh
swift run kontrol-probe scale --sound
```

- [x] C4 が青く光る（2026-11-27 目視）
- [x] C4 を弾くと D4 へ光が移る（2026-11-27 目視、ログに `MIDI note-on C4 (60) …`）
- [ ] 間違った鍵盤を弾くと `✗` が出て、光っている鍵盤は変わらない
- [x] C5 まで進むと `finished` と表示され、LEDが消える（2026-11-27 ログで確認）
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

## 4b. 黒鍵を含む和音（曲の冒頭）

> 2026-11-28 の実機結果（S61 MK3、NIサービス 2.1.5 R14）: 本体の Play Assist が C Major のときは、黒鍵 B♭2/A♯4 が消灯していた（固定テスト・曲冒頭とも目視）。Keyboard mode・Bank Main・Type Chrom にして PLAY ASSIST 画面を離れ、同じ曲を開始すると、冒頭の緑 B♭2 と青 A4 が両方光った（ユーザー目視）。そのセッションのログでは、送信374フレームのうち191フレームが黒鍵を含み、曲は92ステップ目まで進んだ。サービスの拒否は0件。C Major の選択状態との競合が強く示唆される。ただし、Keyboard mode への切り替えと画面の移動も同時に行っており、個別には切り分けていない。本体内部での原因も確認していない。

- [x] Keyboard mode・Bank Main・Type Chrom の設定で、曲冒頭の B♭2（緑）と A4（青）が両方光る（2026-11-28 目視）
- [ ] 曲の最後まで、画面と実機の光が一致し続ける
- [ ] 他のスケール設定、S49 / S88 での挙動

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
