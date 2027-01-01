import AVFoundation
import Accelerate
import Foundation

enum LocalVoiceIssue: LocalizedError, Equatable {
    case microphoneDenied, speechDenied, missingMicrophone, recognitionUnavailable
    case dictationDisabled, languageMissing, recognitionInterrupted
    case noSpeech, inputChanged, synthesisFailed, noVoice, expired

    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "未获得麦克风权限。请在「系统设置 → 隐私与安全性 → 麦克风」中允许漫格录音。"
        case .speechDenied: "未获得语音识别权限。请在「系统设置 → 隐私与安全性 → 语音识别」中允许漫格。也可按 M 手动打点。"
        case .missingMicrophone: "未找到可用的麦克风。请连接输入设备并检查「系统设置 → 声音 → 输入」。"
        case .recognitionUnavailable: "当前语言的设备端语音识别不可用。请检查本机听写语言，或按 M 手动打点。没有上传录音。"
        case .dictationDisabled: "系统听写未开启。请在「系统设置 → 键盘 → 听写」中开启听写并选择录音语言，或按 M 手动打点。"
        case .languageMissing: "本机缺少所选语言的听写资源。请在「系统设置 → 键盘 → 听写」中添加语言，待资源就绪后重试。也可按 M 手动打点。"
        case .recognitionInterrupted: "本机语音识别服务已中断。请检查「系统设置 → 键盘 → 听写」后重试，或按 M 手动打点。"
        case .noSpeech: "本机未能定位这些对白。请检查录音和朗读稿，或按 M 手动打点。"
        case .inputChanged: "输入设备已改变或录音写入中断，请检查麦克风和磁盘空间后重录。"
        case .synthesisFailed: "系统音色未能生成录音。请在系统设置中检查已安装的朗读声音，或更换音色。"
        case .noVoice: "未找到可用的本机系统音色。请先在系统设置中添加朗读声音。"
        case .expired: "录音或对白已经改变。为避免覆盖新编辑，本次未应用。"
        }
    }
    var settings: URL? {
        let pane: String
        switch self {
        case .microphoneDenied: pane = "com.apple.preference.security?Privacy_Microphone"
        case .speechDenied: pane = "com.apple.preference.security?Privacy_SpeechRecognition"
        case .missingMicrophone, .inputChanged: pane = "com.apple.Sound-Settings.extension?input"
        case .recognitionUnavailable, .dictationDisabled, .languageMissing, .recognitionInterrupted:
            pane = "com.apple.Keyboard-Settings.extension"
        case .synthesisFailed, .noVoice: pane = "com.apple.Accessibility-Settings.extension?SpokenContent"
        default: return nil
        }
        return URL(string: "x-apple.systempreferences:" + pane)
    }
}

struct VoiceMeter: Sendable {
    var seconds = 0.0
    var peak: Float = 0
    var fraction: Double { ((20 * log10(Double(max(0.00001, peak))) + 60) / 60).bounded(0, 1) }
}

/// The input tap does no synchronous disk writes. Core Audio copies the
/// incoming buffers into its own queue and converts to 48 kHz signed PCM.
/// The lock also orders shutdown against the final in-flight callback.
final class VoicePCMWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let input: AudioStreamBasicDescription
    private let streaming: Bool
    private var output: ExtAudioFileRef?
    private var failed = false
    private var frames: Int64 = 0
    private var peak: Float = 0

    init(_ url: URL, format: AVAudioFormat, streaming: Bool) throws {
        var client = format.streamDescription.pointee
        guard client.mFormatID == kAudioFormatLinearPCM, client.mSampleRate.isFinite,
              client.mSampleRate > 0, client.mChannelsPerFrame > 0 else { throw LocalVoiceIssue.missingMicrophone }
        input = client
        self.streaming = streaming
        let channels = min(2, client.mChannelsPerFrame)
        var pcm = AudioStreamBasicDescription(mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: channels * 2, mFramesPerPacket: 1, mBytesPerFrame: channels * 2,
            mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0)
        var file: ExtAudioFileRef?
        guard ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType, &pcm, nil,
                AudioFileFlags.eraseFile.rawValue, &file) == noErr, let file else {
            throw StudioError("无法创建本地录音，请检查磁盘空间。")
        }
        guard ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout.size(ofValue: client)), &client) == noErr,
              !streaming || ExtAudioFileWriteAsync(file, 0, nil) == noErr else {
            ExtAudioFileDispose(file)
            throw StudioError("当前输入格式无法转换为 48 kHz WAV。")
        }
        output = file
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        append(buffer.audioBufferList, format: buffer.format, count: buffer.frameLength)
    }

    func install(on node: AVAudioNode) throws {
        let count = AVAudioFrameCount(max(1024, input.mSampleRate / 10))
        #if compiler(>=6.4)
            if #available(macOS 27.0, *) {
                try node.installAudioTap(onBus: 0, bufferSize: count, format: nil) { [self] buffer, _ in
                    buffer.withUnsafeAudioBufferList {
                        append($0, format: buffer.format, count: AVAudioFrameCount(buffer.frameLength))
                    }
                }
                return
            }
        #endif
        node.installTap(onBus: 0, bufferSize: count, format: nil) { @Sendable [self] buffer, _ in append(buffer) }
    }

    func append(_ buffers: UnsafePointer<AudioBufferList>, format: AVAudioFormat, count: AVAudioFrameCount) {
        guard count > 0 else { return }
        lock.withLock {
            guard let output, !failed else { return }
            let actual = format.streamDescription.pointee
            guard actual.mSampleRate == input.mSampleRate, actual.mChannelsPerFrame == input.mChannelsPerFrame,
                  actual.mFormatID == input.mFormatID, actual.mFormatFlags == input.mFormatFlags,
                  actual.mBytesPerFrame == input.mBytesPerFrame else { failed = true; return }
            if streaming, actual.mFormatFlags & kAudioFormatFlagIsFloat != 0, actual.mBitsPerChannel == 32 {
                for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers)) {
                    guard let address = b.mData else { continue }
                    let length = min(Int(b.mDataByteSize) / 4, Int(count) * Int(b.mNumberChannels))
                    var value: Float = 0
                    vDSP_maxmgv(address.assumingMemoryBound(to: Float.self), 1, &value, vDSP_Length(length))
                    if value.isFinite { peak = max(peak, value) }
                }
            }
            let status = streaming ? ExtAudioFileWriteAsync(output, count, buffers) : ExtAudioFileWrite(output, count, buffers)
            if status == noErr { frames += Int64(count) } else { failed = true }
        }
    }

    func meter() throws -> VoiceMeter {
        try lock.withLock {
            guard !failed else { throw LocalVoiceIssue.inputChanged }
            defer { peak *= 0.65 }
            return VoiceMeter(seconds: Double(frames) / input.mSampleRate, peak: peak)
        }
    }
    func finish() throws {
        let state = lock.withLock { () -> (ExtAudioFileRef?, Bool) in
            defer { output = nil }
            return (output, failed || frames == 0)
        }
        if let file = state.0 {
            guard ExtAudioFileDispose(file) == noErr, !state.1 else { throw LocalVoiceIssue.inputChanged }
        }
    }
    deinit { try? finish() }
}

protocol VoiceInput: Actor {
    func start(_ url: URL) async throws
    func meter() throws -> VoiceMeter
    func finish() throws
    func cancel()
}

/// AVAudioEngine lives solely on the capture actor. Nothing accesses the
/// input device before the user's explicit Start action and authorization.
actor MicrophoneInput: VoiceInput {
    private var engine: AVAudioEngine?
    private var writer: VoicePCMWriter?

    func start(_ url: URL) async throws {
        cancel()
        #if DEBUG
            if ProcessInfo.processInfo.environment["MANGA_STUDIO_UI_CHECK"] != nil {
                throw LocalVoiceIssue.microphoneDenied
            }
        #endif
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .audio)
        default: allowed = false
        }
        try Task.checkCancellation()
        guard allowed else { throw LocalVoiceIssue.microphoneDenied }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw LocalVoiceIssue.missingMicrophone }
        let graph = AVAudioEngine()
        let node = graph.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw LocalVoiceIssue.missingMicrophone }
        let sink = try VoicePCMWriter(url, format: format, streaming: true)
        do { try sink.install(on: node) } catch { throw LocalVoiceIssue.inputChanged }
        self.engine = graph
        self.writer = sink
        do {
            graph.prepare()
            try graph.start()
        } catch {
            cancel()
            throw LocalVoiceIssue.missingMicrophone
        }
    }
    func meter() throws -> VoiceMeter {
        guard let writer, engine?.isRunning == true else { throw LocalVoiceIssue.inputChanged }
        return try writer.meter()
    }
    func finish() throws {
        if let engine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        engine = nil
        defer { writer = nil }
        try writer?.finish()
    }
    func cancel() { try? finish() }
}
