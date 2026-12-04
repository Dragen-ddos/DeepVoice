import AVFoundation
import AudioToolbox
import Combine

/// Обработка голоса в реальном времени:
/// микрофон → понижение тона → эквалайзер (глубина) → компрессор → наушники / запись пробы.
/// Голос никуда не отправляется. Проба пишется во временный файл на телефоне и стирается при новой записи.
final class VoiceEngine: NSObject, ObservableObject, AVAudioPlayerDelegate {

    enum Depth: String, CaseIterable, Identifiable {
        case light, medium, strong
        var id: String { rawValue }
        var title: String {
            switch self {
            case .light: return "Слегка"
            case .medium: return "Средне"
            case .strong: return "Сильно"
            }
        }
        /// Понижение тона в центах (100 центов = 1 полутон).
        var cents: Float {
            switch self {
            case .light: return -150
            case .medium: return -250
            case .strong: return -350
            }
        }
        /// Подъём низких частот, дБ.
        var bassGain: Float {
            switch self {
            case .light: return 2.5
            case .medium: return 3.5
            case .strong: return 4.5
            }
        }
    }

    // MARK: Состояние для интерфейса

    @Published private(set) var isRunning = false
    @Published private(set) var level: Float = 0          // 0…1, громкость с микрофона
    @Published private(set) var headphonesConnected = false
    @Published private(set) var isRecording = false
    @Published private(set) var isPlaying = false
    @Published private(set) var hasRecording = false
    @Published var monitorEnabled = true { didSet { updateMonitor() } }
    @Published var depth: Depth = .medium { didSet { applyDepth() } }
    @Published var errorMessage: String?

    // MARK: Аудиоузлы

    private let engine = AVAudioEngine()
    private let pitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 5)
    private let compressor = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: kAudioUnitSubType_DynamicsProcessor,
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0))

    private let fileLock = NSLock()
    private var recordFile: AVAudioFile?
    private var recordTimer: Timer?
    private var player: AVAudioPlayer?
    private var resumeAfterInterruption = false

    private let maxRecordSeconds: TimeInterval = 15
    private var recordingURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("deepvoice-proba.caf")
    }

    override init() {
        super.init()
        engine.attach(pitch)
        engine.attach(eq)
        engine.attach(compressor)
        setupEQ()
        setupCompressor()
        applyDepth()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(routeChanged),
                       name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(interrupted(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(engineConfigChanged),
                       name: .AVAudioEngineConfigurationChange, object: engine)
        updateHeadphones()
    }

    // MARK: Включить / выключить

    func start() {
        guard !isRunning else { return }
        AVAudioApplication.requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard granted else {
                    self.errorMessage = "Нет доступа к микрофону. Разрешите его: Настройки → Приложения → DeepVoice → Микрофон."
                    return
                }
                do {
                    try self.configureSession()
                    try self.startEngine()
                } catch {
                    self.stopEngineOnly()
                    self.errorMessage = "Не удалось запустить микрофон: \(error.localizedDescription)"
                }
            }
        }
    }

    func stop() {
        if isRecording { stopRecording() }
        stopEngineOnly()
        if !isPlaying {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func configureSession() throws {
        let session = AVAudioSession.sharedInstance()
        // Без .allowBluetooth (HFP): иначе iOS переключится на плохой микрофон гарнитуры.
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setPreferredSampleRate(48_000)
        try session.setPreferredIOBufferDuration(0.005)   // ~5 мс буфер — минимальная задержка
        try session.setActive(true)
        updateHeadphones()
    }

    private func startEngine() throws {
        engine.stop()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "DeepVoice", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "микрофон недоступен"])
        }

        engine.disconnectNodeOutput(input)
        engine.disconnectNodeOutput(pitch)
        engine.disconnectNodeOutput(eq)
        engine.disconnectNodeOutput(compressor)

        engine.connect(input, to: pitch, format: format)
        engine.connect(pitch, to: eq, format: format)
        engine.connect(eq, to: compressor, format: format)
        engine.connect(compressor, to: engine.mainMixerNode, format: format)

        compressor.removeTap(onBus: 0)
        compressor.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.handle(buffer)
        }

        applyDepth()
        updateMonitor()
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    private func stopEngineOnly() {
        compressor.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        level = 0
    }

    // MARK: Звук

    private func setupEQ() {
        let b = eq.bands
        // 0. Убираем гул и стук ниже 70 Гц.
        b[0].filterType = .highPass
        b[0].frequency = 70
        b[0].bypass = false
        // 1. Низы — «грудной» объём (усиление задаётся профилем).
        b[1].filterType = .lowShelf
        b[1].frequency = 160
        b[1].bypass = false
        // 2. Тёплая плотность голоса.
        b[2].filterType = .parametric
        b[2].frequency = 260
        b[2].bandwidth = 1.2
        b[2].gain = 1.5
        b[2].bypass = false
        // 3. Разборчивость согласных.
        b[3].filterType = .parametric
        b[3].frequency = 3000
        b[3].bandwidth = 1.0
        b[3].gain = 1.0
        b[3].bypass = false
        // 4. Чуть смягчаем верх, чтобы не было «металла».
        b[4].filterType = .highShelf
        b[4].frequency = 7500
        b[4].gain = -1.5
        b[4].bypass = false
        eq.globalGain = 0
    }

    private func setupCompressor() {
        // Мягкая компрессия: шёпот становится слышнее, крик не хрипит.
        let au = compressor.audioUnit
        func set(_ id: AudioUnitParameterID, _ value: AudioUnitParameterValue) {
            AudioUnitSetParameter(au, id, kAudioUnitScope_Global, 0, value, 0)
        }
        set(kDynamicsProcessorParam_Threshold, -22)
        set(kDynamicsProcessorParam_HeadRoom, 8)
        set(kDynamicsProcessorParam_ExpansionRatio, 1)
        set(kDynamicsProcessorParam_AttackTime, 0.004)
        set(kDynamicsProcessorParam_ReleaseTime, 0.12)
        set(kDynamicsProcessorParam_OverallGain, 3)
    }

    private func applyDepth() {
        pitch.pitch = depth.cents
        pitch.rate = 1.0
        pitch.overlap = 12          // выше качество, меньше «робота» (по умолчанию 8)
        eq.bands[1].gain = depth.bassGain
    }

    private func updateMonitor() {
        // Без наушников звук в динамик не выводим: будет свист и эхо.
        let on = monitorEnabled && headphonesConnected && !isPlaying
        engine.mainMixerNode.outputVolume = on ? 1 : 0
    }

    /// Вызывается ~45 раз в секунду не на основном потоке.
    private func handle(_ buffer: AVAudioPCMBuffer) {
        if let data = buffer.floatChannelData, buffer.frameLength > 0 {
            let n = Int(buffer.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += data[0][i] * data[0][i] }
            let rms = sqrt(sum / Float(n))
            let db = 20 * log10(max(rms, 0.000_01))
            let norm = max(0, min(1, (db + 55) / 50))
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.level = self.level * 0.6 + norm * 0.4
            }
        }
        fileLock.lock()
        if let file = recordFile {
            do { try file.write(from: buffer) } catch { recordFile = nil }
        }
        fileLock.unlock()
    }

    // MARK: Проба: записать и прослушать

    func startRecording() {
        guard isRunning, !isRecording else { return }
        stopPlayback()
        try? FileManager.default.removeItem(at: recordingURL)
        let format = compressor.outputFormat(forBus: 0)
        do {
            let file = try AVAudioFile(forWriting: recordingURL, settings: format.settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            fileLock.lock(); recordFile = file; fileLock.unlock()
            isRecording = true
            hasRecording = false
            recordTimer = Timer.scheduledTimer(withTimeInterval: maxRecordSeconds, repeats: false) { [weak self] _ in
                self?.stopRecording()
            }
        } catch {
            errorMessage = "Не удалось начать запись: \(error.localizedDescription)"
        }
    }

    func stopRecording() {
        recordTimer?.invalidate()
        recordTimer = nil
        fileLock.lock(); recordFile = nil; fileLock.unlock()   // файл закрывается
        isRecording = false
        hasRecording = FileManager.default.fileExists(atPath: recordingURL.path)
    }

    func playRecording() {
        guard hasRecording else { return }
        if isRecording { stopRecording() }
        do {
            if !isRunning { try configureSession() }
            let p = try AVAudioPlayer(contentsOf: recordingURL)
            p.delegate = self
            player = p
            isPlaying = true
            updateMonitor()
            p.play()
        } catch {
            isPlaying = false
            errorMessage = "Не удалось воспроизвести: \(error.localizedDescription)"
        }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        isPlaying = false
        updateMonitor()
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { self.stopPlayback() }
    }

    // MARK: Наушники, звонки, смена устройств

    private func updateHeadphones() {
        let wired: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothLE,
                                               .bluetoothHFP, .usbAudio]
        headphonesConnected = AVAudioSession.sharedInstance().currentRoute.outputs
            .contains { wired.contains($0.portType) }
    }

    @objc private func routeChanged() {
        DispatchQueue.main.async {
            self.updateHeadphones()
            self.updateMonitor()
        }
    }

    @objc private func engineConfigChanged() {
        // iOS перестроила аудиоустройства (подключили наушники и т.п.) — перезапускаемся.
        DispatchQueue.main.async {
            guard self.isRunning else { return }
            do { try self.startEngine() } catch {
                self.stopEngineOnly()
                self.errorMessage = "Микрофон отключился. Нажмите «Включить» ещё раз."
            }
        }
    }

    @objc private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        DispatchQueue.main.async {
            switch type {
            case .began:
                self.resumeAfterInterruption = self.isRunning
                if self.isRecording { self.stopRecording() }
                self.stopEngineOnly()
            case .ended:
                let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
                if self.resumeAfterInterruption,
                   AVAudioSession.InterruptionOptions(rawValue: opts).contains(.shouldResume) {
                    self.resumeAfterInterruption = false
                    self.start()
                }
            @unknown default:
                break
            }
        }
    }
}
