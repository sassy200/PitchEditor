import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@main
struct PitchEditorApp: App {
    @StateObject private var host = StandaloneAudioHost()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 0) {
                PitchEditorView(
                    bridge: host.bridge,
                    isStandalone: true,
                    hostBpmProvider: { host.bpm },
                    hostSampleProvider: { host.currentSample },
                    isPlayingProvider: { host.isPlaying },
                    onMicToggle: { active in host.toggleMic(active) },
                    onImportAudio: { host.importingMainAudio = true },
                    onImportGhost: { host.importingGhostAudio = true },
                    onExportWav: { host.prepareWavExport() }
                )

                // Standalone Transport Footer
                HStack(spacing: 16) {
                    Button(action: { host.togglePlay() }) {
                        Label(host.isPlaying ? "Stop" : "Play", systemImage: host.isPlaying ? "stop.fill" : "play.fill")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(host.isPlaying ? Color.red : Color.green)
                            .foregroundColor(.black)
                            .cornerRadius(6)
                    }
                    Button(action: { host.currentSample = 0 }) {
                        Image(systemName: "backward.end.fill")
                    }
                    HStack(spacing: 6) {
                        Text("BPM:").font(.caption).foregroundColor(.gray)
                        Stepper("\(Int(host.bpm))", value: $host.bpm, in: 50...220)
                            .frame(width: 110)
                    }
                    Spacer()
                    Text("Standalone Host (AUv3 'Cust: PitchEditor' Ready for Logic Pro)")
                        .font(.caption)
                        .foregroundColor(.gray)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(red: 0.07, green: 0.075, blue: 0.085))
            }
            .fileImporter(isPresented: $host.importingMainAudio, allowedContentTypes: [.audio]) { res in
                if case .success(let url) = res { host.loadAudioFile(url: url, isGhost: false) }
            }
            .fileImporter(isPresented: $host.importingGhostAudio, allowedContentTypes: [.audio]) { res in
                if case .success(let url) = res { host.loadAudioFile(url: url, isGhost: true) }
            }
            .fileExporter(isPresented: $host.exportingWav, document: WavFileDocument(data: host.exportedWavData), contentType: .wav, defaultFilename: "TunedVocal.wav") { _ in }
        }
    }
}

class StandaloneAudioHost: ObservableObject {
    let bridge = PitchEngineBridge()
    private let engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?

    @Published var isPlaying: Bool = false
    @Published var bpm: Double = 120.0
    @Published var importingMainAudio: Bool = false
    @Published var importingGhostAudio: Bool = false
    @Published var exportingWav: Bool = false
    var exportedWavData: Data = Data()
    var currentSample: Int64 = 0
    private var micEnabled: Bool = false

    init() {
        let sr = 48000.0
        bridge.allocate(withSampleRate: sr, maxSeconds: 30.0, maxFrames: 4096)
        setupEngine(sampleRate: sr)
    }

    private func setupEngine(sampleRate: Double) {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let node = AVAudioSourceNode { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let ptr = abl[0].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            var outArr: [UnsafeMutablePointer<Float>] = [ptr]
            outArr.withUnsafeMutableBufferPointer { buf in
                self.bridge.processStereoOrMonoInput(
                    nil,
                    inChannels: 0,
                    outputs: buf.baseAddress!,
                    outChannels: 1,
                    frameCount: Int32(frameCount),
                    hostSamplePos: self.currentSample,
                    isPlaying: self.isPlaying
                )
            }
            if self.isPlaying {
                self.currentSample += Int64(frameCount)
                if self.currentSample > self.bridge.capturedSampleCount() {
                    self.currentSample = 0
                }
            }
            return noErr
        }
        sourceNode = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        try? engine.start()
    }

    func togglePlay() {
        isPlaying.toggle()
    }

    func toggleMic(_ active: Bool) {
        micEnabled = active
        let session = AVAudioSession.sharedInstance()
        if active {
            try? session.setCategory(.playAndRecord, options: [.defaultToSpeaker])
            try? session.setActive(true)
            let input = engine.inputNode
            let fmt = input.outputFormat(forBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: fmt) { [weak self] buffer, _ in
                guard let self = self, self.bridge.isCapturing(), let ch = buffer.floatChannelData?[0] else { return }
                var inPtr: UnsafePointer<Float>? = UnsafePointer(ch)
                var dummyOut = [Float](repeating: 0, count: Int(buffer.frameLength))
                dummyOut.withUnsafeMutableBufferPointer { dBuf in
                    var outPtr: UnsafeMutablePointer<Float> = dBuf.baseAddress!
                    withUnsafeMutablePointer(to: &inPtr) { iP in
                        withUnsafeMutablePointer(to: &outPtr) { oP in
                            self.bridge.processStereoOrMonoInput(iP, inChannels: 1, outputs: oP, outChannels: 1, frameCount: Int32(buffer.frameLength), hostSamplePos: self.currentSample, isPlaying: true)
                        }
                    }
                }
            }
        } else {
            engine.inputNode.removeTap(onBus: 0)
        }
    }

    func loadAudioFile(url: URL, isGhost: Bool) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let file = try? AVAudioFile(forReading: url) else { return }
        let targetFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: targetFormat) else { return }

        let maxFrames = AVAudioFrameCount(min(file.length, 48000 * 30))
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: maxFrames) else { return }

        var error: NSError?
        converter.convert(to: outBuf, error: &error) { inNumPackets, outStatus in
            guard let inBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: inNumPackets) else {
                outStatus.pointee = .noDataNow
                return nil
            }
            do {
                try file.read(into: inBuf)
                outStatus.pointee = inBuf.frameLength == 0 ? .endOfStream : .haveData
                return inBuf
            } catch {
                outStatus.pointee = .endOfStream
                return nil
            }
        }

        if let data = outBuf.floatChannelData?[0], outBuf.frameLength > 0 {
            if isGhost {
                let tempBridge = PitchEngineBridge()
                tempBridge.allocate(withSampleRate: 48000, maxSeconds: 30.0, maxFrames: 4096)
                tempBridge.loadMonoFloatSamples(data, count: Int64(outBuf.frameLength), sampleRate: 48000)
                var pts: [NSNumber] = []
                for b in tempBridge.getAllBlobs() { pts.append(contentsOf: b.f0Points) }
                bridge.setGhostTrackContour(pts, hopSamples: 256)
            } else {
                bridge.loadMonoFloatSamples(data, count: Int64(outBuf.frameLength), sampleRate: 48000)
            }
        }
    }

    func prepareWavExport() {
        exportedWavData = bridge.exportProcessedWavData()
        exportingWav = true
    }
}

struct WavFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.wav] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
