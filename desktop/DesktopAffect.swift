import AVFoundation
import CoreImage
import Darwin
import Foundation
import ImageIO
import Vision

struct AffectTurn: Encodable, Sendable {
    struct Audio: Encodable, Sendable {
        let rate: Int
        let samples: Data
    }
    var text = ""
    let audio: Audio?
    let frames: [Data]
    let expression: FaceExpression?
    let faceFrames: [Data]

    init(text: String = "", audio: Audio?, frames: [Data], expression: FaceExpression? = nil, faceFrames: [Data] = []) {
        self.text = text
        self.audio = audio
        self.frames = frames
        self.expression = expression
        self.faceFrames = faceFrames
    }

    // Only the original MELD inputs go to the model worker.
    private enum CodingKeys: String, CodingKey { case text, audio, frames }
    var withoutVideo: Self { Self(text: text, audio: audio, frames: []) }
}

enum FaceExpression: Sendable {
    case smileLike

    static func isSmileLike(lips: [CGPoint], eyesApart: Double) -> Bool {
        guard lips.count >= 6, eyesApart.isFinite, eyesApart > 0,
              lips.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              let left = lips.min(by: { $0.x < $1.x }),
              let right = lips.max(by: { $0.x < $1.x }) else { return false }
        let width = right.x - left.x
        guard width / eyesApart >= 0.78 else { return false }
        let middle = lips.filter { abs($0.x - (left.x + right.x) / 2) <= width * 0.23 }.map(\.y)
        guard middle.count >= 2, let bottom = middle.min(), let top = middle.max(),
              top - bottom < width * 0.36 else { return false }
        let center = (bottom + top) / 2
        return min(left.y, right.y) - center >= width * 0.035
            && abs(left.y - right.y) <= width * 0.10
    }

    static func sustained(_ frames: [Bool]) -> Self? {
        guard frames.count >= 3, frames.suffix(3).allSatisfy({ $0 }) else { return nil }
        return .smileLike
    }
}

enum VoiceDelivery: Sendable {
    case soft, animated

    static func estimate(_ audio: AffectTurn.Audio?) -> Self? {
        guard let audio, (8_000...96_000).contains(audio.rate) else { return nil }
        let stride = max(1, audio.rate / 4_000)
        let rate = Double(audio.rate) / Double(stride)
        let limit = min(audio.samples.count / 4, audio.rate * 8)
        let x: [Double] = audio.samples.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            Swift.stride(from: 0, to: limit, by: stride).map { i in
                let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
                let sample = Double(Float(bitPattern: bits))
                return sample.isFinite ? min(1, max(-1, sample)) : 0
            }
        }
        let size = Int(rate * 0.042), hop = Int(rate * 0.035)
        guard x.count >= size else { return nil }
        var voiced: [(level: Double, frequency: Double)] = []
        for i in Swift.stride(from: 0, through: x.count - size, by: hop) {
            let window = x[i..<(i + size)]
            let mean = window.reduce(0, +) / Double(size)
            let values = window.map { $0 - mean }
            let rms = sqrt(values.reduce(0) { $0 + $1 * $1 } / Double(size))
            guard rms >= 0.006, rms < 0.65, let hz = pitch(values, rate: rate) else { continue }
            voiced.append((rms, hz))
        }
        guard voiced.count >= 9 else { return nil }
        let pitches = voiced.map(\.frequency).sorted()
        let lo = pitches[pitches.count / 5], hi = pitches[pitches.count * 4 / 5]
        let pitchSpan = 12 * log2(hi / lo)
        if pitchSpan >= 4 { return .animated }
        let levels = voiced.map(\.level).sorted()
        if pitchSpan < 2.5, levels[levels.count / 2] < 0.024, levels[levels.count * 4 / 5] < 0.04 {
            return .soft
        }
        return nil
    }

    private static func pitch(_ x: [Double], rate: Double) -> Double? {
        let lower = Int(rate / 400), upper = Int(rate / 75)
        var correlations = Array(repeating: 0.0, count: upper + 1)
        for lag in (lower - 1)...upper {
            var product = 0.0, a = 0.0, b = 0.0
            for i in 0..<(x.count - lag) {
                let lhs = x[i], rhs = x[i + lag]
                product += lhs * rhs; a += lhs * lhs; b += rhs * rhs
            }
            if a * b > 1e-12 { correlations[lag] = product / sqrt(a * b) }
        }
        for lag in lower..<upper where correlations[lag] >= 0.77
            && correlations[lag] >= correlations[lag - 1] && correlations[lag] >= correlations[lag + 1] {
            return rate / Double(lag)
        }
        return nil
    }
}

struct TurnDelivery: Sendable {
    let voice: VoiceDelivery?
    let expression: FaceExpression?
    var support: TurnSupport?
    var approach: CompanionApproach?
    var referencesFace = false

    var prosody: ReplyProsody {
        if support != nil { return CompanionApproach.comfort.prosody }
        return approach?.prosody ?? .natural
    }

    var guidance: String? {
        if let support { return support.guidance }
        if let approach { return approach.guidance }
        return switch (voice, expression) {
        case (.soft, .some):
            "Keep a warm, even tone. If helpful, ask whether they want company or want to talk more."
        case (.soft, nil):
            "Use a gentle, unhurried reply. Make room for them to talk, without assuming anything is wrong."
        case (.animated, _), (nil, .some):
            "If it fits their words, respond with a little more warmth and energy. Do not assume they are happy."
        case (nil, nil): nil
        }
    }
}

struct FaceAffectCue: Decodable, Sendable {
    let label: String
    let score: Double
    let agreement: Int
    let frames: Int

    var isStable: Bool {
        (3...8).contains(frames) && (3...frames).contains(agreement)
            && Double(agreement) / Double(frames) >= 0.66 && score.isFinite && (0.76...1).contains(score)
    }
    var supportsCheckIn: Bool { label == "sad" && isStable }

    var stronglySupportsCheckIn: Bool { supportsCheckIn && score >= 0.88 }
}

struct ReplyProsody: Equatable, Sendable {
    let speed: Double
    let pause: Double
    static let natural = Self(speed: 1, pause: 0)
}

/// Keep reply strategy separate from rendering, as in EmpaAva and PHILIA.
/// These are conversational choices, not declarations of a user's feelings.
enum CompanionApproach: String, CaseIterable, Sendable {
    case celebrate, comfort, listen, reassure, makeRoom, clarify, normal

    var guidance: String? {
        switch self {
        case .celebrate:
            "If they shared something good, celebrate that specific thing with them. Otherwise stay warm without assuming good news."
        case .comfort:
            "Offer quiet company or an invitation to talk. Acknowledge what they said. Do not assume they are sad or give advice unless asked."
        case .listen:
            "Acknowledge what they said and give them room to finish. Offer to listen, without debating, labelling them, or rushing into advice."
        case .reassure:
            "Respond steadily and without pressure. If it fits their words, offer a choice between company and thinking through one small next step. Do not assume danger."
        case .makeRoom:
            "Do not claim to know what they dislike. If they expressed discomfort, gently offer to change the subject. Otherwise stay on their topic."
        case .clarify:
            "Follow up with one short, curious question about what happened if context invites it. Do not presume it was good or bad news."
        case .normal: nil
        }
    }

    var prosody: ReplyProsody {
        switch self {
        case .celebrate: .init(speed: 1.045, pause: 0.05)
        case .comfort: .init(speed: 0.93, pause: 0.17)
        case .listen: .init(speed: 0.96, pause: 0.11)
        case .reassure: .init(speed: 0.90, pause: 0.20)
        case .makeRoom: .init(speed: 0.97, pause: 0.08)
        case .clarify: .init(speed: 1.02, pause: 0.10)
        case .normal: .natural
        }
    }

    static func decide(text: String, voice: VoiceDelivery?, face: FaceAffectCue?) -> (Self?, Bool) {
        let key = Training.key(text.replacingOccurrences(of: "’", with: "'"))
        let clauses: [(Self, [String])] = [
            (.celebrate, ["我很开心", "我好开心", "太开心了", "我很高兴", "i'm so happy", "i'm happy", "i am happy", "i'm excited"]),
            (.comfort, ["我好难过", "我很难过", "我有点难过", "我今天有点难过", "我想哭", "i'm sad", "i feel sad", "i feel down"]),
            (.listen, ["我好生气", "我很生气", "我有点生气", "我气死了", "i'm angry", "i'm so angry", "i feel angry", "i'm frustrated"]),
            (.reassure, ["我好害怕", "我很害怕", "我有点害怕", "我好紧张", "i'm scared", "i feel scared", "i'm nervous", "i'm afraid"]),
            (.makeRoom, ["我觉得有点恶心", "我觉得不舒服", "i feel disgusted", "i'm grossed out"]),
            (.clarify, ["我好惊讶", "我很惊讶", "我没想到", "i'm surprised", "i didn't expect", "i wasn't expecting"])
        ]
        let direct = ["别问", "不要问", "直接回答", "就回答", "不用安慰", "别安慰", "don't ask", "just answer", "don't comfort",
                      "我不难过", "我没有难过", "我不生气", "我不害怕", "i'm not sad", "i'm not angry", "i'm not scared"]
        let hasDirectRequest = direct.contains { key.hasPrefix($0) || key.contains("，" + $0) || key.contains(", " + $0) }
        if hasDirectRequest { return (.normal, false) }
        let reported = clauses.filter { _, prefixes in
            prefixes.contains { phrase in
                guard key.hasPrefix(phrase) else { return false }
                guard phrase.first?.isASCII == true, key.count > phrase.count else { return true }
                return !key.dropFirst(phrase.count).first!.isLetter
            }
        }
        if reported.count == 1 { return (reported[0].0, false) }
        if reported.count > 1 { return (.normal, false) }
        guard let face, face.isStable else { return (nil, false) }
        switch face.label {
        case "happy": return voice == .soft ? (.normal, false) : (.celebrate, true)
        case "sad": return voice == .animated ? (.normal, false) : (.comfort, true)
        case "angry": return (.listen, true)
        case "fearful": return (.reassure, true)
        case "disgust": return (.makeRoom, true)
        case "surprised": return (.clarify, true)
        case "neutral": return (.normal, true)
        default: return (nil, false)
        }
    }
}

/// PHILIA-style late fusion: combine independent observations after sensing.
/// No missing channel votes, and an explicit request always wins.
enum TurnSupport: Equatable, Sendable {
    case listenFirst, checkIn

    var guidance: String {
        switch self {
        case .listenFirst:
            "Start with a specific, empathetic acknowledgment of what they said. Ask if they want to talk or would prefer company. Do not give advice unless asked."
        case .checkIn:
            "Briefly offer company or ask if they'd like to talk. Accept what the person said. Never claim to see them or know their feelings."
        }
    }

    func opening(in language: AppLanguage) -> String {
        language.text("我在呢。你想聊聊，还是想让我安静陪你一会儿？",
                      "I'm here with you. Want to talk, or would you rather I just keep you company?")
    }

    static func isBriefReassurance(_ text: String) -> Bool {
        let key = Training.key(text.replacingOccurrences(of: "’", with: "'"))
        return ["我没事", "我没事啊", "我没事呀", "没事", "还好", "我还好", "我挺好的",
                "i'm okay", "i am okay", "i'm ok", "i am ok", "i'm fine", "i am fine", "it's okay"].contains(key)
    }

    static func decide(text: String, voice: VoiceDelivery?, face: FaceAffectCue?) -> Self? {
        let key = Training.key(text.replacingOccurrences(of: "’", with: "'"))
        if ["我难过", "我好难过", "我很难过", "我今天有点难过", "我心情不好", "我今天心情不好", "我想哭",
            "i feel sad", "i'm sad", "i am sad", "i feel down", "i'm upset", "i feel lonely"].contains(key) {
            return .listenFirst
        }
        guard isBriefReassurance(text), let face, voice != .animated else { return nil }
        if face.stronglySupportsCheckIn || (face.supportsCheckIn && voice == .soft) { return .checkIn }
        return nil
    }
}

enum CameraState: Equatable {
    case idle, checkingPermission, starting, active, denied, unavailable

    var isOpenOrStarting: Bool {
        self == .checkingPermission || self == .starting || self == .active
    }

    func title(in language: AppLanguage, armed: Bool) -> String {
        switch self {
        case .idle: armed ? language.text("语音开始后开启摄像头", "Camera starts with voice chat") : language.text("摄像头已关闭", "Camera off")
        case .checkingPermission: language.text("等待摄像头授权…", "Waiting for camera permission…")
        case .starting: language.text("摄像头正在启动…", "Starting the camera…")
        case .active: language.text("正在使用摄像头", "Camera in use")
        case .denied: language.text("摄像头未获授权", "Camera permission denied")
        case .unavailable: language.text("没收到画面", "No camera frames received")
        }
    }
}

enum CameraEvent: Sendable {
    case frame(Data)
    case frameWithoutUsableFace
    case unavailable
}

/// Face-first visual input (as in PHILIA), using macOS Vision instead of a
/// separate MediaPipe runtime. The region is not a face identity or an emotion.
enum LocalFaceRegion {
    static func cropRect(for faces: [CGRect], in extent: CGRect) -> CGRect? {
        guard faces.count == 1, let box = faces.first, !extent.isEmpty, !extent.isInfinite,
              box.minX.isFinite, box.minY.isFinite, box.width.isFinite, box.height.isFinite,
              box.width >= 0.08, box.height >= 0.08 else { return nil }
        let area = CGRect(x: extent.minX + box.minX * extent.width,
                          y: extent.minY + box.minY * extent.height,
                          width: box.width * extent.width, height: box.height * extent.height)
        let largestSide = max(area.width, area.height)
        let side = min(extent.width, extent.height, ceil(largestSide * 1.28))
        guard side >= largestSide, side >= 36 else { return nil }
        let x = min(max(extent.minX, floor(area.midX - side / 2)), extent.maxX - side)
        let y = min(max(extent.minY, floor(area.midY - side / 2)), extent.maxY - side)
        let region = CGRect(x: x, y: y, width: side, height: side)
        return region.contains(area) ? region : nil
    }

    private static func face(in frame: CIImage)
        -> (VNFaceObservation, VNFaceLandmarkRegion2D, VNFaceLandmarkRegion2D, VNFaceLandmarkRegion2D)? {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(ciImage: frame, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil, let faces = request.results, faces.count == 1,
              let face = faces.first, let marks = face.landmarks,
              let leftEye = marks.leftEye, leftEye.pointCount > 0,
              let rightEye = marks.rightEye, rightEye.pointCount > 0,
              let lips = marks.outerLips, lips.pointCount > 0 else { return nil }
        return (face, leftEye, rightEye, lips)
    }

    static func smileLike(in frame: CIImage) -> Bool {
        guard let (face, leftEye, rightEye, lips) = face(in: frame),
              abs(face.yaw?.doubleValue ?? 0) <= 0.45,
              cropRect(for: [face.boundingBox], in: frame.extent) != nil else { return false }
        let width = face.boundingBox.width * frame.extent.width
        let height = face.boundingBox.height * frame.extent.height
        func points(_ region: VNFaceLandmarkRegion2D) -> [CGPoint] {
            region.normalizedPoints.map { CGPoint(x: $0.x * width, y: $0.y * height) }
        }
        func center(_ points: [CGPoint]) -> CGPoint {
            CGPoint(x: points.map(\.x).reduce(0, +) / Double(points.count),
                    y: points.map(\.y).reduce(0, +) / Double(points.count))
        }
        let eyes = [center(points(leftEye)), center(points(rightEye))].sorted { $0.x < $1.x }
        let dx = eyes[1].x - eyes[0].x, dy = eyes[1].y - eyes[0].y
        let distance = hypot(dx, dy)
        guard distance >= 14 else { return false }
        let c = dx / distance, s = dy / distance
        let level = points(lips).map { CGPoint(x: $0.x * c + $0.y * s, y: $0.y * c - $0.x * s) }
        return FaceExpression.isSmileLike(lips: level, eyesApart: distance)
    }

    static func image(from frame: CIImage) -> CIImage? {
        guard let (face, _, _, _) = face(in: frame),
              let crop = cropRect(for: [face.boundingBox], in: frame.extent) else { return nil }
        let scale = 256 / crop.width
        return frame.cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .cropped(to: CGRect(x: 0, y: 0, width: 256, height: 256))
    }

}

struct TurnCameraBuffer {
    private var frames: [Data] = []
    private var faceFrames: [Data] = []
    private var expressions: [Bool] = []
    private(set) var enabled = false
    private(set) var storesForAnalysis = false
    private var latest: Data?
    private(set) var receivedFrame = false

    mutating func begin(storesForAnalysis: Bool) {
        enabled = true
        self.storesForAnalysis = storesForAnalysis
        receivedFrame = false
        latest = nil
        frames.removeAll()
        faceFrames.removeAll()
        expressions.removeAll()
    }

    mutating func append(_ frame: Data, smileLike: Bool? = nil, face: Data? = nil) -> Bool {
        guard enabled, !frame.isEmpty else { return false }
        receivedFrame = true
        latest = frame
        if storesForAnalysis {
            if frames.count < 32 { frames.append(frame) }
            if let face {
                if faceFrames.count >= 8 { faceFrames.removeFirst() }
                faceFrames.append(face)
            }
            if let smileLike {
                expressions.append(smileLike)
                if expressions.count > 8 { expressions.removeFirst() }
            }
        }
        return true
    }

    mutating func markFrameWithoutAnalysis() {
        guard enabled else { return }
        receivedFrame = true
        latest = nil
    }

    mutating func beginTurn(seedLatest: Bool = true) {
        guard enabled else { return }
        storesForAnalysis = true
        frames = seedLatest ? latest.map { [$0] } ?? [] : []
        faceFrames.removeAll()
        expressions.removeAll()
    }

    mutating func endTurn() -> [Data] {
        storesForAnalysis = false
        return takeSamples()
    }

    mutating func stop(discard: Bool) {
        enabled = false
        latest = nil
        if discard { frames.removeAll(); expressions.removeAll(); faceFrames.removeAll() }
    }

    mutating func takeFaces() -> [Data] {
        defer { faceFrames.removeAll() }
        return faceFrames
    }

    mutating func takeExpression() -> FaceExpression? {
        defer { expressions.removeAll() }
        return FaceExpression.sustained(expressions)
    }

    mutating func takeSamples() -> [Data] {
        let total = frames.count
        let count = min(8, total)
        guard count > 0 else { return [] }
        let result: [Data] = (0..<count).map { index in
            let middle = (index * total + total / 2) / count
            return frames[min(total - 1, middle)]
        }
        frames.removeAll()
        return result
    }
}

enum ObservedAffect: String, Decodable {
    case anger, disgust, fear, joy, neutral, sadness, surprise

    func title(in language: AppLanguage) -> String {
        switch self {
        case .anger: language.text("生气", "anger")
        case .disgust: language.text("厌恶", "disgust")
        case .fear: language.text("害怕", "fear")
        case .joy: language.text("开心", "joy")
        case .neutral: language.text("中性", "neutral")
        case .sadness: language.text("难过", "sadness")
        case .surprise: language.text("惊讶", "surprise")
        }
    }

    var suggestedTone: String? {
        switch self {
        case .sadness, .fear: "Keep the reply calm and low-pressure."
        case .anger, .disgust: "Keep the reply calm and matter-of-fact."
        case .joy: "A gently upbeat tone may fit the conversation."
        case .surprise, .neutral: nil
        }
    }
}

struct AffectObservation: Decodable {
    let label: ObservedAffect
    let confidence: Double
    let accepted: Bool
    let audio: Bool
    let video: Bool
    var tone: String? { accepted && (audio || video) ? label.suggestedTone : nil }

    var canShowEstimate: Bool { accepted && confidence.isFinite && (audio || video) }

    func sources(in language: AppLanguage, faceOnly: Bool = false) -> String {
        let visual = faceOnly ? language.text("人脸", "face") : language.text("画面", "camera")
        return [language.text("文字", "Text"), audio ? language.text("声音", "voice") : nil,
                video ? visual : nil].compactMap { $0 }.joined(separator: " + ")
    }
}

/// Retains at most one short turn in memory. The camera is never started until
/// the user opts in and grants permission.
final class AffectCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let faceOnly: Bool
    private let trackExpression: Bool
    private static let cameraQueue = DispatchQueue(label: "org.petsense.camera")
    private let sampleQueue = DispatchQueue(label: "org.petsense.camera.frames")
    private let ci = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
    private var session: AVCaptureSession?
    private var active = true
    private var rate = 0
    private var pcm = Data()
    private var cameraBuffer = TurnCameraBuffer()
    private var cameraEvents: (@Sendable (CameraEvent) -> Void)?
    private let idleFace: (@Sendable (Data?) -> Void)?
    private var lastFrame = -Double.infinity
    static let seconds = 8

    init(faceOnly: Bool = false, trackExpression: Bool = false,
         idleFace: (@Sendable (Data?) -> Void)? = nil) {
        self.faceOnly = faceOnly
        self.trackExpression = trackExpression
        self.idleFace = idleFace
        super.init()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let sampleRate = Int(buffer.format.sampleRate.rounded())
        guard (8_000...96_000).contains(sampleRate), let channel = buffer.floatChannelData?[0] else { return }
        lock.withLock {
            guard active, rate == 0 || rate == sampleRate else { return }
            rate = sampleRate
            let remaining = sampleRate * Self.seconds - pcm.count / MemoryLayout<Float>.size
            let count = min(remaining, Int(buffer.frameLength))
            if count > 0 {
                pcm.append(UnsafeRawBufferPointer(start: channel, count: count * MemoryLayout<Float>.size)
                    .bindMemory(to: UInt8.self))
            }
        }
    }

    func startCamera(storesForAnalysis: Bool, onEvent: @escaping @Sendable (CameraEvent) -> Void) {
        let canStart = lock.withLock {
            guard active, !cameraBuffer.enabled else { return false }
            cameraBuffer.begin(storesForAnalysis: storesForAnalysis)
            lastFrame = -.infinity
            cameraEvents = onEvent
            return true
        }
        guard canStart else { return }
        Self.cameraQueue.async { [weak self] in
            guard let self, self.lock.withLock({ self.active && self.cameraBuffer.enabled }), self.session == nil else { return }
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device) else {
                self.cameraFailed()
                return
            }
            let session = AVCaptureSession()
            session.beginConfiguration()
            if session.canSetSessionPreset(.medium) { session.sessionPreset = .medium }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: self.sampleQueue)
            guard session.canAddInput(input), session.canAddOutput(output) else {
                session.commitConfiguration()
                self.cameraFailed()
                return
            }
            session.addInput(input)
            session.addOutput(output)
            session.commitConfiguration()
            guard self.lock.withLock({ self.active && self.cameraBuffer.enabled }) else { return }
            self.session = session
            session.startRunning()
            guard session.isRunning else { self.cameraFailed(); return }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.cameraFailed(onlyIfNoFrame: true)
        }
    }

    private func cameraFailed(onlyIfNoFrame: Bool = false) {
        let notify = lock.withLock { () -> (@Sendable (CameraEvent) -> Void)? in
            guard active, cameraBuffer.enabled, !onlyIfNoFrame || !cameraBuffer.receivedFrame else { return nil }
            cameraBuffer.stop(discard: true)
            let callback = cameraEvents
            cameraEvents = nil
            return callback
        }
        if let notify {
            stopSession()
            notify(.unavailable)
        }
    }

    func stopCamera(discard: Bool = true) {
        lock.withLock {
            cameraBuffer.stop(discard: discard)
            cameraEvents = nil
        }
        stopSession()
    }

    func beginVideoTurn() { lock.withLock { cameraBuffer.beginTurn(seedLatest: !faceOnly) } }
    func endVideoTurn() -> [Data] { lock.withLock { cameraBuffer.endTurn() } }

    func endLocalVideoTurn() -> (frames: [Data], expression: FaceExpression?, faces: [Data]) {
        lock.withLock { (cameraBuffer.endTurn(), cameraBuffer.takeExpression(), cameraBuffer.takeFaces()) }
    }

    private func stopSession() {
        Self.cameraQueue.async { [self] in
            session?.stopRunning()
            session = nil
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample))
        guard now.isFinite, lock.withLock({
            guard active, cameraBuffer.enabled, now - lastFrame >= 0.25 else { return false }
            lastFrame = now
            return true
        }), let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let captured = CIImage(cvPixelBuffer: buffer)
        let tracking = trackExpression && lock.withLock { cameraBuffer.storesForAnalysis }
        let smileLike = tracking && !BundledPetRuntime.hasBundledFaceModel ? LocalFaceRegion.smileLike(in: captured) : nil
        let exportForFace = (tracking || idleFace != nil) && BundledPetRuntime.hasBundledFaceModel
        let image: CIImage
        if faceOnly {
            guard let region = LocalFaceRegion.image(from: captured) else {
                let notify = lock.withLock { () -> (@Sendable (CameraEvent) -> Void)? in
                    guard active, cameraBuffer.enabled else { return nil }
                    cameraBuffer.markFrameWithoutAnalysis()
                    return cameraEvents
                }
                notify?(.frameWithoutUsableFace)
                return
            }
            image = region
        } else {
            let scale = max(256 / captured.extent.width, 256 / captured.extent.height)
            let scaled = captured.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let crop = CGRect(x: (scaled.extent.midX - 128).rounded(.down),
                              y: (scaled.extent.midY - 128).rounded(.down), width: 256, height: 256)
            image = scaled.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        }
        let colourSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        var faceJPEG: Data?
        if exportForFace {
            let scale = min(1, 384 / max(captured.extent.width, captured.extent.height))
            let reduced = captured.transformed(by: .init(scaleX: scale, y: scale))
            faceJPEG = ci.jpegRepresentation(of: reduced, colorSpace: colourSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.75])
        }
        guard let jpeg = ci.jpegRepresentation(of: image, colorSpace: colourSpace,
                                               options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.82]),
              jpeg.count <= 256_000 else { return }
        let (notify, idle) = lock.withLock { () -> ((@Sendable (CameraEvent) -> Void)?, Bool) in
            guard active, cameraBuffer.append(jpeg, smileLike: smileLike, face: tracking ? faceJPEG : nil)
            else { return (nil, false) }
            return (cameraEvents, !tracking && !cameraBuffer.storesForAnalysis)
        }
        notify?(.frame(jpeg))
        if idle { idleFace?(faceJPEG) }
    }

    func finish() -> AffectTurn? {
        let turn = lock.withLock { () -> AffectTurn? in
            guard active else { return nil }
            active = false
            let sampled = cameraBuffer.takeSamples()
            let expression = cameraBuffer.takeExpression()
            let faceFrames = cameraBuffer.takeFaces()
            cameraBuffer.stop(discard: true)
            cameraEvents = nil
            let audio: AffectTurn.Audio? = pcm.isEmpty ? nil : .init(rate: rate, samples: pcm)
            pcm = Data()
            return audio != nil || !sampled.isEmpty
                ? AffectTurn(audio: audio, frames: sampled, expression: expression, faceFrames: faceFrames) : nil
        }
        stopSession()
        return turn
    }
}

struct DesktopAffect {
    enum Failure: Error { case notConfigured, noResult }
    let python: URL
    let source: URL
    let root: URL
    let cache: URL

    static var installed: Self? {
        guard let bundled = Bundle.main.resourceURL,
              let data = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("PetSense/EmotionRuntime") else { return nil }
        let python = data.appendingPathComponent("venv/bin/python3")
        let source = bundled.appendingPathComponent("EmotionSource")
        let root = bundled.appendingPathComponent("EmotionWeights")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: data.appendingPathComponent("ready").path),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("features/active_features.json").path)
        else { return nil }
        return Self(python: python, source: source, root: root, cache: data.appendingPathComponent("cache"))
    }

    func predict(_ turn: AffectTurn) async throws -> AffectObservation {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let input = Pipe(), output = Pipe()
            _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            process.executableURL = python
            process.arguments = ["-I", "-c", """
                import sys,runpy
                sys.path.insert(0,sys.argv.pop(1))
                runpy.run_module('petsense_live_app.desktop_inference',run_name='__main__')
                """, source.path, "--root", root.path, "--cache", cache.path]
            process.environment = ["PATH": "/usr/bin:/bin", "HF_HUB_OFFLINE": "1",
                                   "TRANSFORMERS_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1"]
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            var body = try JSONEncoder().encode(turn)
            body.append(10)
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 24, execute: timeout)
            defer { timeout.cancel() }
            try? input.fileHandleForWriting.write(contentsOf: body)
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let observation = try? JSONDecoder().decode(AffectObservation.self, from: data),
                  (0...1).contains(observation.confidence) else { throw Failure.noResult }
            return observation
        }.value
    }
}
