import CoreAudioKit
import SwiftUI
import AudioToolbox
import AVFoundation

public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    var audioUnit: PitchEditorAudioUnit?
    private var hostingController: UIHostingController<PitchEditorView>?

    public override func viewDidLoad() {
        super.viewDidLoad()
        preferredContentSize = CGSize(width: 900, height: 520)
        if let au = audioUnit {
            embedUI(for: au)
        }
    }

    public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let au = try PitchEditorAudioUnit(componentDescription: componentDescription, options: [])
        self.audioUnit = au
        DispatchQueue.main.async { [weak self] in
            if self?.isViewLoaded == true {
                self?.embedUI(for: au)
            }
        }
        return au
    }

    private func embedUI(for au: PitchEditorAudioUnit) {
        if hostingController != nil { return }
        let rootView = PitchEditorView(
            bridge: au.bridge,
            isStandalone: false,
            hostBpmProvider: { [weak au] in au?.currentHostBpm ?? 120.0 },
            hostSampleProvider: { [weak au] in au?.lastHostSamplePos ?? 0 },
            isPlayingProvider: { [weak au] in au?.lastHostIsPlaying ?? false },
            onMicToggle: nil,
            onImportAudio: nil,
            onImportGhost: nil,
            onExportWav: nil
        )
        let host = UIHostingController(rootView: rootView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        host.didMove(toParent: self)
        hostingController = host
    }
}

public class PitchEditorAudioUnit: AUAudioUnit {
    let bridge = PitchEngineBridge()
    private var inputBus: AUAudioUnitBus
    private var outputBus: AUAudioUnitBus
    private var _inputBusses: AUAudioUnitBusArray!
    private var _outputBusses: AUAudioUnitBusArray!

    var currentHostBpm: Double = 120.0
    var lastHostSamplePos: Int64 = 0
    var lastHostIsPlaying: Bool = false

    public override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        let defaultFormat = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        inputBus = try AUAudioUnitBus(format: defaultFormat)
        outputBus = try AUAudioUnitBus(format: defaultFormat)
        try super.init(componentDescription: componentDescription, options: options)
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
    }

    public override var inputBusses: AUAudioUnitBusArray { _inputBusses }
    public override var outputBusses: AUAudioUnitBusArray { _outputBusses }

    public override var channelCapabilities: [NSNumber]? {
        return [NSNumber(value: 1), NSNumber(value: 1), NSNumber(value: 2), NSNumber(value: 2)]
    }

    public override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let sr = outputBus.format.sampleRate > 8000 ? outputBus.format.sampleRate : 48000.0
        let maxFrames = Int32(max(maximumFramesToRender, 4096))
        bridge.allocate(withSampleRate: sr, maxSeconds: 30.0, maxFrames: maxFrames)
    }

    public override func deallocateRenderResources() {
        bridge.deallocateResources()
        super.deallocateRenderResources()
    }

    public override var fullState: [String: Any]? {
        get {
            var state = super.fullState ?? [:]
            state["pitchEditorPayload"] = bridge.serializeStateData()
            return state
        }
        set {
            super.fullState = newValue
            if let data = newValue?["pitchEditorPayload"] as? Data {
                bridge.restoreStateData(data)
            }
        }
    }

    public override var internalRenderBlock: AUInternalRenderBlock {
        let engineBridge = self.bridge
        let transportBlock = self.transportStateBlock
        let musicalContext = self.musicalContextBlock

        return { [weak self] actionFlags, timestamp, frameCount, outputBusNumber, outputData, realtimeEventListHead, pullInputBlock in
            var transportFlags = AUHostTransportStateFlags(rawValue: 0)
            var currentSamplePos: Double = 0
            if let tBlock = transportBlock {
                tBlock(&transportFlags, &currentSamplePos, nil, nil)
            }
            let isPlaying = transportFlags.contains(.moving)
            let samplePosInt = Int64(currentSamplePos)

            var tempo: Double = 120.0
            if let mBlock = musicalContext {
                mBlock(&tempo, nil, nil, nil, nil, nil)
            }

            self?.lastHostSamplePos = samplePosInt
            self?.lastHostIsPlaying = isPlaying
            if tempo > 10 { self?.currentHostBpm = tempo }

            if let pullInput = pullInputBlock {
                var pullFlags = AudioUnitRenderActionFlags(rawValue: 0)
                let status = pullInput(&pullFlags, timestamp, frameCount, 0, outputData)
                if status != noErr { return status }
            }

            let abl = UnsafeMutableAudioBufferListPointer(outputData)
            let channelCount = Int32(abl.count)
            guard channelCount > 0 else { return noErr }

            var inPtrs: [UnsafePointer<Float>?] = Array(repeating: nil, count: Int(channelCount))
            var outPtrs: [UnsafeMutablePointer<Float>] = []

            for i in 0..<Int(channelCount) {
                if let mData = abl[i].mData {
                    let fPtr = mData.assumingMemoryBound(to: Float.self)
                    inPtrs[i] = UnsafePointer(fPtr)
                    outPtrs.append(fPtr)
                }
            }

            guard outPtrs.count == Int(channelCount) else { return noErr }

            inPtrs.withUnsafeMutableBufferPointer { inBuf in
                outPtrs.withUnsafeMutableBufferPointer { outBuf in
                    engineBridge.processStereoOrMonoInput(
                        inBuf.baseAddress,
                        inChannels: channelCount,
                        outputs: outBuf.baseAddress!,
                        outChannels: channelCount,
                        frameCount: Int32(frameCount),
                        hostSamplePos: samplePosInt,
                        isPlaying: isPlaying
                    )
                }
            }

            return noErr
        }
    }
}
