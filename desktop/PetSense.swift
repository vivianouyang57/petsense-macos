import AppKit
import AVFoundation
import Combine
import Speech
import SwiftUI

struct Breed: Identifiable, Hashable {
    let id: String
    let name: String
    let dog: Bool
    static var all: [Breed] { collection }
    static let legacy: [Breed] = [
        .init(id: "british", name: "英国短毛猫", dog: false), .init(id: "siamese", name: "暹罗猫", dog: false),
        .init(id: "ragdoll", name: "布偶猫", dog: false), .init(id: "maine", name: "缅因猫", dog: false),
        .init(id: "persian", name: "波斯猫", dog: false), .init(id: "shiba", name: "柴犬", dog: true),
        .init(id: "golden", name: "金毛寻回犬", dog: true), .init(id: "corgi", name: "威尔士柯基", dog: true),
        .init(id: "poodle", name: "贵宾犬", dog: true), .init(id: "husky", name: "西伯利亚哈士奇", dog: true),
    ]
    var collectionModel: String? { id.hasPrefix("vinish-") ? String(id.dropFirst(7)) : nil }
    var modelFolder: String { dog ? "Vinish_Dogs" : "Vinish_Cats" }
    func name(in language: AppLanguage) -> String {
        guard language == .en else { return name }
        return switch collectionModel ?? id {
        case "siamese": "Siamese"
        case "british-shorthair", "british": "British Shorthair"
        case "maine-coon", "maine": "Maine Coon"
        case "bengal": "Bengal"
        case "persian": "Persian"
        case "german-shepherd": "German Shepherd"
        case "labrador-retriever": "Labrador Retriever"
        case "golden-retriever", "golden": "Golden Retriever"
        case "poodle": "Poodle"
        case "corgi": "Corgi"
        case "ragdoll": "Ragdoll"
        case "shiba": "Shiba Inu"
        case "husky": "Siberian Husky"
        default: name
        }
    }
    static var collection: [Breed] {
        [
            Breed(id: "vinish-siamese", name: "暹罗猫", dog: false),
            Breed(id: "vinish-british-shorthair", name: "英国短毛猫", dog: false),
            Breed(id: "vinish-maine-coon", name: "缅因猫", dog: false),
            Breed(id: "vinish-bengal", name: "孟加拉猫", dog: false),
            Breed(id: "vinish-persian", name: "波斯猫", dog: false),
            Breed(id: "vinish-german-shepherd", name: "德国牧羊犬", dog: true),
            Breed(id: "vinish-labrador-retriever", name: "拉布拉多", dog: true),
            Breed(id: "vinish-golden-retriever", name: "金毛寻回犬", dog: true),
            Breed(id: "vinish-poodle", name: "贵宾犬", dog: true),
            Breed(id: "vinish-corgi", name: "柯基", dog: true),
        ]
    }
}

@MainActor
final class PetState: ObservableObject {
    @Published var breed = Breed.all[0]
    @Published var pose: Pose = .ready
    @Published var training = Training()
    @Published private(set) var memory = CompanionMemory()
    @Published private(set) var automaticLearning = false
    @Published private(set) var latestLearning: String?
    @Published private(set) var proposedNote: String?
    @Published private(set) var proposedLesson: CompanionLesson?
    var memoryProposal: String? { proposedNote ?? proposedLesson?.preview(in: language) }
    @Published private(set) var localModel = LocalModelStatus.unchecked
    @Published var messages: [ChatMessage] = []
    @Published private(set) var streamedReply = ""
    @Published private var statusMessage = BilingualText("试试「你好」「坐下」或「站起来」。自由聊天需要本地模型。",
                                                          "Try “hello,” “sit,” or “stand up.” Open-ended chat needs a local model.")
    @Published private(set) var language: AppLanguage = .zh
    var status: String { statusMessage.rendered(in: language) }
    var languageDidChange: (() -> Void)?
    @Published var thinking = false {
        didSet { bundledVoice.blockDuringReply(thinking) }
    }
    @Published var speaking = false
    @Published var pinned = true
    @Published var readAloud = true
    @Published var draft = ""
    @Published var listening = false
    @Published private(set) var micLevel: Float?
    @Published var autoSend = true
    @Published private(set) var handsFree = false
    @Published var affectEnabled = false
    @Published var checkInWhenQuiet = false
    @Published private(set) var cameraEnabled = false
    @Published private(set) var cameraState = CameraState.idle
    @Published private(set) var previewState = CameraState.idle
    @Published private(set) var liveCameraImage: Data?
    @Published private(set) var testCameraImage: Data?
    @Published private(set) var affectStatus: BilingualText?
    @Published private(set) var voiceStyle: PetVoice = .mochi
    @Published private(set) var englishVoiceStyle: PetVoice = .mochi
    let realtimeVoice = NativeLiveCall()
    private let cloudObserver = CloudAffectObserver()
    @Published private(set) var cloudCallPhase: NativeLiveCall.Phase = .idle
    @Published private(set) var cloudCameraRequested = false
    @Published private(set) var showCloudCallText = true
    @Published private(set) var cloudCameraState = CameraState.idle
    @Published private(set) var cloudCallCaption: String?
    @Published private(set) var cloudCallSources: String?
    @Published private(set) var cloudSubtitles = LiveCaptions()
    @Published private(set) var geminiLinkedActive = false
    private var geminiLinked: GeminiCompanionSession?
    private var geminiLinkedTimeout: Task<Void, Never>?
    private var beforeLinkedVoice: (affect: Bool, camera: Bool)?
    var hideChatForCloudCall: (() -> Void)?
    var canUseCloudCamera: Bool { cloudObserver.available && language == .en }
    private let bundled: BundledPetWorker?
    private let englishRenderer: BundledPetWorker?
    private let bundledVoice = BundledVoice()
    private var bundledVoiceID = UUID()
    private var bundledVoiceJob: Task<Void, Never>?
    private var bundledMicCheck: Task<Void, Never>?
    private var bundledCamera: AffectCapture?
    private var bundledCameraID = UUID()
    private var quietFaces: [Data] = []
    private var quietFaceJob: Task<Void, Never>?
    private var quietCheckInDelivered = false
    private var userSpeaking = false
    private var transcribingUser = false
    var hasBundledModels: Bool { bundled != nil }
    var hasNeuralEnglishVoice: Bool { BundledPetRuntime.installed?.hasEnglishSpeech == true }
    var supportsHandsFreeInterruptions: Bool { bundledVoice.canInterrupt }
    private let memoryDefaults: UserDefaults
    private let voice = AVSpeechSynthesizer()
    private var neuralVoiceJob: Task<Void, Never>?
    private var neuralPlayer: AVAudioPlayer?
    private var replyJob: Task<Void, Never>?
    private var speakingID = UUID()
    private let engine = AVAudioEngine()
    private var speechTask: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var tapInstalled = false
    private var recognitionID = UUID()
    private var permissionPending = false
    private var finalizingVoice = false
    private var voiceTimeout: Task<Void, Never>?
    private var rearmTask: Task<Void, Never>?
    private var voiceTurnAutoSend = false
    private var capturedTurn: AffectCapture?
    private var completedMedia: AffectTurn?
    private var pendingMedia: (transcript: String, turn: AffectTurn?, videoRequested: Bool)?
    private var videoRequestedForTurn = false
    private var cameraPreview: AffectCapture?
    private var previewID = UUID()
    private var previewTimeout: Task<Void, Never>?
    var affectAvailable: Bool { hasBundledModels || DesktopAffect.installed != nil }
    var canTestCamera: Bool { !cloudCallPhase.active && !listening && !handsFree && !permissionPending && !thinking }
    var canEnableCamera: Bool { affectEnabled && !listening && !permissionPending && !cloudCallPhase.active }

    init(memoryDefaults: UserDefaults = .standard) {
        self.memoryDefaults = memoryDefaults
        self.memory = CompanionMemory.load(from: memoryDefaults)
        self.automaticLearning = memoryDefaults.bool(forKey: "PetSense.automaticLearning")
        self.bundled = BundledPetRuntime.installed.map(BundledPetWorker.init)
        self.englishRenderer = BundledPetRuntime.installed.flatMap { $0.hasEnglishSpeech ? BundledPetWorker($0) : nil }
        if hasBundledModels {
            localModel = .available
            statusMessage = BilingualText("点「开始语音」后说话，也可以打字。", "Start voice chat and speak, or type a message.")
        }
        realtimeVoice.onSpeakingChanged = { [weak self] speaking in self?.speaking = speaking }
        realtimeVoice.onUserTranscript = { [weak self] transcript in _ = self?.learnFromUserTurn(transcript) }
        realtimeVoice.onCaptionsChanged = { [weak self] subtitles in self?.cloudSubtitles = subtitles }
        realtimeVoice.onPhaseChanged = { [weak self] phase in
            guard let self else { return }
            self.cloudCallPhase = phase
            if !phase.active { self.cloudCameraRequested = false }
            self.updateCloudObserver()
        }
        cloudObserver.onSummaryChanged = { [weak self] in self?.updateCloudCaption() }
    }

    func text(_ chinese: String, _ english: String) -> String { language.text(chinese, english) }

    func toggleCloudCallText() { showCloudCallText.toggle() }

    func setCloudCamera(_ enabled: Bool) {
        guard !enabled || canUseCloudCamera else { return }
        cloudCameraRequested = enabled
        updateCloudObserver()
    }

    func hangUpCloudCall() { realtimeVoice.hangUp() }

    @discardableResult
    func startGeminiLinkedCall(key: String, useCamera: Bool) -> Bool {
        guard hasBundledModels, let session = GeminiCompanionSession(apiKey: key) else {
            setStatus("请输入有效的 Gemini API Key。", "Enter a valid Gemini API key.")
            return false
        }
        suspendSession()
        clearLearningNotice()
        beforeLinkedVoice = (affectEnabled, cameraEnabled)
        affectEnabled = true
        setCameraParticipation(useCamera && BundledPetRuntime.hasBundledFaceModel)
        geminiLinked = session
        geminiLinkedActive = true
        startBundledVoice()
        geminiLinkedTimeout = Task { [weak self, weak session] in
            try? await Task.sleep(for: .seconds(300))
            guard let self, let session, !Task.isCancelled, self.geminiLinked === session else { return }
            self.suspendSession()
            self.setStatus("已到 5 分钟，Gemini 联动已结束。", "Five-minute limit reached. Gemini linked voice ended.")
        }
        return true
    }

    private func updateCloudObserver() {
        if cloudCallPhase == .connected && cloudCameraRequested && canUseCloudCamera {
            cloudObserver.start(call: realtimeVoice) { [weak self] result in
                if result.canShowEstimate && [.sadness, .fear].contains(result.label) { self?.pose = .crouch }
            }
        } else { cloudObserver.stop() }
        updateCloudCaption()
    }

    private func updateCloudCaption() {
        cloudCameraState = cloudObserver.cameraState
        cloudCallSources = nil
        guard cloudCallPhase == .connected, cloudCameraRequested else { cloudCallCaption = nil; return }
        let observation = cloudObserver.result
        if let observation {
            cloudCallCaption = observation.canShowEstimate
                ? text("估计：", "Estimate: ") + observation.label.title(in: language)
                : text("情绪不明确", "No clear estimate")
            cloudCallSources = observation.sources(in: language, faceOnly: true)
            if !observation.video && cloudCameraState == .active {
                cloudCallSources = cloudCallSources.map { $0 + text(" · 未用到人脸", " · no face used") }
            }
        } else if cloudObserver.analysing {
            cloudCallCaption = text("正在本机分析…", "Analysing locally…")
        } else if cloudObserver.unavailable {
            cloudCallCaption = text("这句无法分析", "No estimate this turn")
        } else if cloudCameraState == .denied || cloudCameraState == .unavailable {
            cloudCallCaption = cloudCameraState.title(in: language, armed: false)
        } else {
            cloudCallCaption = text("说一句英文，再停顿一下", "Say a sentence, then pause")
        }
    }

    private func setStatus(_ chinese: String, _ english: String) {
        statusMessage = BilingualText(chinese, english)
    }

    func setLanguage(_ next: AppLanguage) {
        guard next != language else { return }
        realtimeVoice.hangUp()
        stopCameraPreview()
        stopHandsFree()
        if listening || permissionPending {
            stopListening()
            setStatus("已停止听写。可以换一种语言再试。", "Dictation stopped. You can try again in the new language.")
        }
        if speaking {
            stopVoice()
            setStatus("已停止播放。", "Playback stopped.")
        }
        pendingMedia = nil
        affectStatus = nil
        setCameraParticipation(false)
        language = next
        UserDefaults.standard.set(next.rawValue, forKey: "PetSense.language")
        languageDidChange?()
    }

    func setCameraParticipation(_ enabled: Bool) {
        if enabled {
            guard canEnableCamera else { return }
            cameraEnabled = true
            cameraState = .idle
            if hasBundledModels && handsFree { startSessionCamera(id: bundledVoiceID) }
        } else {
            cameraEnabled = false
            clearQuietFaces()
            bundledCameraID = UUID()
            _ = bundledCamera?.finish()
            bundledCamera = nil
            videoRequestedForTurn = false
            capturedTurn?.stopCamera()
            completedMedia = completedMedia?.withoutVideo
            if let saved = pendingMedia { pendingMedia = (saved.transcript, saved.turn?.withoutVideo, false) }
            liveCameraImage = nil
            cameraState = .idle
        }
    }

    func toggleCameraPreview() {
        if previewState.isOpenOrStarting {
            stopCameraPreview()
            return
        }
        guard canTestCamera else { return }
        let token = UUID()
        previewID = token
        previewState = .checkingPermission
        Task { [weak self] in
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard let self, self.previewID == token else { return }
            guard allowed else { self.previewState = .denied; return }
            self.previewState = .starting
            let preview = AffectCapture()
            self.cameraPreview = preview
            preview.startCamera(storesForAnalysis: false) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.previewID == token else { return }
                    switch event {
                    case .frame(let jpeg):
                        self.testCameraImage = jpeg
                        self.previewState = .active
                    case .frameWithoutUsableFace: break
                    case .unavailable:
                        self.stopCameraPreview()
                        self.previewState = .unavailable
                    }
                }
            }
            self.previewTimeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(12))
                guard let self, !Task.isCancelled, self.previewID == token else { return }
                self.stopCameraPreview()
            }
        }
    }

    func stopCameraPreview() {
        previewID = UUID()
        previewTimeout?.cancel()
        previewTimeout = nil
        _ = cameraPreview?.finish()
        cameraPreview = nil
        testCameraImage = nil
        previewState = .idle
    }

    func select(_ next: Breed) {
        if breed.id == next.id { return }
        clearSession()
        breed = next
        pose = .ready
        let data = UserDefaults.standard.data(forKey: "PetSense.training.\(breed.id)")
        training = data.flatMap { try? JSONDecoder().decode(Training.self, from: $0) } ?? Training()
        loadVoice()
    }

    func loadSaved() {
        language = UserDefaults.standard.string(forKey: "PetSense.language")
            .flatMap(AppLanguage.init(rawValue:)) ?? .zh
        if let old = UserDefaults.standard.string(forKey: "PetSense.breed"),
           let next = Breed.all.first(where: { $0.id == old }) { breed = next }
        let data = UserDefaults.standard.data(forKey: "PetSense.training.\(breed.id)")
        training = data.flatMap { try? JSONDecoder().decode(Training.self, from: $0) } ?? Training()
        loadVoice()
    }

    func saveTraining() {
        UserDefaults.standard.set(try? JSONEncoder().encode(training), forKey: "PetSense.training.\(breed.id)")
    }
    func saveBreed() { UserDefaults.standard.set(breed.id, forKey: "PetSense.breed") }

    func teach(_ response: CompanionResponse, for situation: CompanionSituation) {
        var edited = memory
        edited.teach(response, for: situation)
        saveMemory(edited, feedback: BilingualText("已记住这个陪伴偏好。", "Support preference saved."))
    }

    func forget(_ situation: CompanionSituation) {
        var edited = memory
        edited.forget(situation)
        saveMemory(edited, feedback: BilingualText("已忘记这个陪伴偏好。", "Support preference forgotten."))
    }

    @discardableResult
    func saveNote(body: String, keywords: String = "", id: UUID = UUID()) -> Bool {
        do {
            let note = try CustomMemory(id: id, body: body, keywords: keywords)
            var edited = memory
            try edited.saveNote(note)
            return saveMemory(edited, feedback: BilingualText("已保存自定义记忆。", "Custom memory saved."))
        } catch let error as MemoryEditError {
            statusMessage = error.message
        } catch {
            setStatus("暂时不能保存这条记忆。", "Couldn't save this memory.")
        }
        return false
    }

    func forgetNote(_ id: UUID) {
        var edited = memory
        edited.forgetNote(id)
        saveMemory(edited, feedback: BilingualText("已忘记这条自定义记忆。", "Custom memory forgotten."))
    }

    func setAutomaticLearning(_ enabled: Bool) {
        automaticLearning = enabled
        latestLearning = nil
        memoryDefaults.set(enabled, forKey: "PetSense.automaticLearning")
    }

    func clearLearningNotice() { latestLearning = nil }

    func forgetLearned(_ id: String) {
        var edited = memory
        edited.forgetLearned(id)
        if saveMemory(edited, feedback: BilingualText("已忘记这条偏好。", "Preference forgotten.")) { latestLearning = nil }
    }

    @discardableResult
    func learnFromUserTurn(_ text: String) -> Bool {
        guard automaticLearning else { return false }
        var edited = memory
        guard edited.learn(from: text) else { return false }
        let summary = CompanionLesson.stated(in: text)?.preview(in: language)
            ?? LearnedPreference.stated(in: text)?.summary(in: language) ?? ""
        guard saveMemory(edited, feedback: BilingualText("学到新偏好。", "Learned a preference.")) else { return false }
        latestLearning = summary
        return true
    }

    func acceptNote() {
        if let lesson = proposedLesson {
            var edited = memory
            edited.teach(lesson.response, for: lesson.situation)
            if saveMemory(edited, feedback: BilingualText("记住了，下次会先听你说。", "Saved. I'll listen first next time.")) {
                proposedLesson = nil
            }
            return
        }
        guard let note = proposedNote, saveNote(body: note) else { return }
        proposedNote = nil
    }

    func dismissNote() { proposedNote = nil; proposedLesson = nil }

    func checkLocalModel() async {
        if hasBundledModels { localModel = .available; return }
        guard localModel != .checking, localModel != .downloading else { return }
        localModel = .checking
        do { localModel = try await LocalChat().status() }
        catch { localModel = Task.isCancelled ? .unchecked : .unavailable }
    }

    func downloadLocalModel() {
        guard localModel == .needsModel || localModel == .downloadFailed else { return }
        localModel = .downloading
        Task {
            do {
                try await LocalChat().download()
                localModel = try await LocalChat().status()
            } catch { localModel = .downloadFailed }
        }
    }

    @discardableResult
    private func saveMemory(_ edited: CompanionMemory, feedback: BilingualText) -> Bool {
        do {
            try edited.save(to: memoryDefaults)
            memory = edited
            statusMessage = feedback
            return true
        } catch {
            setStatus("暂时不能保存偏好。请再试一次。", "Couldn't save your preference. Try again.")
            return false
        }
    }

    private func loadVoice() {
        voiceStyle = UserDefaults.standard.string(forKey: "PetSense.voice.\(breed.id)")
            .flatMap(PetVoice.init(rawValue:)) ?? .mochi
        englishVoiceStyle = UserDefaults.standard.string(forKey: "PetSense.englishVoice.\(breed.id)") == PetVoice.warm.rawValue
            ? .warm : .mochi
    }

    func chooseVoice(_ preset: PetVoice) {
        if language == .en && hasNeuralEnglishVoice {
            englishVoiceStyle = preset == .warm ? .warm : .mochi
            UserDefaults.standard.set(englishVoiceStyle.rawValue, forKey: "PetSense.englishVoice.\(breed.id)")
            return
        }
        voiceStyle = preset
        UserDefaults.standard.set(preset.rawValue, forKey: "PetSense.voice.\(breed.id)")
    }

    var voiceOptions: [PetVoice] { language == .en && hasNeuralEnglishVoice ? [.mochi, .warm] : PetVoice.allCases }
    var selectedVoiceOption: PetVoice { language == .en && hasNeuralEnglishVoice ? englishVoiceStyle : voiceStyle }
    func voiceTitle(for preset: PetVoice) -> String {
        guard language == .en && hasNeuralEnglishVoice else { return preset.title(in: language) }
        return preset == .warm ? "Emma (UK)" : "Heart (US)"
    }

    func voiceDescription(for preset: PetVoice) -> String {
        guard language == .en && hasNeuralEnglishVoice else { return preset.description(in: language) }
        return preset == .warm ? "British English · Kokoro" : "American English · Kokoro"
    }

    func previewVoice(_ preset: PetVoice) {
        guard !cloudCallPhase.active, !listening, !permissionPending, !thinking else { return }
        let sample = breed.dog
            ? text("汪！你好呀，我来陪你啦。今天过得怎么样？", "Woof! Hey there. How's your day going?")
            : text("喵！你好呀，我来陪你啦。今天过得怎么样？", "Meow! Hey there. How's your day going?")
        setStatus("正在试听「\(voiceTitle(for: preset))」", "Previewing \(voiceTitle(for: preset))…")
        speak(sample, using: preset, preview: true)
    }

    func speak(_ text: String, using preset: PetVoice? = nil, preview: Bool = false,
               useSystemPlayback: Bool = false, prosody: ReplyProsody = .natural) {
        guard readAloud || preview else {
            if hasBundledModels && handsFree { setStatus("正在听 · 直接说话", "Listening · Just speak") }
            else { scheduleNextVoiceTurn() }
            return
        }
        stopVoice()
        let chinese = AppLanguage.spokenLanguage(of: text, fallback: language) == .zh
        let style = preset ?? voiceStyle
        if !chinese, !useSystemPlayback, let englishRenderer {
            speakNeuralEnglish(text, style: preset ?? englishVoiceStyle, preview: preview,
                               worker: englishRenderer, prosody: prosody)
            return
        }
        let utterance = AVSpeechUtterance(string: text)
        let allowedLanguages = chinese ? ["zh-cn", "zh-tw"] : ["en-au", "en-us", "en-gb"]
        let installed = AVSpeechSynthesisVoice.speechVoices()
            .filter { allowedLanguages.contains($0.language.lowercased()) }
        let preferred = style.preferredNames(chinese: chinese).lazy.compactMap { name in
            installed.filter { $0.name.range(of: name, options: .caseInsensitive) != nil }
                .max { $0.quality.rawValue < $1.quality.rawValue }
        }.first
        utterance.voice = preferred ?? AVSpeechSynthesisVoice(language: chinese ? "zh-CN" : "en-AU")
        utterance.pitchMultiplier = !chinese && hasNeuralEnglishVoice ? 1.0 : style.pitch
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * style.rate * Float(prosody.speed)))
        utterance.preUtteranceDelay = prosody.pause
        let id = UUID()
        speakingID = id
        speaking = true
        let bundledConversation = hasBundledModels && handsFree && !preview
        if bundledConversation && supportsHandsFreeInterruptions && !useSystemPlayback {
            bundledVoice.play(utterance) { [weak self] didPlay in
                guard let self, self.speakingID == id else { return }
                if !didPlay {
                    self.speak(text, using: preset, useSystemPlayback: true, prosody: prosody)
                    return
                }
                self.speaking = false
                self.setStatus("正在听 · 直接说话", "Listening · Just speak")
            }
            return
        }
        if bundledConversation {
            setStatus("正在回复 · 播完自动继续听", "Replying · Listening resumes after playback")
            bundledVoice.muteForSystemPlayback(true)
        }
        voice.speak(utterance)
        Task { [weak self] in
            var didStart = false
            // System TTS may start asynchronously. Never leave capture muted if it
            // fails to report completion, and keep old timers away from newer turns.
            for check in 0..<400 {
                guard let self, self.speakingID == id else { return }
                if self.voice.isSpeaking { didStart = true }
                else if didStart || check >= 13 { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            if let self, self.speakingID == id {
                if self.voice.isSpeaking { self.voice.stopSpeaking(at: .immediate) }
                self.speaking = false
                if bundledConversation && self.handsFree {
                    self.bundledVoice.muteForSystemPlayback(false)
                    if didStart { self.setStatus("正在听 · 直接说话", "Listening · Just speak") }
                    else { self.setStatus("这条回复没播出，可查看文字或试听。", "This reply wasn't read aloud. Read the text or try the voice preview.") }
                } else if preview {
                    self.setStatus("已试听「\(style.title(in: .zh))」", "Previewed \(style.title(in: .en)).")
                } else { self.scheduleNextVoiceTurn() }
            }
        }
    }

    private func speakNeuralEnglish(_ line: String, style: PetVoice, preview: Bool,
                                    worker: BundledPetWorker, prosody: ReplyProsody) {
        let id = UUID()
        speakingID = id
        speaking = true
        let voiceID = style == .warm ? "emma" : "heart"
        let title = style == .warm ? "Emma (UK)" : "Heart (US)"
        let live = handsFree && !preview
        if live { bundledVoice.muteForSystemPlayback(true) }
        setStatus("正在生成英文语音…", "Preparing \(title) voice…")
        neuralVoiceJob = Task { [weak self] in
            do {
                let wave = try await worker.synthesizeEnglish(line, voice: voiceID, speed: prosody.speed)
                if prosody.pause > 0 { try await Task.sleep(for: .seconds(prosody.pause)) }
                guard let self, self.speakingID == id, !Task.isCancelled else { return }
                let player = try AVAudioPlayer(data: wave)
                self.neuralPlayer = player
                guard player.prepareToPlay(), player.play() else { throw LocalChatError.invalid }
                if live {
                    self.setStatus("正在回复 · 播完自动继续听", "Replying · Listening resumes after playback")
                } else if preview {
                    self.setStatus("正在试听「\(title)」", "Previewing \(title)…")
                }
                let deadline = ContinuousClock.now + .seconds(player.duration + 3)
                while !Task.isCancelled, self.speakingID == id, .now < deadline, player.isPlaying {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard !Task.isCancelled, self.speakingID == id else { return }
                player.stop()
                self.neuralPlayer = nil
                self.neuralVoiceJob = nil
                self.speaking = false
                if live && self.handsFree {
                    self.bundledVoice.muteForSystemPlayback(false)
                    self.setStatus("正在听 · 直接说话", "Listening · Just speak")
                } else if preview {
                    self.setStatus("已试听「\(title)」", "Previewed \(title).")
                } else {
                    self.setStatus("本地对话", "Local chat")
                }
            } catch {
                guard let self, self.speakingID == id, !Task.isCancelled else { return }
                self.speak(line, using: style, preview: preview, useSystemPlayback: true, prosody: prosody)
            }
        }
    }

    private func playStreamingEnglish(_ pieces: AsyncStream<String>, worker: BundledPetWorker,
                                      id: UUID, prosody: ReplyProsody) {
        speaking = true
        let live = handsFree
        if live { bundledVoice.muteForSystemPlayback(true) }
        let voiceID = englishVoiceStyle == .warm ? "emma" : "heart"
        neuralVoiceJob = Task { [weak self] in
            var audioFailed = false
            for await piece in pieces {
                guard let self, self.speakingID == id, !Task.isCancelled else { return }
                self.setStatus("正在准备这句语音…", "Preparing this sentence…")
                do {
                    let wave = try await worker.synthesizeEnglish(piece, voice: voiceID, speed: prosody.speed)
                    if prosody.pause > 0 { try await Task.sleep(for: .seconds(prosody.pause)) }
                    guard self.speakingID == id, !Task.isCancelled else { return }
                    let player = try AVAudioPlayer(data: wave)
                    guard player.prepareToPlay(), player.play() else { throw LocalChatError.invalid }
                    self.neuralPlayer = player
                    self.setStatus("正在说话…", "Speaking…")
                    let deadline = ContinuousClock.now + .seconds(player.duration + 3)
                    while self.speakingID == id, !Task.isCancelled, .now < deadline, player.isPlaying {
                        try? await Task.sleep(for: .milliseconds(80))
                    }
                    guard self.speakingID == id, !Task.isCancelled else { return }
                    player.stop()
                    self.neuralPlayer = nil
                } catch {
                    guard self.speakingID == id, !Task.isCancelled else { return }
                    audioFailed = true
                    break
                }
            }
            guard let self, self.speakingID == id, !Task.isCancelled else { return }
            self.neuralVoiceJob = nil
            self.speaking = false
            if live && self.handsFree { self.bundledVoice.muteForSystemPlayback(false) }
            if audioFailed { self.setStatus("播报失败，文字回复仍可查看。", "Audio couldn't play. The text reply is still available.") }
            else if self.thinking { self.setStatus("正在继续生成回复…", "Finishing the reply…") }
            else if live && self.handsFree { self.setStatus("正在听 · 直接说话", "Listening · Just speak") }
            else { self.setStatus("本地对话", "Local chat") }
        }
    }

    func stopVoice() {
        speakingID = UUID()
        neuralVoiceJob?.cancel(); neuralVoiceJob = nil
        neuralPlayer?.stop(); neuralPlayer = nil
        bundledVoice.stopPlaying()
        voice.stopSpeaking(at: .immediate)
        speaking = false
    }

    func stopReplyPlayback() {
        stopVoice()
        if hasBundledModels && handsFree { setStatus("正在听 · 直接说话", "Listening · Just speak") }
        else { scheduleNextVoiceTurn() }
    }

    func greet(in greetingLanguage: AppLanguage? = nil) {
        guard !thinking, !listening, !permissionPending else { return }
        let line = (greetingLanguage ?? language).text("你好呀，我在这儿。你可以叫我坐下，也可以教我一个新口令。",
                                                       "Hi! I'm here. You can ask me to sit or teach me a new command.")
        messages = Array((messages + [.init(role: .assistant, content: line)]).suffix(32))
        setStatus("离线语音示例", "Offline voice demo")
        speak(line)
    }

    func send() {
        let text = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
        guard !cloudCallPhase.active, !text.isEmpty, !thinking, !listening, !permissionPending else { return }
        let captured = pendingMedia?.transcript == text ? pendingMedia : nil
        let linked = captured == nil ? nil : geminiLinked
        let media = captured?.turn
        let requestedVideo = captured?.videoRequested == true
        pendingMedia = nil
        affectStatus = nil
        draft = ""
        stopVoice()
        streamedReply = ""
        clearLearningNotice()
        let currentVoiceID = speakingID
        dismissNote()
        if let note = CustomMemory.commandBody(text) {
            stopHandsFree()
            do {
                proposedNote = try CustomMemory(body: note).body
                setStatus("确认后才会存到本机。", "Nothing is saved until you confirm.")
            } catch {
                proposedNote = nil
                draft = text
                if let reason = error as? MemoryEditError { statusMessage = reason.message }
            }
            return
        }
        let key = Training.key(text)
        let builtIn: [String: Pose] = [
            "坐下": .crouch, "蹲下": .crouch, "sit": .crouch, "sit down": .crouch, "crouch": .crouch,
            "趴下": .lie, "lie down": .lie, "站起来": .ready, "起来": .ready, "站立": .ready,
            "stand up": .ready, "stand": .ready, "get up": .ready,
        ]
        if let action = training.learnedPose(text) ?? builtIn[key], action != .lie || breed.id == "siamese" {
            pose = action
            let english = AppLanguage.spokenLanguage(of: text, fallback: language) == .en
            let reply: String
            switch action {
            case .ready: reply = english ? "I'm up!" : "好，我起来啦。"
            case .crouch: reply = english ? "I'll sit here with you." : "好，我坐在这里陪你。"
            case .lie: reply = english ? "I'll lie down here." : "好，我在这儿趴一会儿。"
            }
            messages += [.init(role: .user, content: text), .init(role: .assistant, content: reply)]
            messages = Array(messages.suffix(32))
            if training.learnedPose(text) == nil { setStatus("执行离线动作", "Offline action") }
            else { setStatus("完成你教的动作", "Learned command") }
            speak(reply)
            return
        }
        let learnedNow = learnFromUserTurn(text)
        if let lesson = CompanionLesson.stated(in: text) {
            let alreadySaved = memory.rules[lesson.situation] == lesson.response
            proposedLesson = alreadySaved ? nil : lesson
            let spokenLanguage = AppLanguage.spokenLanguage(of: text, fallback: language)
            let reply = learnedNow
                ? spokenLanguage.text("记住了。以后你想吐槽，我会先听你说。", "Got it. I'll listen first when you want to vent.")
                : alreadySaved
                ? spokenLanguage.text("我记得。你想吐槽的时候，我会先听你说。", "I remember. When you want to vent, I'll listen first.")
                : spokenLanguage.text("好，我先听你说。要我记住这个偏好吗？", "Okay, I'll listen first. Want me to remember that for next time?")
            messages = Array((messages + [.init(role: .user, content: text),
                                          .init(role: .assistant, content: reply)]).suffix(32))
            speak(reply)
            return
        }
        let messageLanguage = AppLanguage.spokenLanguage(of: text, fallback: language)
        let learnedReply = learnedNow ? messageLanguage.text("好，我记住了。", "Got it. I'll remember that.") : nil
        if let reply = learnedReply ?? memory.learnedAnswer(to: text, in: messageLanguage) {
            messages = Array((messages + [.init(role: .user, content: text),
                                          .init(role: .assistant, content: reply)]).suffix(32))
            speak(reply)
            return
        }
        let greeting = ["你好", "你好呀", "嗨", "哈喽", "hello", "hi", "hey"].contains(key)
        let fixedPreference = memory.match(text)
        let useNotes = !memory.notesForTurn(text).isEmpty
        if greeting && !useNotes && linked == nil {
            messages.append(.init(role: .user, content: text))
            greet(in: AppLanguage.spokenLanguage(of: text, fallback: language))
            return
        }
        if let (situation, response) = fixedPreference, situation == .venting || !useNotes {
            usePresetReply(text: text, situation: situation, response: response)
            return
        }
        let input = ChatMessage(role: .user, content: text)
        let context = Array(messages.suffix(10)) + [input]
        messages += [input]
        thinking = true
        setStatus("正在等待本机模型回复…", "Waiting for the local model…")
        let replyLanguage = AppLanguage.spokenLanguage(of: text, fallback: language)
        let selectedBreed = breed.name(in: replyLanguage)
        let style = training.style
        let memoryForTurn = memory
        let useAffect = affectEnabled && replyLanguage == .en && affectAvailable && media != nil
        let useDelivery = affectEnabled && media != nil
        replyJob = Task {
            var observation: AffectObservation?
            var voice: VoiceDelivery?
            var face: FaceAffectCue?
            if useDelivery, let media {
                voice = await Task.detached(priority: .userInitiated) {
                    VoiceDelivery.estimate(media.audio)
                }.value
                guard !Task.isCancelled else { return }
                if let bundled, cameraEnabled, BundledPetRuntime.hasBundledFaceModel, !media.faceFrames.isEmpty {
                    setStatus("正在分析这一轮…", "Checking this turn…")
                    face = try? await bundled.face(media.faceFrames)
                    guard !Task.isCancelled else { return }
                    if !cameraEnabled { face = nil }
                }
            }
            let support = useDelivery ? TurnSupport.decide(text: text, voice: voice, face: face) : nil
            let opening = TurnSupport.checkIn.opening(in: replyLanguage)
            if linked == nil && support == .checkIn
                && !messages.suffix(6).contains(where: { $0.role == .assistant && $0.content == opening }) {
                affectStatus = BilingualText("本轮回应参考了表情和对话。", "This reply uses facial cues and your words.")
                messages = Array((messages + [.init(role: .assistant, content: opening)]).suffix(32))
                quietCheckInDelivered = true
                thinking = false
                pose = .crouch
                setStatus("本地对话", "Local chat")
                speak(opening, prosody: CompanionApproach.comfort.prosody)
                return
            }
            let proposed = CompanionApproach.decide(text: text, voice: voice, face: face)
            if useAffect, let media, support == nil, proposed.0 == nil {
                setStatus("正在分析这一轮…", "Checking this turn…")
                var turn = cameraEnabled ? media : media.withoutVideo
                turn.text = text
                if let bundled { observation = try? await bundled.emotion(turn) }
                else if let affect = DesktopAffect.installed { observation = try? await affect.predict(turn) }
                guard !Task.isCancelled else { return }
                if !cameraEnabled && observation?.video == true { observation = nil }
                if let observation {
                    affectStatus = BilingualText("本轮已分析：\(observation.sources(in: .zh))",
                                                 "Analysed this turn: \(observation.sources(in: .en))")
                }
            }
            if !cameraEnabled { face = nil }
            let (approach, usedFace) = CompanionApproach.decide(text: text, voice: voice, face: face)
            let delivery = useDelivery ? TurnDelivery(voice: voice,
                expression: cameraEnabled ? media?.expression : nil,
                support: TurnSupport.decide(text: text, voice: voice, face: face),
                approach: approach, referencesFace: usedFace) : nil
            let prosody = delivery?.prosody ?? .natural
            if delivery?.approach == .normal {
                affectStatus = BilingualText("这一轮照常回应。", "Replying as usual.")
            } else if let delivery, delivery.guidance != nil {
                let usedFace = delivery.referencesFace || delivery.expression != nil
                let chinese = [delivery.voice != nil && delivery.approach == nil && delivery.support == nil ? "语气" : nil,
                               usedFace ? "表情" : nil]
                    .compactMap { $0 }.joined(separator: "＋")
                let english = [delivery.voice != nil && delivery.approach == nil && delivery.support == nil ? "voice tone" : nil,
                               usedFace ? "facial cue" : nil]
                    .compactMap { $0 }.joined(separator: " + ")
                if !chinese.isEmpty {
                    affectStatus = BilingualText("本轮回应参考了\(chinese)", "Reply guided by: \(english)")
                }
            } else if affectEnabled && captured != nil && affectStatus == nil {
                affectStatus = requestedVideo
                    ? BilingualText("没有清晰的语气或表情线索，照常回应。", "No clear voice or facial cue. Replying as usual.")
                    : BilingualText("没有清晰的语气线索，照常回应。", "No clear voice cue. Replying as usual.")
            }
            if linked != nil { setStatus("正在等待 Gemini 回复…", "Waiting for Gemini…") }
            else { setStatus("正在等待本机模型回复…", "Waiting for the local model…") }
            do {
                let result: String
                var streamedSpeech = false
                if let linked {
                    guard geminiLinked === linked else { throw CancellationError() }
                    let originalTone = delivery?.approach == .normal ? nil : observation?.tone
                    result = try await linked.reply(to: text, language: replyLanguage,
                                                    guidance: delivery?.guidance ?? originalTone)
                    guard geminiLinked === linked else { throw CancellationError() }
                    if delivery?.support == .checkIn { quietCheckInDelivered = true }
                } else if let bundled {
                    let payload = OllamaPayload(breed: selectedBreed, style: style, messages: context,
                                               memory: memoryForTurn, observation: observation, delivery: delivery)
                    if replyLanguage == .en, let englishRenderer {
                        let (audio, queue) = AsyncStream<String>.makeStream()
                        defer { queue.finish() }
                        var parts: [String] = []
                        do {
                            for try await piece in bundled.replyPieces(payload.messages) {
                                try Task.checkCancellation()
                                parts.append(piece)
                                streamedReply = parts.joined(separator: " ")
                                if readAloud && speakingID == currentVoiceID {
                                    if !streamedSpeech {
                                        streamedSpeech = true
                                        playStreamingEnglish(audio, worker: englishRenderer, id: currentVoiceID, prosody: prosody)
                                    }
                                    queue.yield(piece)
                                }
                            }
                        } catch {
                            if parts.isEmpty || Task.isCancelled { throw error }
                        }
                        guard !parts.isEmpty else { throw LocalChatError.invalid }
                        result = parts.joined(separator: " ")
                    } else {
                        result = try await bundled.reply(payload.messages)
                    }
                } else {
                    result = try await LocalChat().reply(breed: selectedBreed, style: style, messages: context,
                                                         memory: memoryForTurn, observation: observation, delivery: delivery)
                }
                guard !Task.isCancelled else { return }
                streamedReply = ""
                if let observation, observation.tone != nil, [.sadness, .fear].contains(observation.label) {
                    pose = .crouch
                }
                messages += [.init(role: .assistant, content: result)]
                messages = Array(messages.suffix(32))
                if localModel != .downloading { localModel = .available }
                thinking = false
                if !streamedSpeech && speakingID == currentVoiceID {
                    if linked != nil { setStatus("Gemini 表情联动", "Gemini linked voice") }
                    else { setStatus("本地对话", "Local chat") }
                    speak(result, prosody: prosody)
                }
                else if !speaking {
                    if handsFree { setStatus("正在听 · 直接说话", "Listening · Just speak") }
                    else { setStatus("本地对话", "Local chat") }
                }
            } catch {
                guard !Task.isCancelled else { return }
                streamedReply = ""
                // Let the user retry the failed turn without adding phantom context.
                if messages.last?.id == input.id { messages.removeLast() }
                if linked != nil {
                    thinking = false
                    guard let linked, geminiLinked === linked else { return }
                    let failure = error as? GeminiCompanionError ?? .service
                    if failure.shouldEnd { stopHandsFree() }
                    statusMessage = failure.message
                    return
                }
                let cause = (error as? LocalChatError) ?? .invalid
                if !hasBundledModels && localModel != .downloading {
                    if cause == .unavailable { localModel = .unavailable }
                    if cause == .modelMissing { localModel = .needsModel }
                }
                thinking = false
                if let (situation, response) = fixedPreference {
                    usePresetReply(text: text, situation: situation, response: response)
                    return
                }
                if greeting {
                    messages.append(input)
                    greet(in: replyLanguage)
                    return
                }
                if draft.isEmpty { draft = text }
                if hasBundledModels {
                    setStatus("本地模型没能回复。可以按发送重试。", "The bundled model couldn't reply. Press Send to retry.")
                } else { statusMessage = cause.message }
                if !hasBundledModels { stopHandsFree() }
            }
        }
    }

    private func usePresetReply(text: String, situation: CompanionSituation, response: CompanionResponse) {
        let messageLanguage = AppLanguage.spokenLanguage(of: text, fallback: language)
        let line = response.line(for: situation, in: messageLanguage)
        if response == .quiet { pose = .crouch }
        messages = Array((messages + [.init(role: .user, content: text),
                                      .init(role: .assistant, content: line)]).suffix(32))
        setStatus("用了你教的陪伴偏好", "Used your saved support preference")
        speak(line)
    }

    func clearSession() {
        realtimeVoice.hangUp()
        stopCameraPreview()
        stopHandsFree()
        replyJob?.cancel()
        replyJob = nil
        thinking = false
        stopVoice()
        stopListening()
        pendingMedia = nil
        affectStatus = nil
        messages = []
        streamedReply = ""
        draft = ""
        dismissNote()
        setStatus("新对话 · 记录不保存", "New chat · History isn't saved")
    }

    func suspendSession() {
        let hadVoiceSession = handsFree || listening || permissionPending
        realtimeVoice.hangUp()
        stopCameraPreview()
        stopHandsFree()
        if listening || permissionPending { stopListening() }
        pendingMedia = nil
        streamedReply = ""
        stopVoice()
        replyJob?.cancel()
        replyJob = nil
        if thinking {
            if let last = messages.last, last.role == .user {
                if draft.isEmpty { draft = last.content }
                messages.removeLast()
            }
            setStatus("已暂停对话", "Chat paused")
            thinking = false
        }
        if hadVoiceSession { setStatus("麦克风已关闭。", "Microphone off.") }
    }

    func toggleHandsFree() {
        if handsFree {
            suspendSession()
            setStatus("语音对话已结束，麦克风已关闭。", "Voice conversation ended. The mic is off.")
            return
        }
        guard !cloudCallPhase.active, !listening, !thinking, !permissionPending else { return }
        if hasBundledModels { startBundledVoice(); return }
        handsFree = true
        toggleMic()
    }

    private func stopHandsFree() {
        handsFree = false
        geminiLinkedTimeout?.cancel()
        geminiLinkedTimeout = nil
        geminiLinked?.end()
        geminiLinked = nil
        geminiLinkedActive = false
        clearQuietFaces()
        quietCheckInDelivered = false
        userSpeaking = false
        transcribingUser = false
        micLevel = nil
        bundledMicCheck?.cancel(); bundledMicCheck = nil
        bundledVoiceID = UUID()
        bundledCameraID = UUID()
        bundledVoiceJob?.cancel(); bundledVoiceJob = nil
        if hasBundledModels {
            bundledVoice.stop()
            _ = bundledCamera?.finish()
            bundledCamera = nil
            liveCameraImage = nil
            if cameraState.isOpenOrStarting { cameraState = .idle }
        }
        if let settings = beforeLinkedVoice {
            beforeLinkedVoice = nil
            affectEnabled = settings.affect
            cameraEnabled = settings.camera
            cameraState = .idle
        }
        rearmTask?.cancel()
        rearmTask = nil
    }

    func scheduleNextVoiceTurn() {
        guard handsFree, !hasBundledModels else { return }
        rearmTask?.cancel()
        rearmTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled, self.handsFree, !self.thinking, !self.speaking, !self.listening else { return }
            self.toggleMic()
        }
    }

    private func startBundledVoice() {
        stopCameraPreview()
        stopVoice()
        let token = UUID()
        bundledVoiceID = token
        handsFree = true
        setStatus("正在启动麦克风…", "Starting the microphone…")
        Task { [weak self] in
            let grant = await MicrophonePermission.shared.request()
            guard let self, self.bundledVoiceID == token else { return }
            guard grant else {
                self.stopHandsFree()
                self.setStatus("未获麦克风权限，可以继续打字。", "Microphone permission is off. You can still type.")
                return
            }
            do {
                // Standard capture and system speech avoid the voice-processing
                // audio route that intermittently stalls on some Macs.
                try self.openBundledCapture(id: token, echo: false)
                if self.geminiLinkedActive { self.setStatus("Gemini 联动 · 直接说话", "Gemini linked voice · Just speak") }
                else { self.setStatus("正在听 · 直接说话", "Listening · Just speak") }
                self.checkBundledMic(id: token)
                if self.cameraEnabled { self.startSessionCamera(id: token) }
            } catch {
                self.stopHandsFree()
                let code = (error as NSError).code
                self.setStatus("无法启动麦克风（\(code)），可以继续打字。", "Couldn't start audio (\(code)). You can still type.")
            }
        }
    }

    private func startSessionCamera(id: UUID) {
        guard cameraEnabled, affectEnabled, !cameraState.isOpenOrStarting else { return }
        let cameraID = UUID()
        bundledCameraID = cameraID
        cameraState = .checkingPermission
        Task { [weak self] in
            let allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                ? true : await AVCaptureDevice.requestAccess(for: .video)
            guard let self, self.bundledVoiceID == id, self.bundledCameraID == cameraID, self.cameraEnabled else { return }
            guard allowed else { self.setCameraParticipation(false); self.cameraState = .denied; return }
            let idleFace: (@Sendable (Data?) -> Void)?
            if self.checkInWhenQuiet && BundledPetRuntime.hasBundledFaceModel {
                idleFace = { [weak self] jpeg in
                    Task { @MainActor [weak self] in self?.considerQuietFace(jpeg, cameraID: cameraID) }
                }
            } else { idleFace = nil }
            let capture = AffectCapture(trackExpression: true, idleFace: idleFace)
            self.bundledCamera = capture
            self.cameraState = .starting
            capture.startCamera(storesForAnalysis: false) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.bundledVoiceID == id, self.bundledCameraID == cameraID, self.cameraEnabled else { return }
                    switch event {
                    case .frame(let jpeg): self.liveCameraImage = jpeg; self.cameraState = .active
                    case .frameWithoutUsableFace: break
                    case .unavailable: self.liveCameraImage = nil; self.cameraState = .unavailable
                    }
                }
            }
        }
    }

    private var canCheckInQuietly: Bool {
        handsFree && cameraEnabled && checkInWhenQuiet && affectEnabled
            && !cloudCallPhase.active && !quietCheckInDelivered && !userSpeaking && !transcribingUser
            && !speaking && !thinking
    }

    private func clearQuietFaces() {
        quietFaces.removeAll()
        quietFaceJob?.cancel()
        quietFaceJob = nil
    }

    private func considerQuietFace(_ jpeg: Data?, cameraID: UUID) {
        guard bundledCameraID == cameraID, canCheckInQuietly, let bundled else { return }
        guard let jpeg else { clearQuietFaces(); return }
        guard quietFaceJob == nil else { return }
        quietFaces.append(jpeg)
        guard quietFaces.count == 8 else { return }
        let faces = quietFaces
        quietFaces.removeAll()
        quietFaceJob = Task { [weak self] in
            let cue = try? await bundled.face(faces)
            guard let self, !Task.isCancelled, self.bundledCameraID == cameraID else { return }
            self.quietFaceJob = nil
            guard self.canCheckInQuietly, let cue,
                  cue.stronglySupportsCheckIn, cue.agreement >= 7 else { return }
            self.quietCheckInDelivered = true
            let line = TurnSupport.checkIn.opening(in: self.language)
            self.messages = Array((self.messages + [.init(role: .assistant, content: line)]).suffix(32))
            self.affectStatus = BilingualText("宠物轻声问候了一句。", "Your pet checked in.")
            self.pose = .crouch
            self.speak(line, prosody: CompanionApproach.comfort.prosody)
        }
    }

    private func openBundledCapture(id: UUID, echo: Bool) throws {
        try bundledVoice.start(preferEchoCancellation: echo) { [weak self] event in
            guard let self, self.bundledVoiceID == id else { return }
            self.handleBundledVoice(event, id: id)
        }
    }

    private func checkBundledMic(id: UUID) {
        bundledMicCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled, self.bundledVoiceID == id,
                  !self.speaking, !self.thinking, (self.micLevel ?? 0) < 0.00001 else { return }
            if self.bundledVoice.canInterrupt {
                do { try self.openBundledCapture(id: id, echo: false) }
                catch {
                    self.stopHandsFree()
                    self.setStatus("无法读取麦克风。请检查系统的声音输入。", "Couldn't read the microphone. Check your system's sound input.")
                    return
                }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self.bundledVoiceID == id, !self.speaking,
                      !self.thinking, (self.micLevel ?? 0) < 0.00001 else { return }
            }
            self.setStatus("未收到麦克风声音。请检查「系统设置 → 声音 → 输入」。", "No microphone sound. Check System Settings → Sound → Input.")
        }
    }

    private func handleBundledVoice(_ event: BundledVoiceEvent, id: UUID) {
        guard let bundled else { return }
        switch event {
        case .level(let level): micLevel = level
        case .speaking:
            if !bundledVoice.canInterrupt && (thinking || speaking) { return }
            clearQuietFaces()
            userSpeaking = true
            bundledVoiceJob?.cancel()
            if thinking {
                replyJob?.cancel(); replyJob = nil
                if messages.last?.role == .user { messages.removeLast() }
                thinking = false
            }
            streamedReply = ""
            stopVoice()
            pendingMedia = nil
            setStatus("正在听…", "Listening…")
            bundledCamera?.beginVideoTurn()
        case .turn(let pcm):
            userSpeaking = false
            let video = bundledCamera?.endLocalVideoTurn()
            let cameraID = bundledCameraID
            guard bundledVoice.canInterrupt || (!thinking && !speaking) else {
                bundledVoice.finishTranscription()
                return
            }
            let requestedVideo = cameraEnabled
            let spokenLanguage = language
            setStatus("识别这句话…", "Transcribing…")
            transcribingUser = true
            bundledVoiceJob?.cancel()
            bundledVoiceJob = Task { [weak self] in
                defer {
                    if let self, self.bundledVoiceID == id, !Task.isCancelled {
                        self.transcribingUser = false
                        self.bundledVoice.finishTranscription()
                    }
                }
                let words = try? await bundled.transcribe(pcm, language: spokenLanguage)
                guard let self, !Task.isCancelled, self.bundledVoiceID == id else { return }
                guard let words, !words.isEmpty else {
                    self.setStatus("没听清，继续说就好。", "Didn't catch that. Just try again.")
                    return
                }
                // The original classifier was trained with at most 8 seconds of audio.
                let emotionPCM = pcm.prefix(AffectCapture.seconds * 16_000 * 2)
                var data = Data(capacity: emotionPCM.count * 2)
                emotionPCM.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for index in 0..<(emotionPCM.count / 2) {
                        let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                        var bits = (Float(sample) / 32768).bitPattern.littleEndian
                        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
                    }
                }
                let useVideo = requestedVideo && self.cameraEnabled && self.bundledCameraID == cameraID
                let media = AffectTurn(audio: .init(rate: 16_000, samples: data),
                                       frames: useVideo ? video?.frames ?? [] : [],
                                       expression: useVideo ? video?.expression : nil,
                                       faceFrames: useVideo ? video?.faces ?? [] : [])
                self.pendingMedia = (words, media, useVideo)
                self.draft = words
                self.send()
            }
        }
    }

    func toggleMic() {
        guard !cloudCallPhase.active else { return }
        if listening {
            finishVoiceTurn(id: recognitionID)
            return
        }
        guard !thinking, !permissionPending else { return }
        stopCameraPreview()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language.speechLocale)),
              recognizer.supportsOnDeviceRecognition else {
            setStatus("当前语言没有可用的离线听写，可以打字。", "On-device dictation isn't available in this language. You can type instead.")
            stopHandsFree()
            return
        }
        permissionPending = true
        let token = UUID()
        recognitionID = token
        Task {
            let speechGranted = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
            }
            guard recognitionID == token else { return }
            let audioGranted = speechGranted ? await MicrophonePermission.shared.request() : false
            guard recognitionID == token else { return }
            guard audioGranted else {
                permissionPending = false
                setStatus("没有麦克风或听写权限，可以继续打字。", "Microphone or speech permission isn't available. You can still type.")
                stopHandsFree()
                return
            }
            let useAffect = affectEnabled
            let wantsCamera = useAffect && cameraEnabled
            if wantsCamera { cameraState = .checkingPermission }
            let videoGranted = wantsCamera ? await AVCaptureDevice.requestAccess(for: .video) : false
            guard recognitionID == token else { return }
            if wantsCamera && !videoGranted {
                cameraEnabled = false
                cameraState = .denied
            }
            stopVoice()
            let req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true
            req.shouldReportPartialResults = true
            request = req
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                stopListening()
                stopHandsFree()
                setStatus("麦克风不可用。", "Microphone unavailable.")
                return
            }
            let gate = SpeechTapGate()
            let shouldSend = handsFree || autoSend
            voiceTurnAutoSend = shouldSend
            draft = ""
            pendingMedia = nil
            let capture = useAffect ? AffectCapture(trackExpression: true) : nil
            capturedTurn = capture
            videoRequestedForTurn = wantsCamera
            if videoGranted && cameraEnabled, let capture {
                cameraState = .starting
                setStatus("正在准备摄像头…", "Getting the camera ready…")
                capture.startCamera(storesForAnalysis: true) { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard let self, self.recognitionID == token, self.cameraEnabled, !self.finalizingVoice else { return }
                        switch event {
                        case .frame(let jpeg):
                            self.liveCameraImage = jpeg
                            self.cameraState = .active
                        case .frameWithoutUsableFace: break
                        case .unavailable:
                            self.liveCameraImage = nil
                            self.cameraState = .unavailable
                        }
                    }
                }
                // Let the camera warm up briefly; the mic is not listening yet.
                // A slow or unavailable camera never prevents voice chat.
                for _ in 0..<8 {
                    guard recognitionID == token else { return }
                    if cameraState != .starting { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                guard recognitionID == token else { return }
            }
            permissionPending = false
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                capture?.append(buffer)
                req.append(buffer)
                guard shouldSend, buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { return }
                let count = Int(buffer.frameLength)
                var energy: Float = 0
                for i in 0..<count { energy += channel[i] * channel[i] }
                if gate.push(rms: sqrt(energy / Float(count)), duration: Double(count) / format.sampleRate) {
                    Task { @MainActor in self?.finishVoiceTurn(id: token) }
                }
            }
            tapInstalled = true
            speechTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let words = result?.bestTranscription.formattedString
                let finished = result?.isFinal == true || error != nil
                let failed = error != nil
                Task { @MainActor in
                    guard let self, self.recognitionID == token else { return }
                    if let words { self.draft = words }
                    if finished {
                        if !failed || self.finalizingVoice { self.commitVoiceTurn(id: token) }
                        else {
                            self.stopListening()
                            self.stopHandsFree()
                            self.setStatus("离线听写结束。你可以检查识别文字，或打字。",
                                           "Dictation ended. Check the transcript or type your message.")
                        }
                    }
                }
            }
            do {
                try engine.start()
                listening = true
                if shouldSend { setStatus("正在听，说完停一下就会发送。", "Listening. Pause when you're done to send.") }
                else { setStatus("正在本机听写…再按一次停止。", "Listening on this Mac. Press again to stop.") }
                voiceTimeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(useAffect ? 8 : 25))
                    if !Task.isCancelled { self?.finishVoiceTurn(id: token) }
                }
            } catch {
                stopListening()
                stopHandsFree()
                setStatus("麦克风无法启动，可以打字。", "Couldn't start the microphone. You can type instead.")
            }
        }
    }

    private func finishVoiceTurn(id: UUID) {
        guard recognitionID == id, listening, !finalizingVoice else { return }
        finalizingVoice = true
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        if let capture = capturedTurn {
            completedMedia = capture.finish()
            capturedTurn = nil
        }
        liveCameraImage = nil
        if cameraState.isOpenOrStarting { cameraState = .idle }
        request?.endAudio()
        setStatus("正在完成听写…", "Finishing dictation…")
        voiceTimeout?.cancel()
        voiceTimeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { self?.commitVoiceTurn(id: id) }
        }
    }

    private func commitVoiceTurn(id: UUID) {
        guard recognitionID == id else { return }
        let sendAutomatically = voiceTurnAutoSend
        let media = completedMedia ?? capturedTurn?.finish()
        let requestedVideo = videoRequestedForTurn
        stopListening()
        let transcript = String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(800))
        if !transcript.isEmpty && (media != nil || requestedVideo) { pendingMedia = (transcript, media, requestedVideo) }
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stopHandsFree()
            setStatus("没听清，麦克风已关闭。可以再开启对话或打字。",
                      "No speech caught. The mic is off. Start another conversation or type.")
        }
        else if sendAutomatically { send() }
        else { setStatus("听写完成。确认文字后发送。", "Dictation complete. Review and send when ready.") }
    }

    private func stopListening() {
        recognitionID = UUID()
        permissionPending = false
        finalizingVoice = false
        _ = capturedTurn?.finish()
        capturedTurn = nil
        completedMedia = nil
        videoRequestedForTurn = false
        liveCameraImage = nil
        if cameraState.isOpenOrStarting { cameraState = .idle }
        voiceTimeout?.cancel()
        voiceTimeout = nil
        engine.stop()
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        request?.endAudio()
        speechTask?.cancel()
        request = nil
        speechTask = nil
        listening = false
    }
}

struct ChatView: View {
    @ObservedObject var pet: PetState
    @State private var phrase = ""
    @State private var action = Pose.crouch
    @State private var feedback: BilingualText?
    @State private var voiceMenu = false
    @State private var memoryMenu = false
    @State private var setupMenu = false
    @State private var liveVoiceMenu = false
    @State private var affectMenu = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                let breed = pet.breed.name(in: pet.language)
                Text(pet.text("和\(breed)聊聊", "Chat with your \(breed)")).font(.title2.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Picker(pet.text("语言", "Language"), selection: Binding(get: { pet.language }, set: pet.setLanguage)) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }.fixedSize()
            }
            HStack {
                Button(pet.text("试听声音", "Preview voice")) { pet.previewVoice(pet.selectedVoiceOption) }
                    .disabled(pet.thinking || pet.listening || pet.handsFree)
                Button(pet.text("声音：", "Voice: ") + pet.voiceTitle(for: pet.selectedVoiceOption)) { voiceMenu.toggle() }
                    .popover(isPresented: $voiceMenu, arrowEdge: .bottom) { voicePicker }
                Button(pet.text("它记得什么", "Memory")) { memoryMenu.toggle() }
                    .accessibilityLabel(pet.text("它记得什么", "What it remembers"))
                    .popover(isPresented: $memoryMenu, arrowEdge: .bottom) { CompanionMemoryView(pet: pet) }
                Spacer()
                Button(pet.text("新对话", "New chat")) { pet.clearSession() }
            }
            HStack {
                Toggle(pet.text("语音回复", "Read replies aloud"), isOn: $pet.readAloud).onChange(of: pet.readAloud) { _, on in
                    if !on { pet.stopReplyPlayback() }
                }
                Spacer()
                if pet.hasBundledModels && pet.handsFree {
                    ProgressView(value: Double(min(1, (pet.micLevel ?? 0) * 14)))
                        .progressViewStyle(.linear).frame(width: 64)
                        .accessibilityLabel(pet.text("麦克风音量", "Microphone level"))
                }
                if pet.speaking {
                    Button(pet.text("停止播放", "Stop audio")) { pet.stopReplyPlayback() }
                }
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        if pet.messages.isEmpty {
                            Text(pet.text("试试「坐下」或「站起来」，也可以教它自己的口令。",
                                          "Try “sit” or “stand up,” or teach your pet a command."))
                                .foregroundStyle(.secondary)
                        }
                        ForEach(pet.messages) { turn in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(turn.role == .user ? pet.text("你", "You") : pet.breed.name(in: pet.language)).font(.caption.bold())
                                Text(turn.content).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if !pet.streamedReply.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pet.breed.name(in: pet.language)).font(.caption.bold())
                                Text(pet.streamedReply).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }.padding(12)
                }.background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    .onChange(of: pet.messages.count) { _, _ in reader.scrollTo("end", anchor: .bottom) }
                    .onChange(of: pet.streamedReply) { _, _ in reader.scrollTo("end", anchor: .bottom) }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(pet.status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(pet.localModel == .available ? pet.text("本地聊天", "Local chat") : pet.text("连接聊天", "Connect chat")) {
                    setupMenu.toggle()
                }.popover(isPresented: $setupMenu, arrowEdge: .top) { LocalChatSetupView(pet: pet) }
                Button(pet.geminiLinkedActive ? pet.text("Gemini 联动中", "Gemini linked") :
                       pet.text("云端通话", "Cloud call")) { liveVoiceMenu.toggle() }
                    .sheet(isPresented: $liveVoiceMenu) { RealtimeVoiceView(pet: pet, call: pet.realtimeVoice) }
            }
            HStack(alignment: .firstTextBaseline) {
                if let status = pet.affectStatus {
                    Text(status.rendered(in: pet.language)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(pet.affectEnabled ? pet.text("感知已开", "Sensing on") :
                    pet.text("声音与画面", "Voice and camera")) {
                    affectMenu.toggle()
                }.popover(isPresented: $affectMenu, arrowEdge: .top) { AffectSetupView(pet: pet) }
            }
            if pet.cameraEnabled || pet.cameraState == .denied {
                HStack(alignment: .center, spacing: 10) {
                    if let jpeg = pet.liveCameraImage, let image = NSImage(data: jpeg) {
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: 62, height: 62).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .accessibilityLabel(pet.text("通话摄像头画面", "Live call camera view"))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Label(pet.cameraState.title(in: pet.language, armed: pet.cameraEnabled),
                              systemImage: pet.cameraState == .active ? "video.fill" : "video")
                            .font(.callout.weight(.medium))
                        if pet.cameraState == .unavailable || pet.cameraState == .denied {
                            Text(pet.text("可以继续语音或打字。", "Voice and typing are still available."))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button(pet.cameraEnabled ? pet.text("关摄像头", "Turn camera off") : pet.text("关闭提示", "Dismiss")) {
                        pet.setCameraParticipation(false)
                    }
                }.padding(8).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            if let learned = pet.latestLearning {
                Label(pet.text("已学到：", "Learned: ") + learned, systemImage: "checkmark.circle").font(.caption)
            }
            if let note = pet.memoryProposal {
                VStack(alignment: .leading, spacing: 6) {
                    Text(pet.text("要记住这条吗？", "Remember this?")).font(.callout.bold())
                    Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button(pet.text("不用记", "Don't save")) { pet.dismissNote() }
                        Button(pet.text("记住", "Remember")) { pet.acceptNote() }.buttonStyle(.borderedProminent)
                    }
                }.padding(8).background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                TextField(pet.text("说点什么…", "Type a message…"), text: $pet.draft).onSubmit { pet.send() }
                Button(pet.geminiLinkedActive ? pet.text("结束联动", "End linked voice") :
                       pet.handsFree ? pet.text("结束语音", "End voice chat") : pet.text("开始语音", "Start voice chat")) {
                    pet.toggleHandsFree()
                }.disabled(!pet.handsFree && (pet.thinking || pet.listening))
                Button(pet.text("发送", "Send")) { pet.send() }.buttonStyle(.borderedProminent)
                    .disabled(pet.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || pet.thinking || pet.listening)
            }
            DisclosureGroup(pet.text("训练这只宠物", "Train your pet")) {
                VStack(alignment: .leading, spacing: 8) {
                    Picker(pet.text("聊天偏好", "Reply style"), selection: $pet.training.style) {
                        ForEach(ReplyStyle.allCases, id: \.self) { Text($0.title(in: pet.language)).tag($0) }
                    }.onChange(of: pet.training.style) { _, _ in pet.saveTraining() }
                    HStack {
                        TextField(pet.text("口令，例如：乖乖坐好", "Command, e.g. park it"), text: $phrase)
                        Picker(pet.text("动作", "Action"), selection: $action) {
                            ForEach(availableActions, id: \.self) { Text($0.title(in: pet.language)).tag($0) }
                        }.fixedSize()
                        Button(pet.text("教给它", "Teach")) {
                            if pet.training.teach(phrase, pose: action) {
                                pet.saveTraining()
                                let key = Training.key(phrase)
                                feedback = BilingualText("记住了。回聊天框输入「\(key)」试试看。",
                                                         "Learned! Try typing “\(key)” in chat.")
                                phrase = ""
                            } else {
                                feedback = BilingualText("请输入 1–36 字的口令。每只最多记 24 条。",
                                                         "Use 1–36 characters. A pet can learn up to 24 commands.")
                            }
                        }
                    }
                    ForEach(pet.training.commands.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text("\(key) → \(pet.training.commands[key]?.title(in: pet.language) ?? "")")
                            Spacer()
                            Button(pet.text("忘记", "Forget")) { pet.training.commands.removeValue(forKey: key); pet.saveTraining() }
                        }
                    }
                    if let feedback { Text(feedback.rendered(in: pet.language)).font(.caption).foregroundStyle(.secondary) }
                }.padding(.top, 8)
            }.id(pet.breed.id)
        }.padding(16).frame(minWidth: 426, minHeight: 310)
            .onChange(of: pet.breed) { _, _ in phrase = ""; feedback = nil; action = .crouch }
    }

    private var availableActions: [Pose] {
        pet.breed.id == "siamese" ? Pose.allCases : [.ready, .crouch]
    }

    private var voicePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(pet.text("选一个声音", "Choose a voice")).font(.headline)
            Text(pet.text("先试听，再给这只宠物选一个声音。", "Preview a voice before choosing it for this pet."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(pet.voiceOptions) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pet.voiceTitle(for: item)).font(.body.bold())
                        Text(pet.voiceDescription(for: item)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(pet.text("试听", "Preview")) { pet.previewVoice(item) }
                        .accessibilityLabel(pet.text("试听", "Preview ") + pet.voiceTitle(for: item))
                        .disabled(pet.listening || pet.thinking || pet.handsFree)
                    Button(pet.selectedVoiceOption == item ? pet.text("在用", "Selected") : pet.text("使用", "Use")) { pet.chooseVoice(item) }
                        .accessibilityLabel(pet.voiceTitle(for: item) + (pet.selectedVoiceOption == item
                            ? pet.text("，正在使用", ", selected") : pet.text("，选用", ", use this voice")))
                        .disabled(pet.selectedVoiceOption == item)
                }
            }
            if pet.speaking { Button(pet.text("停止试听", "Stop preview")) { pet.stopVoice() } }
        }.padding(14).frame(width: 340)
    }
}

struct LocalChatSetupView: View {
    @ObservedObject var pet: PetState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(pet.text("本地聊天", "Local chat")).font(.headline)
            Text(pet.localModel.title(in: pet.language)).fixedSize(horizontal: false, vertical: true)
            Text(pet.text("中英文回复在本机生成。无需账号或付费 API。",
                          "Chinese and English replies run on this Mac. No account or paid API is needed."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if pet.localModel == .needsModel || pet.localModel == .downloadFailed {
                Button(pet.text("下载聊天模型（约 1 GB）", "Download chat model (about 1 GB)")) {
                    pet.downloadLocalModel()
                }.buttonStyle(.borderedProminent)
            }
            if pet.localModel == .downloading { ProgressView().controlSize(.small) }
            if !pet.hasBundledModels {
                HStack {
                    Link(pet.text("获取 Ollama", "Get Ollama"), destination: URL(string: "https://ollama.com/download/mac")!)
                    Spacer()
                    Button(pet.text("重新检查", "Check again")) { Task { await pet.checkLocalModel() } }
                        .disabled(pet.localModel == .checking || pet.localModel == .downloading)
                }
            }
        }.padding(16).frame(width: 350)
            .task { await pet.checkLocalModel() }
    }
}

// A native adaptation of LiveKit's background-observer pattern. The call
// sends its mic stream independently; only this observer sees camera frames.
// https://livekit.com/blog/observer-pattern-voice-agent-guardrails
@MainActor
final class CloudAffectObserver: ObservableObject {
    @Published private(set) var cameraState = CameraState.idle {
        didSet { if oldValue != cameraState { onSummaryChanged?() } }
    }
    @Published private(set) var result: AffectObservation?
    @Published private(set) var analysing = false
    @Published private(set) var unavailable = false
    var onSummaryChanged: (() -> Void)?
    private let worker = BundledPetRuntime.installed.map(BundledPetWorker.init)
    var available: Bool { worker != nil }
    private var generation = UUID()
    private var capture: AffectCapture?
    private var segmentTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var audio: AsyncStream<Data?>.Continuation?
    private weak var call: NativeLiveCall?

    private struct Sample: Sendable { let pcm: Data; let frames: [Data] }

    nonisolated static func modelAudio(_ pcm: Data) -> AffectTurn.Audio? {
        let prefix = pcm.prefix(AffectCapture.seconds * LiveVoiceWire.sendRate * 2)
        guard prefix.count >= 3200, prefix.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: prefix.count * 2)
        prefix.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for index in 0..<(prefix.count / 2) {
                let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))
                var bits = (Float(sample) / 32768).bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
            }
        }
        return .init(rate: LiveVoiceWire.sendRate, samples: bytes)
    }

    func start(call: NativeLiveCall, onEstimate: @escaping (AffectObservation) -> Void) {
        guard self.call == nil, let worker, call.phase == .connected else { return }
        let id = UUID()
        generation = id
        self.call = call
        let camera = AffectCapture(faceOnly: true)
        capture = camera
        let (audioFrames, audioSink) = AsyncStream<Data?>.makeStream(bufferingPolicy: .bufferingNewest(24))
        let (samples, sampleSink) = AsyncStream<Sample>.makeStream(bufferingPolicy: .bufferingNewest(1))
        audio = audioSink
        call.onLocalAudio = { audioSink.yield($0) }
        segmentTask = Task.detached(priority: .utility) {
            defer { sampleSink.finish() }
            var detector = BundledTurnDetector()
            let playbackEndOfTurn = Data(count: 28_800)
            for await frame in audioFrames {
                guard !Task.isCancelled else { break }
                for event in detector.push(frame ?? playbackEndOfTurn) {
                    switch event {
                    case .speaking: camera.beginVideoTurn()
                    case .turn(let pcm): sampleSink.yield(Sample(pcm: pcm, frames: camera.endVideoTurn()))
                    case .level: break
                    }
                }
            }
        }
        analysisTask = Task { [weak self] in
            for await sample in samples {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.analysing = true
                self.result = nil
                self.unavailable = false
                self.onSummaryChanged?()
                do {
                    let transcript = try await worker.transcribe(sample.pcm, language: .en)
                    guard !transcript.isEmpty, AppLanguage.spokenLanguage(of: transcript, fallback: .en) == .en else {
                        throw LocalChatError.invalid
                    }
                    let input = AffectTurn(text: transcript, audio: Self.modelAudio(sample.pcm), frames: sample.frames)
                    let result = try await worker.emotion(input)
                    guard self.generation == id, !Task.isCancelled else { return }
                    self.result = result
                    onEstimate(result)
                } catch {
                    guard self.generation == id, !Task.isCancelled else { return }
                    self.unavailable = true
                }
                self.analysing = false
                self.onSummaryChanged?()
            }
        }
        cameraState = .checkingPermission
        Task { [weak self] in
            let allowed = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
                ? true : await AVCaptureDevice.requestAccess(for: .video)
            guard let self, self.generation == id else { return }
            guard allowed else { self.cameraState = .denied; return }
            self.cameraState = .starting
            camera.startCamera(storesForAnalysis: false) { [weak self] event in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == id else { return }
                    switch event {
                    case .frame, .frameWithoutUsableFace: if self.cameraState != .active { self.cameraState = .active }
                    case .unavailable: self.cameraState = .unavailable
                    }
                }
            }
        }
    }

    func stop() {
        generation = UUID()
        call?.onLocalAudio = nil
        call = nil
        audio?.finish(); audio = nil
        segmentTask?.cancel(); segmentTask = nil
        analysisTask?.cancel(); analysisTask = nil
        _ = capture?.finish(); capture = nil
        result = nil; analysing = false; unavailable = false; cameraState = .idle
        onSummaryChanged?()
    }
}

struct RealtimeVoiceView: View {
    @ObservedObject var pet: PetState
    @ObservedObject var call: NativeLiveCall
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var shareReplyStyle = false
    @State private var linkedMode = true
    @State private var linkedCamera = false
    @State private var collapsing = false

    private var replyStyle: LiveCallStyle {
        LiveCallStyle(briefReplies: pet.memory.briefReplies, listenWhenVenting: pet.memory.rules[.venting] == .listen)
    }

    private var status: String {
        switch call.phase {
        case .idle: pet.text("麦克风关闭", "Microphone off")
        case .permission: pet.text("等待麦克风授权…", "Waiting for microphone permission…")
        case .connecting: pet.text("正在连接 Gemini…", "Connecting to Gemini…")
        case .connected where call.speaking && call.canInterrupt:
            pet.text("宠物说话中 · 你可以直接插话", "Your pet is speaking · You can interrupt")
        case .connected where call.speaking:
            pet.text("宠物说话中 · 播完自动继续听", "Your pet is speaking · Listening resumes after playback")
        case .connected: pet.text("通话中 · 直接说话就好", "Connected · Just start speaking")
        case .ended: pet.text("已挂断 · 麦克风关闭", "Call ended · Microphone off")
        case .timedOut: pet.text("已到 5 分钟通话上限 · 麦克风关闭", "Five-minute limit reached · Microphone off")
        case .microphoneDenied: pet.text("请在系统设置 → 隐私与安全性 → 麦克风中允许 PetSense。", "Allow PetSense in System Settings → Privacy & Security → Microphone.")
        case .audioUnavailable: pet.text("无法启动音频。检查系统的麦克风和扬声器后重试。", "Couldn't start audio. Check your microphone and speakers, then retry.")
        case .failed: pet.text("通话连接失败或中断。检查网络、Gemini API Key 和模型权限。", "The call couldn't connect or was interrupted. Check your network, Gemini API key and model access.")
        case .serviceEnded: pet.text("Gemini 已结束通话 · 麦克风关闭", "Gemini ended the call · Microphone off")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(pet.text("云端通话 · Gemini", "Cloud call · Gemini"), systemImage: "waveform")
                .font(.title2.weight(.semibold))
            if pet.geminiLinkedActive {
                Text(pet.text("表情联动中。回到聊天窗口就可以直接说话。",
                              "Linked voice is active. Return to chat and start speaking."))
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(pet.text("回到聊天", "Back to chat")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(pet.text("结束联动", "End linked voice"), role: .destructive) {
                        pet.suspendSession()
                        dismiss()
                    }.buttonStyle(.borderedProminent).tint(.red)
                }
            } else {
                if !call.phase.active {
                    Picker(pet.text("通话模式", "Call mode"), selection: $linkedMode) {
                        Text(pet.text("表情联动", "Expression-linked")).tag(true)
                        Text(pet.text("Gemini Live", "Gemini Live")).tag(false)
                    }.pickerStyle(.segmented)
                }
                if linkedMode && !call.phase.active { linkedSetup }
                else { liveSetup }
            }
        }.padding(22).frame(width: 410)
            .onChange(of: call.phase) { _, phase in if phase == .connected { collapseToPet() } }
            .onDisappear {
                if !collapsing {
                    call.hangUp()
                    pet.setCloudCamera(false)
                }
                apiKey = ""
            }
    }

    private var linkedSetup: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(pet.text("不用按键。你说完停一下，宠物就参考这一轮的线索回答，随后继续听。",
                          "No push-to-talk. Pause when you're done. Your pet responds using the current cues and then listens again."))
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Gemini API Key", text: $apiKey).textFieldStyle(.roundedBorder)
            Toggle(pet.text("让表情也参与本次通话", "Use facial cues in this call"), isOn: $linkedCamera)
                .disabled(!BundledPetRuntime.hasBundledFaceModel)
            Text(pet.text("只发送本次通话的转写文字、近期回复和回应提示；不发送录音、画面或本机记忆。不保存密钥。Gemini 可能收费；单次最多 5 分钟、12 条请求。",
                          "Gemini receives this call's transcripts, recent replies and response guidance. Audio, video and saved memories stay on this Mac. The key isn't saved. Usage may cost money; up to five minutes and 12 requests."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(pet.text("关闭", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(pet.text("开始表情联动", "Start linked voice")) {
                    if pet.startGeminiLinkedCall(key: apiKey, useCamera: linkedCamera) {
                        apiKey = ""
                        dismiss()
                    }
                }.buttonStyle(.borderedProminent)
                    .disabled(!pet.hasBundledModels || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || apiKey.count > 256)
            }
        }
    }

    private var liveSetup: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(status).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            SecureField("Gemini API Key", text: $apiKey)
                .textFieldStyle(.roundedBorder).disabled(call.phase.active)
            Text(pet.text("通话把麦克风音频发给 Gemini 来回复并生成字幕，可能产生费用。字幕不保存，画面留在本机。密钥不保存，单次最多 5 分钟。",
                          "Gemini receives microphone audio for replies and captions and may charge for use. Captions aren't saved; video stays on this Mac. The key isn't saved. Calls last up to five minutes."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(pet.text("从我的通话里学习偏好", "Learn preferences from my calls"),
                   isOn: Binding(get: { pet.automaticLearning }, set: pet.setAutomaticLearning))
                .disabled(call.phase.active)
            if pet.automaticLearning {
                Text(pet.text("从 Gemini 返回的语音转写里提取偏好，只存偏好，不存转写全文。",
                              "Pick out preferences from Gemini's speech transcript. Only preferences are saved, not the full transcript."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if replyStyle.hasPreferences {
                Toggle(pet.text("本次向 Gemini 分享回复风格", "Share reply style with Gemini for this call"), isOn: $shareReplyStyle)
                    .disabled(call.phase.active)
                Text(pet.text("只分享回复长短和吐槽时先听这两类设置，不发送昵称或其他记忆。",
                              "Only shares reply length and listen-first settings, not nicknames or other memories."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let learned = pet.latestLearning, call.phase.active {
                Label(pet.text("已学到：", "Learned: ") + learned, systemImage: "checkmark.circle")
                    .font(.caption)
            }
            if pet.canUseCloudCamera {
                Toggle(pet.text("打开本机摄像头", "Use local camera"),
                       isOn: Binding(get: { pet.cloudCameraRequested }, set: pet.setCloudCamera))
                if pet.cloudCameraRequested {
                    Text(pet.text("摄像头只在通话中开启。画面和情绪估计不发给 Gemini。",
                                  "Camera runs only during the call. Video and affect estimates stay on this Mac."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Button(pet.text("关闭", "Close")) { call.hangUp(); dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if call.phase.active {
                    Button(pet.text("挂断", "Hang up"), role: .destructive) { call.hangUp() }
                        .buttonStyle(.borderedProminent).tint(.red)
                    if call.phase == .connected {
                        Button(pet.text("收起", "Minimise")) { collapseToPet() }
                    }
                } else {
                    Button(pet.text("开始通话", "Start call")) {
                        pet.suspendSession()
                        pet.clearLearningNotice()
                        call.start(key: apiKey, chinese: pet.language == .zh, learnFromSpeech: pet.automaticLearning,
                                   showCaptions: true, style: shareReplyStyle ? replyStyle : .init())
                        shareReplyStyle = false
                        apiKey = ""
                    }.buttonStyle(.borderedProminent)
                        .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || apiKey.count > 256)
                }
            }
        }
    }

    private func collapseToPet() {
        collapsing = true
        dismiss()
        pet.hideChatForCloudCall?()
    }
}

// Native mini-player-style controls inside the pet surface, not a second window.
struct FloatingCallBar: View {
    @ObservedObject var pet: PetState

    private var activeLabel: String {
        if pet.cloudCallPhase != .connected { return pet.text("正在连接", "Connecting") }
        return pet.speaking ? pet.text("正在说话", "Speaking") : pet.text("通话中", "In call")
    }

    private var cameraLabel: String {
        pet.cloudCameraRequested ? pet.text("关摄像头", "Turn camera off") : pet.text("开摄像头", "Turn camera on")
    }

    private var textLabel: String {
        pet.showCloudCallText ? pet.text("隐藏字幕", "Hide captions") : pet.text("显示字幕", "Show captions")
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Label(activeLabel, systemImage: "waveform").font(.caption.weight(.semibold)).lineLimit(1)
                Spacer(minLength: 1)
                control(pet.showCloudCallText ? "captions.bubble.fill" : "captions.bubble", textLabel) {
                    pet.toggleCloudCallText()
                }
                control(pet.cloudCameraState == .active ? "video.fill" : "video.slash", cameraLabel) {
                    pet.setCloudCamera(!pet.cloudCameraRequested)
                }
                .disabled(!pet.canUseCloudCamera)
                .help(pet.canUseCloudCamera ? cameraLabel : pet.text("本机情绪感知目前仅支持英文", "Local affect sensing currently supports English"))
                control("phone.down.fill", pet.text("挂断", "Hang up"), destructive: true) { pet.hangUpCloudCall() }
            }
            if pet.showCloudCallText && pet.cloudCallPhase == .connected {
                VStack(alignment: .leading, spacing: 3) {
                    if !pet.cloudSubtitles.user.isEmpty {
                        subtitle(pet.text("你", "You"), pet.cloudSubtitles.user)
                    }
                    if !pet.cloudSubtitles.reply.isEmpty {
                        subtitle(pet.text("宠物", "Pet"), pet.cloudSubtitles.reply)
                    }
                    if pet.cloudSubtitles.user.isEmpty && pet.cloudSubtitles.reply.isEmpty {
                        Text(pet.text("说话后字幕会出现在这里", "Captions appear here when you speak"))
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if let learned = pet.latestLearning {
                        Text(pet.text("已学到：", "Learned: ") + learned)
                            .font(.caption2.weight(.medium)).lineLimit(1)
                    }
                    if let line = pet.cloudCallCaption {
                        Text(line).font(.caption2.weight(.medium)).lineLimit(1)
                    }
                    if let sources = pet.cloudCallSources {
                        Text(sources).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 3)
            }
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(.primary.opacity(0.14)))
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 3)
    }

    private func subtitle(_ role: String, _ line: String) -> some View {
        (Text(role + " · ").bold() + Text(String(line.suffix(110))))
            .font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }

    private func control(_ symbol: String, _ label: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(destructive ? Color.white : Color.primary)
                .frame(width: 29, height: 27)
                .background(destructive ? Color.red : Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
}

private final class FloatingCallBarHost: NSHostingView<FloatingCallBar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct AffectSetupView: View {
    @ObservedObject var pet: PetState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(pet.text("声音与画面", "Voice and camera")).font(.headline)
            HStack {
                Button(pet.previewState.isOpenOrStarting ? pet.text("结束预览", "End preview") :
                           pet.text("预览摄像头", "Preview camera")) { pet.toggleCameraPreview() }
                    .disabled(!(pet.canTestCamera || pet.previewState.isOpenOrStarting))
                Spacer()
                Text(pet.previewState.title(in: pet.language, armed: false))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let jpeg = pet.testCameraImage, let image = NSImage(data: jpeg) {
                HStack {
                    Spacer()
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: 160, height: 160).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .accessibilityLabel(pet.text("本机摄像头预览", "Local camera preview"))
                    Spacer()
                }
            }
            if pet.previewState == .denied || pet.cameraState == .denied {
                Text(pet.text("在「系统设置 → 隐私与安全性 → 摄像头」允许 PetSense 后可重试。",
                              "Allow PetSense in System Settings → Privacy & Security → Camera, then try again."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Text(pet.text("预览最多 12 秒，不开麦，不保存，也不交给模型。",
                          "Preview lasts up to 12 seconds. No microphone, saving, or model input."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(pet.text("本地语音可参考语气。摄像头可选，开启后也会参考表情。支持中英文对话。",
                          "Local voice chat can use voice cues. Turn on the optional camera to include facial cues. Works in Mandarin and English."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(pet.text("用语气和表情调整回应", "Adapt replies to voice and face cues"), isOn: $pet.affectEnabled)
                .disabled(pet.listening || pet.handsFree || pet.thinking || pet.cloudCallPhase.active)
                .onChange(of: pet.affectEnabled) { _, enabled in if !enabled { pet.setCameraParticipation(false) } }
            Toggle(pet.text("对话时使用摄像头", "Use camera during chat"),
                   isOn: Binding(get: { pet.cameraEnabled }, set: pet.setCameraParticipation))
                .disabled(!pet.cameraEnabled && !pet.canEnableCamera)
            if BundledPetRuntime.hasBundledFaceModel {
                Toggle(pet.text("安静的时候也可以主动关心我", "Let my pet check in when I'm quiet"),
                       isOn: $pet.checkInWhenQuiet)
                    .disabled(!pet.cameraEnabled || pet.handsFree)
            }
            Divider()
            Toggle(pet.text("单次听写后自动发送", "Auto-send a one-off dictation"), isOn: $pet.autoSend)
                .disabled(pet.listening || pet.handsFree)
            Button(pet.listening ? pet.text("停止单次听写", "Stop dictation") : pet.text("单次听写", "Dictate once")) {
                pet.toggleMic()
            }.disabled(pet.handsFree || pet.thinking)
        }.padding(16).frame(width: 375)
            .onDisappear { pet.stopCameraPreview() }
    }
}

struct CompanionMemoryView: View {
    @ObservedObject var pet: PetState
    @State private var situation = CompanionSituation.tired
    @State private var response = CompanionResponse.quiet
    @State private var showFeedback = false
    @State private var editingNote = false
    @State private var noteID: UUID?
    @State private var noteBody = ""
    @State private var keywords = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(pet.text("它记得什么", "What it remembers")).font(.headline)
            Text(pet.text("所有猫狗共用这些记忆。自定义内容在本地聊天里使用。",
                          "All pets share these memories. Custom notes are used in local chat."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle(pet.text("从每次聊天自动学习", "Learn from each chat"),
                   isOn: Binding(get: { pet.automaticLearning }, set: pet.setAutomaticLearning))
                .disabled(pet.realtimeVoice.phase.active)
            Text(pet.text("只记录明确的称呼、陪伴方式、回复长短和部分音乐偏好。不保留整段聊天。",
                          "Learns explicit nicknames, support and reply styles, and some music preferences. Does not keep full chats."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !pet.memory.learned.isEmpty {
                DisclosureGroup(pet.text("学到的偏好", "Learned preferences")) {
                    ForEach(pet.memory.learned) { item in
                        HStack {
                            Text(item.summary(in: pet.language))
                            Spacer()
                            Button(pet.text("忘记", "Forget")) { pet.forgetLearned(item.id) }
                                .accessibilityLabel(pet.text("忘记：", "Forget: ") + item.summary(in: pet.language))
                        }
                    }
                }
            }
            if editingNote {
                TextField(pet.text("写一句，例如：平时叫我小俊。", "Write a note, e.g. Call me Jun."),
                          text: $noteBody, axis: .vertical)
                    .lineLimit(2...4).textFieldStyle(.roundedBorder)
                TextField(pet.text("关键词可选，用逗号分开", "Optional keywords, separated by commas"), text: $keywords)
                    .textFieldStyle(.roundedBorder)
                Text(pet.text("不填关键词，相关时才使用；填写后，只在对话出现关键词时使用。",
                              "Leave keywords blank for general use. Add them to limit when this note is retrieved."))
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("\(noteBody.count)/\(CustomMemory.maxLength)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(pet.text("取消", "Cancel")) { editingNote = false }
                    Button(pet.text("保存", "Save")) {
                        if pet.saveNote(body: noteBody, keywords: keywords, id: noteID ?? UUID()) { editingNote = false }
                        showFeedback = true
                    }.buttonStyle(.borderedProminent)
                }
            } else {
                Button(pet.text("新增自定义记忆", "Add a custom memory")) { openEditor() }
                    .buttonStyle(.borderedProminent)
            }
            if !pet.memory.notes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(pet.memory.notes.reversed())) { note in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(note.body).fixedSize(horizontal: false, vertical: true)
                                    if !note.topicWords.isEmpty {
                                        Text(pet.text("关键词：", "Keywords: ") + note.keywords)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button(pet.text("修改", "Edit")) { openEditor(note) }
                                    .accessibilityLabel(pet.text("修改记忆：", "Edit memory: ") + note.body)
                                Button(pet.text("忘记", "Forget")) {
                                    pet.forgetNote(note.id)
                                    if noteID == note.id { editingNote = false }
                                    showFeedback = true
                                }.accessibilityLabel(pet.text("忘记记忆：", "Forget memory: ") + note.body)
                            }.padding(7).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }.frame(maxHeight: min(175, CGFloat(pet.memory.notes.count) * 62))
            }
            Divider()
            DisclosureGroup(pet.text("预设陪伴偏好", "Preset support preferences")) { presets }
            if showFeedback { Text(pet.status).font(.caption).foregroundStyle(.secondary) }
            Text(pet.text("只保存你明确教它的内容，不自动保存聊天或录音。",
                          "Only what you explicitly teach is saved. Chats and recordings aren't saved."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(width: 420)
    }

    private func openEditor(_ note: CustomMemory? = nil) {
        noteID = note?.id
        noteBody = note?.body ?? ""
        keywords = note?.keywords ?? ""
        editingNote = true
        showFeedback = false
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(pet.text("什么时候", "When"), selection: $situation) {
                ForEach(CompanionSituation.allCases) { Text($0.title(in: pet.language)).tag($0) }
            }
            Picker(pet.text("怎么陪你", "How to help"), selection: $response) {
                ForEach(CompanionResponse.allCases) { Text($0.title(in: pet.language)).tag($0) }
            }
            HStack {
                Spacer()
                Button(pet.text("记住这条", "Remember this")) {
                    pet.teach(response, for: situation)
                    showFeedback = true
                }.buttonStyle(.borderedProminent)
            }
            Divider()
            if pet.memory.rules.isEmpty {
                Text(pet.text("还没有保存的偏好。", "No preferences saved yet.")).foregroundStyle(.secondary)
            }
            ForEach(CompanionSituation.allCases) { saved in
                if let learned = pet.memory.rules[saved] {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading) {
                            Text(saved.title(in: pet.language)).font(.subheadline.bold())
                            Text(learned.title(in: pet.language)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(pet.text("修改", "Edit")) { situation = saved; response = learned }
                            .accessibilityLabel(pet.text("修改：", "Edit: ") + saved.title(in: pet.language))
                        Button(pet.text("忘记", "Forget")) { pet.forget(saved); showFeedback = true }
                            .accessibilityLabel(pet.text("忘记：", "Forget: ") + saved.title(in: pet.language))
                    }
                }
            }
        }.padding(.top, 6)
    }
}

@MainActor
final class DesktopApp: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let state = PetState()
    private var panel: PetPanel!
    private weak var petFigure: FloatingFigure?
    private weak var callBar: FloatingCallBarHost?
    private var callBarVisibility: AnyCancellable?
    private var chat: NSWindow?

    private func refreshLanguage() {
        let menu = NSMenu()
        let app = NSMenuItem()
        let actions = NSMenu()
        actions.addItem(withTitle: state.text("打开聊天", "Open Chat"), action: #selector(showChat), keyEquivalent: "t").target = self
        actions.addItem(withTitle: state.text("找回桌宠", "Recenter Pet"), action: #selector(recenter), keyEquivalent: "r").target = self
        actions.addItem(languageMenuItem())
        actions.addItem(.separator())
        actions.addItem(withTitle: state.text("退出 PetSense", "Quit PetSense"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = actions
        menu.addItem(app)
        NSApp.mainMenu = menu
        panel?.title = state.text("PetSense 桌宠", "PetSense Desktop Pet")
        chat?.title = chatTitle
    }

    private var chatTitle: String { state.text("PetSense 聊天", "PetSense Chat") }

    private func languageMenuItem() -> NSMenuItem {
        let languages = NSMenuItem(title: state.text("语言", "Language"), action: nil, keyEquivalent: "")
        let options = NSMenu()
        for language in AppLanguage.allCases {
            let item = options.addItem(withTitle: language.label, action: #selector(changeLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = language.rawValue
            item.state = language == state.language ? .on : .off
        }
        languages.submenu = options
        return languages
    }

    @objc private func changeLanguage(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let language = AppLanguage(rawValue: id) else { return }
        state.setLanguage(language)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        state.loadSaved()
        state.languageDidChange = { [weak self] in self?.refreshLanguage() }
        state.hideChatForCloudCall = { [weak self] in
            Task { @MainActor in
                guard let self, self.state.cloudCallPhase == .connected else { return }
                self.chat?.orderOut(nil)
            }
        }
        if Bundle.main.url(forResource: "Siamese", withExtension: "glb") != nil,
           !UserDefaults.standard.bool(forKey: "PetSense.SeenRefinedSiamese") {
            if let siamese = Breed.all.first(where: { $0.id == "siamese" }) {
                state.select(siamese)
                state.saveBreed()
            }
            UserDefaults.standard.set(true, forKey: "PetSense.SeenRefinedSiamese")
        }
        panel = PetPanel(contentRect: NSRect(x: 0, y: 0, width: 234, height: 162),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        refreshLanguage()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let pet = FloatingFigure(state: state)
        pet.autoresizingMask = []
        petFigure = pet
        pet.openChat = { [weak self] in self?.showChat() }
        pet.makeActionsMenu = { [weak self] in self?.petMenu() ?? NSMenu() }
        let surface = NSView(frame: NSRect(origin: .zero, size: PetCallLayout.petSize))
        let controls = FloatingCallBarHost(rootView: FloatingCallBar(pet: state))
        pet.frame = surface.bounds
        controls.isHidden = true
        surface.addSubview(pet)
        surface.addSubview(controls)
        callBar = controls
        panel.contentView = surface
        let restored = panel.setFrameUsingName("PetSense.BorderlessPet")
        panel.setFrameAutosaveName("PetSense.BorderlessPet")
        if restored { panel.setContentSize(NSSize(width: 234, height: 162)) }
        if !restored || !NSScreen.screens.contains(where: { $0.visibleFrame.contains(panel.frame) }) {
            recenter()
        }
        callBarVisibility = Publishers.CombineLatest(state.$cloudCallPhase, state.$showCloudCallText)
            .removeDuplicates(by: { $0.0 == $1.0 && $0.1 == $1.1 })
            .sink { [weak self] phase, showText in
                self?.layoutCallBar(active: phase.active, expanded: showText && phase == .connected)
        }
        panel.orderFrontRegardless()
    }

    private func layoutCallBar(active: Bool, expanded: Bool) {
        guard let panel, let pet = petFigure, let bar = callBar else { return }
        let petOrigin = NSPoint(x: panel.frame.minX, y: panel.frame.minY + pet.frame.minY)
        let layout = PetCallLayout(petOrigin: petOrigin, screen: panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame,
                                   active: active, expanded: expanded)
        panel.setFrame(layout.window, display: false)
        pet.frame = layout.pet
        bar.frame = layout.bar
        bar.isHidden = !active
        panel.displayIfNeeded()
    }

    @objc private func recenter() {
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - panel.frame.width - 22, y: screen.minY + 30))
        }
        panel.orderFrontRegardless()
    }

    private func petMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: state.text("聊天 / 训练", "Chat / Train"), action: #selector(showChat), keyEquivalent: "").target = self
        menu.addItem(withTitle: state.text("听它说话", "Say Hello"), action: #selector(voiceDemo), keyEquivalent: "").target = self
        menu.addItem(languageMenuItem())
        let voices = NSMenuItem(title: state.text("宠物声音", "Pet Voice"), action: nil, keyEquivalent: "")
        let samples = NSMenu()
        for style in PetVoice.allCases {
            let item = samples.addItem(withTitle: style.title(in: state.language), action: #selector(changeVoice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.state = style == state.voiceStyle ? .on : .off
        }
        voices.submenu = samples
        menu.addItem(voices)
        if petFigure?.hasSiameseRig == true {
            menu.addItem(withTitle: Pose.crouch.title(in: state.language), action: #selector(sitSiamese), keyEquivalent: "").target = self
            menu.addItem(withTitle: Pose.lie.title(in: state.language), action: #selector(lieSiamese), keyEquivalent: "").target = self
            menu.addItem(withTitle: Pose.ready.title(in: state.language), action: #selector(standSiamese), keyEquivalent: "").target = self
            menu.addItem(withTitle: state.text("播放完整动作", "Play Full Animation"), action: #selector(playSiamese), keyEquivalent: "").target = self
        } else if petFigure?.hasCollectionRig == true {
            menu.addItem(withTitle: Pose.crouch.title(in: state.language), action: #selector(sitSiamese), keyEquivalent: "").target = self
            menu.addItem(withTitle: Pose.ready.title(in: state.language), action: #selector(standSiamese), keyEquivalent: "").target = self
            let sound = state.breed.dog ? (state.text("汪叫动作", "Bark Animation"), "Bark") : (state.text("喵叫动作", "Meow Animation"), "Meow")
            for (title, clip) in [(state.text("走一走", "Walk"), "Walk"), (state.text("小跑", "Trot"), "Trot"),
                                  (state.text("跑步", "Run"), "Run"), sound] {
                let item = menu.addItem(withTitle: title, action: #selector(collectionMotion(_:)), keyEquivalent: "")
                item.representedObject = clip
                item.target = self
            }
        } else {
            menu.addItem(withTitle: (state.pose == .crouch ? Pose.ready : .crouch).title(in: state.language),
                         action: #selector(togglePose), keyEquivalent: "").target = self
        }
        let view = NSMenuItem(title: state.text("转身", "Rotate"), action: nil, keyEquivalent: "")
        let angles = NSMenu()
        angles.addItem(withTitle: state.text("面向我", "Face Me"), action: #selector(faceFront), keyEquivalent: "").target = self
        angles.addItem(withTitle: state.text("向左转", "Turn Left"), action: #selector(turnLeft), keyEquivalent: "").target = self
        angles.addItem(withTitle: state.text("向右转", "Turn Right"), action: #selector(turnRight), keyEquivalent: "").target = self
        view.submenu = angles
        menu.addItem(view)
        menu.addItem(withTitle: state.pinned ? state.text("取消置顶", "Unpin") : state.text("桌面置顶", "Keep on Top"),
                     action: #selector(togglePin), keyEquivalent: "").target = self
        for dog in [false, true] {
            let kind = NSMenuItem(title: dog ? state.text("换狗狗", "Choose a Dog") : state.text("换猫咪", "Choose a Cat"),
                                  action: nil, keyEquivalent: "")
            let breeds = NSMenu()
            for candidate in Breed.all where candidate.dog == dog {
                let item = breeds.addItem(withTitle: candidate.name(in: state.language), action: #selector(changeBreed(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = candidate.id
                item.state = candidate == state.breed ? .on : .off
            }
            kind.submenu = breeds
            menu.addItem(kind)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: state.text("模型署名", "Model Credits"), action: #selector(showModelCredits), keyEquivalent: "").target = self
        menu.addItem(withTitle: state.text("退出 PetSense", "Quit PetSense"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        return menu
    }

    @objc private func togglePose() { state.pose = state.pose == .ready ? .crouch : .ready }
    @objc private func faceFront() { petFigure?.faceFront() }
    @objc private func turnLeft() { petFigure?.turn(by: -.pi / 4) }
    @objc private func turnRight() { petFigure?.turn(by: .pi / 4) }
    @objc private func sitSiamese() { state.pose = .crouch }
    @objc private func standSiamese() { state.pose = .ready }
    @objc private func lieSiamese() { state.pose = .lie }
    @objc private func voiceDemo() { state.greet() }
    @objc private func changeVoice(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let preset = PetVoice(rawValue: id) else { return }
        state.chooseVoice(preset)
        state.previewVoice(preset)
    }
    @objc private func playSiamese() { state.pose = .ready; petFigure?.playSequence() }
    @objc private func collectionMotion(_ sender: NSMenuItem) {
        guard let clip = sender.representedObject as? String else { return }
        petFigure?.playCollectionMotion(clip, returnTo: state.pose)
    }
    @objc private func showModelCredits() {
        let dialog = NSAlert()
        dialog.messageText = state.text("Vinish 猫狗 · 模型署名", "Vinish Cats & Dogs · Model Credits")
        dialog.informativeText = state.text("这十个猫狗模型由 vinish.dev 创建，CC BY 4.0。原始 GLB 文件未修改。",
                                            "These ten cat and dog models were created by vinish.dev under CC BY 4.0. The original GLB files are unchanged.")
            + "\n\nhttps://vinish.dev/free-3d-models/cats\nhttps://vinish.dev/free-3d-models/dogs\nhttps://creativecommons.org/licenses/by/4.0/"
        dialog.addButton(withTitle: state.text("好", "OK"))
        NSApp.activate(ignoringOtherApps: true)
        dialog.runModal()
    }
    @objc private func togglePin() {
        state.pinned.toggle()
        panel.level = state.pinned ? .floating : .normal
    }
    @objc private func changeBreed(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let breed = Breed.all.first(where: { $0.id == id }) else { return }
        state.select(breed)
        state.saveBreed()
    }
    @objc func showChat() {
        if chat == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 492, height: 484),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
            window.title = chatTitle
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: ChatView(pet: state))
            window.center()
            chat = window
        }
        NSApp.activate(ignoringOtherApps: true)
        chat?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === chat { state.suspendSession() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panel?.orderFrontRegardless()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { state.suspendSession() }
}

#if !PETSENSE_TESTING
@main
struct PetSenseMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = DesktopApp()
        app.delegate = delegate
        app.run()
    }
}
#endif
