import KontrolHardware
import KontrolPracticeCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var importing = false

    var body: some View {
        HSplitView {
            sidebar
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 380)
            main
                .frame(minWidth: 640)
        }
        .frame(minWidth: 960, minHeight: 560)
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "mid") ?? .data, UTType(filenameExtension: "midi") ?? .data, .midi]) { result in
            if case .success(let url) = result { model.openMIDIFile(url) }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        Form {
            Section("曲 / Song") {
                Picker("曲", selection: $model.selectedSongID) {
                    ForEach(model.songSources) { Text($0.title).tag($0.id) }
                }
                Button("MIDIファイルを開く… / Open MIDI file…") { importing = true }
                if let error = model.loadError {
                    Text(error).foregroundStyle(.red).font(.caption)
                }
                if model.tracks.count > 1 {
                    ForEach(model.tracks) { track in
                        Toggle(isOn: Binding(
                            get: { !model.excludedTracks.contains(track.index) },
                            set: { on in if on { model.excludedTracks.remove(track.index) } else { model.excludedTracks.insert(track.index) } }
                        )) {
                            Text("\(track.name.isEmpty ? "Track \(track.index)" : track.name) · \(track.noteCount) notes\(track.hand.map { $0 == .left ? " · L" : " · R" } ?? "")")
                                .font(.callout)
                        }
                    }
                }
                Picker("手 / Hands", selection: $model.handChoice) {
                    ForEach(HandChoice.allCases) { Text($0.label).tag($0) }
                }
                Stepper("移調 / Transpose: \(model.transpose > 0 ? "+" : "")\(model.transpose)", value: $model.transpose, in: -36...36)
                if model.outOfRangeNotes > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(model.outOfRangeNotes) 音が鍵盤の範囲外です / notes are outside \(NoteName.name(model.keyboardRange.lowerBound))–\(NoteName.name(model.keyboardRange.upperBound))")
                            .font(.caption).foregroundStyle(.orange)
                        if let t = model.suggestedTranspose, t != model.transpose {
                            Button("\(t > 0 ? "+" : "")\(t) 移調して収める / Fit by transposing") { model.transpose = t }
                                .font(.caption)
                        }
                    }
                }
            }

            Section("練習 / Practice") {
                Picker("和音 / Chords", selection: $model.chordMode) {
                    Text("順不同でOK / Any order").tag(PracticeOptions.ChordMode.accumulate)
                    Text("同時に押さえる / Hold together").tag(PracticeOptions.ChordMode.holdTogether)
                }
                Toggle("次の音を薄く表示 / Preview next step", isOn: $model.showPreview)
            }

            Section("接続 / Connection") {
                Picker("ライト / Light guide", selection: $model.lightBackend) {
                    ForEach(LightBackend.allCases) { Text($0.label).tag($0) }
                }
                HStack {
                    Circle().fill(model.lightStatus.isConnected ? Color.green : Color.orange).frame(width: 8, height: 8)
                    Text(model.lightStatus.description).font(.caption).lineLimit(3)
                }
                if model.lightBackend == .niService {
                    Button("ライトを再接続 / Reconnect lights") { model.reconnectLights() }
                }
                Picker("MIDI入力 / MIDI input", selection: $model.midiSelection) {
                    Text("自動 / Auto (Kontrol Main)").tag(MIDISourceSelection.auto)
                    Text("すべて / All sources").tag(MIDISourceSelection.all)
                    ForEach(model.midiSources) { s in
                        Text(s.name).tag(MIDISourceSelection.source(uniqueID: s.uniqueID, name: s.name))
                    }
                }
                Text(model.listeningTo.isEmpty ? "入力なし — 画面の鍵盤かPCキーボードで模擬 / No input: use on-screen or computer keys" : "受信中 / Listening: \(model.listeningTo.map(\.name).joined(separator: ", "))")
                    .font(.caption).foregroundStyle(.secondary)
                if let e = model.midiError { Text(e).font(.caption).foregroundStyle(.red) }
            }

            Section("音 / Sound") {
                Picker("音 / Sound", selection: $model.soundMode) {
                    Text(SoundMode.off.label).tag(SoundMode.off)
                    Text(SoundMode.builtInPiano.label).tag(SoundMode.builtInPiano)
                    ForEach(model.midiDestinations) { d in
                        Text(SoundMode.midiOut(uniqueID: d.uniqueID, name: d.name).label).tag(SoundMode.midiOut(uniqueID: d.uniqueID, name: d.name))
                    }
                }
                if let e = model.soundError { Text(e).font(.caption).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: Main

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            transport
            KeyboardView(
                range: model.keyboardRange,
                frame: model.frame,
                pressed: model.pressedKeys,
                onPress: { model.receive(.noteOn(channel: 0, pitch: $0, velocity: 90), playSound: true) },
                onRelease: { model.receive(.noteOff(channel: 0, pitch: $0), playSound: true) }
            )
            .frame(minHeight: 150, idealHeight: 190, maxHeight: 240)
            legend
            Spacer(minLength: 0)
            Text("非公式ツール: Native Instruments とは無関係です。PCキー A W S E D F T G Y H U J K = C4〜C5、Z/X でオクターブ、Space で開始/停止。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(20)
    }

    private var header: some View {
        let pos = model.engine.position
        return VStack(alignment: .leading, spacing: 6) {
            Text(model.engine.song.title.isEmpty ? "曲が選択されていません" : model.engine.song.title)
                .font(.title2.weight(.semibold))
            HStack(spacing: 18) {
                Label(stateText, systemImage: stateIcon)
                Text("ステップ \(min(pos.stepIndex + 1, pos.stepCount)) / \(pos.stepCount)")
                Text("小節 \(pos.measure) · 拍 \(pos.beat)")
                Text("正解 \(model.engine.stats.correctNotes) · ミス \(model.engine.stats.wrongNotes)")
                if !model.lastEvent.isEmpty { Text(model.lastEvent).foregroundStyle(.orange) }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            targetLine
        }
    }

    private var targetLine: some View {
        let index = model.engine.currentStepIndex
        let steps = model.engine.song.steps
        let text: String
        if model.isRunning, index < steps.count {
            let lights = model.engine.lights
            text = "次に押す / Press: " + steps[index].notes.map { note -> String in
                let done: Bool
                if case .satisfied? = lights[note.pitch] { done = true } else { done = false }
                return "\(NoteName.name(note.pitch))\(note.hand == .left ? "(L)" : "(R)")\(done ? "✓" : "")"
            }.joined(separator: "  ")
        } else {
            text = " "
        }
        return Text(text).font(.title3.monospaced())
    }

    private var stateText: String {
        switch model.engine.state {
        case .idle: return "待機 / Ready"
        case .waiting: return "練習中 / Waiting for you"
        case .stopped: return "停止中 / Stopped"
        case .finished: return "完了 / Finished"
        }
    }

    private var stateIcon: String {
        switch model.engine.state {
        case .idle: return "pause.circle"
        case .waiting: return "hourglass"
        case .stopped: return "stop.circle"
        case .finished: return "checkmark.circle"
        }
    }

    private var transport: some View {
        HStack(spacing: 10) {
            Button { model.isRunning ? model.stop() : model.start() } label: {
                Label(model.isRunning ? "停止" : "開始", systemImage: model.isRunning ? "stop.fill" : "play.fill")
                    .frame(minWidth: 70)
            }
            .keyboardShortcut(.return, modifiers: [])
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(model.engine.song.steps.isEmpty)
            .help("開始/停止 (Return) / Start or stop")

            Button { model.reset() } label: { Label("リセット", systemImage: "backward.end.fill") }
                .controlSize(.large).help("最初に戻る / Reset to the beginning")
            Button { model.step(by: -1) } label: { Image(systemName: "chevron.left") }
                .controlSize(.large).help("前のステップ / Previous step")
            Button { model.step(by: 1) } label: { Image(systemName: "chevron.right") }
                .controlSize(.large).help("次のステップ / Skip step")
            Button { model.listen() } label: { Label("お手本", systemImage: "speaker.wave.2.fill") }
                .controlSize(.large).help("次に押す音を鳴らす / Listen to the target notes")
                .disabled(model.soundMode == .off)

            if model.engine.song.steps.count > 1 {
                Slider(value: Binding(
                    get: { Double(min(model.engine.currentStepIndex, model.engine.song.steps.count - 1)) },
                    set: { model.seek(to: Int($0.rounded())) }
                ), in: 0...Double(model.engine.song.steps.count - 1))
                .frame(minWidth: 160)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 16) {
            legendItem(model.palette.rightTarget, "右手 / Right")
            legendItem(model.palette.leftTarget, "左手 / Left")
            legendItem(model.palette.satisfied, "押した和音音 / Pressed chord note")
            if model.showPreview { legendItem(model.palette.rightPreview, "次 / Next") }
            legendItem(model.palette.wrongNote, "ミス / Wrong note")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ color: GuideColor, _ text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color.swiftUIColor).frame(width: 18, height: 8)
            Text(text)
        }
    }
}
