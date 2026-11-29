import SwiftUI
import UIKit

enum MelodyneTool: Int, CaseIterable, Identifiable {
    case pitch = 1
    case vibrato = 2
    case drift = 3
    case formant = 4
    case volume = 5
    case sibilance = 6
    case split = 7

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .pitch: return "Pitch"
        case .vibrato: return "Vibrato"
        case .drift: return "Drift"
        case .formant: return "Formant"
        case .volume: return "Gain"
        case .sibilance: return "De-Ess"
        case .split: return "Split"
        }
    }
    var icon: String {
        switch self {
        case .pitch: return "music.note"
        case .vibrato: return "waveform.path"
        case .drift: return "arrow.up.right"
        case .formant: return "person.wave.2"
        case .volume: return "speaker.wave.2"
        case .sibilance: return "wind"
        case .split: return "scissors"
        }
    }
}

enum PitchSnapMode: String, CaseIterable {
    case free = "Free 1¢"
    case chromatic = "Chromatic"
    case scale = "Scale"
}

public struct PitchEditorView: View {
    let bridge: PitchEngineBridge
    let isStandalone: Bool
    var hostBpmProvider: () -> Double
    var hostSampleProvider: () -> Int64
    var isPlayingProvider: () -> Bool
    var onMicToggle: ((Bool) -> Void)?
    var onImportAudio: (() -> Void)?
    var onImportGhost: (() -> Void)?
    var onExportWav: (() -> Void)?

    @State private var blobs: [NoteBlobModel] = []
    @State private var selectedIds: Set<Int> = []
    @State private var activeTool: MelodyneTool = .pitch
    @State private var snapMode: PitchSnapMode = .free
    @State private var scaleRoot: Int = 0
    @State private var scaleMask: Int = 0b101010110101

    @State private var isCapturing: Bool = false
    @State private var isMicActive: Bool = false
    @State private var isBypassed: Bool = false
    @State private var algorithm: DetectionAlgorithm = .melodic

    @State private var pixelsPerSecond: CGFloat = 140.0
    @State private var rowHeight: CGFloat = 18.0
    @State private var scrollOffset: CGPoint = CGPoint(x: 0, y: 36 * 18)
    @State private var playheadSample: Int64 = 0

    @State private var loopEnabled: Bool = false
    @State private var loopStartSample: Int64 = 0
    @State private var loopEndSample: Int64 = 48000 * 4

    @State private var showTunePopover: Bool = false
    @State private var macroCenterPct: Float = 80.0
    @State private var macroDriftPct: Float = 50.0
    @State private var macroQuantizePct: Float = 0.0
    @State private var macroGridDiv: Float = 16.0

    @State private var editingFieldTitle: String? = nil
    @State private var editingFieldText: String = ""

    @State private var draggingBlobId: Int? = nil
    @State private var dragEdgeMode: Int = 0
    @State private var dragStartValue: Float = 0
    @State private var dragStartSample: Int64 = 0
    @State private var dragEndSample: Int64 = 0
    @State private var marqueeStart: CGPoint? = nil
    @State private var marqueeCurrent: CGPoint? = nil
    @State private var optionKeyHeld: Bool = false

    private let noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
    private let minMidi: Int = 36
    private let maxMidi: Int = 84

    public init(bridge: PitchEngineBridge,
                isStandalone: Bool,
                hostBpmProvider: @escaping () -> Double,
                hostSampleProvider: @escaping () -> Int64,
                isPlayingProvider: @escaping () -> Bool,
                onMicToggle: ((Bool) -> Void)? = nil,
                onImportAudio: (() -> Void)? = nil,
                onImportGhost: (() -> Void)? = nil,
                onExportWav: (() -> Void)? = nil) {
        self.bridge = bridge
        self.isStandalone = isStandalone
        self.hostBpmProvider = hostBpmProvider
        self.hostSampleProvider = hostSampleProvider
        self.isPlayingProvider = isPlayingProvider
        self.onMicToggle = onMicToggle
        self.onImportAudio = onImportAudio
        self.onImportGhost = onImportGhost
        self.onExportWav = onExportWav
    }

    public var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Divider().background(Color.white.opacity(0.15))
            ZStack(alignment: .topLeading) {
                pianoRollCanvas
                PointerScrollOverlay(
                    onScroll: { dx, dy, isZoom in
                        if isZoom {
                            pixelsPerSecond = max(40, min(600, pixelsPerSecond * (1.0 + dy * 0.005)))
                        } else {
                            scrollOffset.x = max(0, scrollOffset.x - dx)
                            let maxY = CGFloat(maxMidi - minMidi) * rowHeight
                            scrollOffset.y = max(0, min(maxY, scrollOffset.y - dy))
                        }
                    },
                    onModifierChanged: { opt in
                        optionKeyHeld = opt
                    }
                )
            }
            Divider().background(Color.white.opacity(0.15))
            bottomToolDock
        }
        .background(Color(red: 0.086, green: 0.090, blue: 0.102))
        .foregroundColor(.white)
        .onAppear { reloadBlobs() }
        .onReceive(Timer.publish(every: 1.0 / 60.0, on: .main, in: .common).autoconnect()) { _ in
            if isPlayingProvider() || isCapturing {
                let origin = bridge.captureOriginHostSample()
                playheadSample = max(0, hostSampleProvider() - origin)
            }
        }
        .alert(editingFieldTitle ?? "Edit Value", isPresented: Binding(
            get: { editingFieldTitle != nil },
            set: { if !$0 { editingFieldTitle = nil } }
        )) {
            TextField("Value", text: $editingFieldText)
            Button("Apply") { applyNumericEdit() }
            Button("Cancel", role: .cancel) { editingFieldTitle = nil }
        }
    }

    private var topControlBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button(action: toggleCapture) {
                    HStack(spacing: 5) {
                        Circle().fill(isCapturing ? Color.white : Color.red).frame(width: 8, height: 8)
                        Text(isCapturing ? "Stop" : "Capture").font(.caption.bold())
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(isCapturing ? Color.red : Color.white.opacity(0.12))
                    .cornerRadius(6)
                }

                if isStandalone {
                    Button(action: {
                        isMicActive.toggle()
                        onMicToggle?(isMicActive)
                    }) {
                        Label(isMicActive ? "Mic On" : "Mic", systemImage: isMicActive ? "mic.fill" : "mic")
                            .font(.caption.bold())
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(isMicActive ? Color.orange : Color.white.opacity(0.1))
                            .cornerRadius(6)
                    }
                    Menu("File") {
                        Button("Import Vocal (.wav/.m4a)") { onImportAudio?() }
                        Button("Load Ghost Reference") { onImportGhost?() }
                        Button("Export Tuned WAV") { onExportWav?() }
                    }
                    .font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(Color.white.opacity(0.1))
                    .cornerRadius(6)
                }

                Picker("Algo", selection: $algorithm) {
                    Text("Melodic").tag(DetectionAlgorithm.melodic)
                    Text("Bass").tag(DetectionAlgorithm.bass)
                    Text("Perc").tag(DetectionAlgorithm.percussive)
                }
                .pickerStyle(.menu)
                .onChange(of: algorithm) { _, newVal in
                    bridge.setAlgorithm(newVal)
                    if bridge.hasCapturedAudio() {
                        bridge.analyzeCapturedAudio()
                        reloadBlobs()
                    }
                }

                Picker("Snap", selection: $snapMode) {
                    ForEach(PitchSnapMode.allCases, id: \.self) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 195)

                Menu("\(noteNames[scaleRoot]) Maj") {
                    ForEach(0..<12, id: \.self) { idx in
                        Button("\(noteNames[idx]) Major") { scaleRoot = idx; scaleMask = 0b101010110101 }
                    }
                    Divider()
                    Button("Auto-Detect Key") {
                        scaleRoot = Int(bridge.detectKeyRoot())
                        scaleMask = Int(bridge.detectKeyScaleMask())
                        snapMode = .scale
                    }
                }
                .font(.caption.bold())
                .padding(.horizontal, 8).padding(.vertical, 6)
                .background(Color.white.opacity(0.1))
                .cornerRadius(6)

                Button(action: { showTunePopover.toggle() }) {
                    Label("Tune", systemImage: "slider.horizontal.3")
                        .font(.caption.bold())
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(Color.orange.opacity(0.85))
                        .foregroundColor(.black)
                        .cornerRadius(6)
                }
                .popover(isPresented: $showTunePopover) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Melodyne Tune & Time Macro").font(.headline)
