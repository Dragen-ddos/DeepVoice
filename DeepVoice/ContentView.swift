import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var voice: VoiceEngine

    private let accent = Color(red: 0.45, green: 0.55, blue: 1.0)

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.05, green: 0.06, blue: 0.12),
                                    Color(red: 0.10, green: 0.08, blue: 0.20)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 26) {
                    header
                    powerButton
                    micStatus
                    depthPicker
                    monitorCard
                    probaCard
                    honestNote
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
            }
        }
        .alert("DeepVoice", isPresented: Binding(
            get: { voice.errorMessage != nil },
            set: { if !$0 { voice.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(voice.errorMessage ?? "")
        }
    }

    // MARK: Части экрана

    private var header: some View {
        VStack(spacing: 6) {
            Text("DeepVoice")
                .font(.system(size: 34, weight: .bold, design: .rounded))
            Text("Естественный глубокий голос")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var powerButton: some View {
        Button {
            voice.isRunning ? voice.stop() : voice.start()
        } label: {
            ZStack {
                Circle()
                    .stroke(accent.opacity(0.35), lineWidth: 2)
                    .scaleEffect(1 + CGFloat(voice.level) * 0.25)
                    .animation(.easeOut(duration: 0.1), value: voice.level)
                Circle()
                    .fill(voice.isRunning ? accent : Color.white.opacity(0.08))
                    .padding(14)
                VStack(spacing: 8) {
                    Image(systemName: "power")
                        .font(.system(size: 44, weight: .semibold))
                    Text(voice.isRunning ? "Выключить" : "Включить")
                        .font(.title3.weight(.semibold))
                }
                .foregroundStyle(.white)
            }
            .frame(width: 210, height: 210)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact, trigger: voice.isRunning)
    }

    private var micStatus: some View {
        HStack(spacing: 10) {
            Image(systemName: voice.isRunning ? "mic.fill" : "mic.slash")
                .foregroundStyle(voice.isRunning ? .green : .secondary)
            Text(voice.isRunning ? "Микрофон работает" : "Микрофон выключен")
                .font(.callout)
            Spacer()
            LevelBars(level: voice.isRunning ? voice.level : 0, color: accent)
                .frame(width: 90, height: 22)
        }
        .card()
    }

    private var depthPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Глубина")
                .font(.headline)
            Picker("Глубина", selection: $voice.depth) {
                ForEach(VoiceEngine.Depth.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .card()
    }

    private var monitorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Слышать себя в наушниках", isOn: $voice.monitorEnabled)
                .tint(accent)
            Text(voice.headphonesConnected
                 ? "Наушники подключены. Лучше проводные: у Bluetooth задержка заметнее."
                 : "Наушники не подключены — живое прослушивание выключено, чтобы не было свиста. Запишите пробу ниже.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .card()
    }

    private var probaCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Проба голоса")
                .font(.headline)
            HStack(spacing: 12) {
                Button {
                    voice.isRecording ? voice.stopRecording() : voice.startRecording()
                } label: {
                    Label(voice.isRecording ? "Стоп" : "Записать",
                          systemImage: voice.isRecording ? "stop.fill" : "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(voice.isRecording ? .red : accent)
                .disabled(!voice.isRunning)

                Button {
                    voice.isPlaying ? voice.stopPlayback() : voice.playRecording()
                } label: {
                    Label(voice.isPlaying ? "Стоп" : "Прослушать",
                          systemImage: voice.isPlaying ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(!voice.hasRecording || voice.isRecording)
            }
            Text(voice.isRunning
                 ? "До 15 секунд. Запись хранится только на телефоне и стирается при следующей."
                 : "Сначала нажмите «Включить».")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .card()
    }

    private var honestNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle")
            Text("Изменённый голос звучит только внутри DeepVoice. TikTok и другие приложения получают ваш обычный голос: iOS не позволяет подменять микрофон для других приложений.")
                .font(.footnote)
        }
        .foregroundStyle(.secondary)
        .card()
    }
}

// MARK: Индикатор громкости

private struct LevelBars: View {
    let level: Float
    let color: Color
    private let count = 7

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                let threshold = Float(i) / Float(count)
                Capsule()
                    .fill(level > threshold ? color : Color.white.opacity(0.15))
                    .frame(height: 6 + CGFloat(i) * 2.3)
            }
        }
        .animation(.easeOut(duration: 0.08), value: level)
    }
}

private extension View {
    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 18))
    }
}
