import AVFoundation
import CoreAudio
import os

private let log = Logger(subsystem: "io.github.vadlogan.recorder", category: "others-tap")

/// A meeting's Others through a Core Audio process tap (B-044). ScreenCaptureKit's content filter only holds apps it
/// lists, which leaves out window-less helpers (Chrome plays a YouTube web app or a tab through `com.google.Chrome.helper`),
/// so their sound reached only the mic. One app: a stereo mixdown of the app's processes and helpers (`OthersSource.isPart`);
/// all apps: every process but Recorder's. Helpers start and stop during a call (Chrome starts its audio helper on play):
/// on every change of Core Audio's process list the tap is rebuilt if its processes changed (changing a live tap's
/// description fails with a permission error), and the writer fills the short gap with silence (B-033).
final class OthersTap: @unchecked Sendable {
    struct Process: Equatable {
        var id: AudioObjectID
        var bundleID: String?
        var pid: pid_t
        var playing = false
    }

    enum Selection: Equatable {
        /// A mixdown of these processes (one app).
        case only([AudioObjectID])
        /// Every process but these (all apps: Recorder's).
        case allBut([AudioObjectID])
    }

    /// Pure, for the tests. `app` nil: all apps. Recorder (`own`, its helpers, `ownPID`) is never tapped.
    static func selection(_ list: [Process], app: String?, own: String?, ownPID: pid_t) -> Selection {
        let isOwn = { (p: Process) in p.pid == ownPID || (own.flatMap { own in p.bundleID.map { OthersSource.isPart($0, of: own, own: nil) } } ?? false) }
        guard let app else { return .allBut(list.filter(isOwn).map(\.id).sorted()) }
        return .only(list.filter { !isOwn($0) && ($0.bundleID.map { OthersSource.isPart($0, of: app, own: own) } ?? false) }.map(\.id).sorted())
    }

    /// Core Audio's audio processes (`kAudioHardwarePropertyProcessObjectList`), nil when the list can't be read.
    static func processes() -> [Process]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = processList, size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).map { id in
            var bundle: Unmanaged<CFString>?
            let bundleID = get(id, kAudioProcessPropertyBundleID, &bundle) ? bundle?.takeRetainedValue() as String? : nil
            var pid: pid_t = -1, running: UInt32 = 0
            _ = get(id, kAudioProcessPropertyPID, &pid)
            _ = get(id, kAudioProcessPropertyIsRunningOutput, &running)
            return Process(id: id, bundleID: bundleID?.isEmpty == false ? bundleID : nil, pid: pid, playing: running != 0)
        }
    }

    /// The user turned audio capture off for Recorder in System Settings. TCC's own preflight (private, as no public call
    /// answers it); false when it can't be asked. Denied, the tap records silence.
    static func accessDenied() -> Bool {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let preflight = dlsym(tcc, "TCCAccessPreflight") else { return false }
        typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
        return unsafeBitCast(preflight, to: Preflight.self)("kTCCServiceAudioCapture" as CFString, nil) == 1
    }

    private let app: String?
    private let own = Bundle.main.bundleIdentifier
    /// Where each buffer goes, on `bufferQueue`.
    private let onBuffer: (CMSampleBuffer) -> Void
    private let bufferQueue: DispatchQueue
    /// Building, rebuilding and stopping.
    private let queue = DispatchQueue(label: "io.github.vadlogan.recorder.others-tap")
    private var current: Selection?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var listener: AudioObjectPropertyListenerBlock?
    private static let processList = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    /// `app` nil: all apps.
    init(app: String?, bufferQueue: DispatchQueue, onBuffer: @escaping (CMSampleBuffer) -> Void) {
        self.app = app
        self.bufferQueue = bufferQueue
        self.onBuffer = onBuffer
    }

    func start() throws {
        try queue.sync {
            guard let list = Self.processes() else { throw CaptureError.systemAudio("Couldn't read the list of apps playing sound.") }
            try build(Self.selection(list, app: app, own: own, ownPID: getpid()))
        }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }
        self.listener = listener
        var address = Self.processList
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener)
    }

    func stop() {
        var address = Self.processList
        if let listener { AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, queue, listener) }
        listener = nil
        queue.sync { teardown() }
    }

    /// On `queue`: the process list changed.
    private func refresh() {
        guard listener != nil, let list = Self.processes() else { return }
        let selection = Self.selection(list, app: app, own: own, ownPID: getpid())
        guard selection != current else { return }
        teardown()
        do { try build(selection) } catch { log.error("Rebuilding the Others tap: \(error.localizedDescription, privacy: .public)") }
    }

    /// On `queue`. The tap goes into a private aggregate device clocked by the default output device; its IOProc copies
    /// each buffer, timed on the host clock as ScreenCaptureKit's buffers are, and hands it to `onBuffer`.
    // ponytail: the device's clock stays the output device of Start; switching outputs mid-call (AirPods) may stop the
    // buffers until the next rebuild. Rebuild on kAudioHardwarePropertyDefaultOutputDevice too if that bites.
    private func build(_ selection: Selection) throws {
        let description = switch selection {
        case .only(let ids): CATapDescription(stereoMixdownOfProcesses: ids)
        case .allBut(let ids): CATapDescription(stereoGlobalTapButExcludeProcesses: ids)
        }
        description.name = "Recorder Others"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tapID), "create the tap")
        current = selection
        var outputID = AudioObjectID(kAudioObjectUnknown)
        var outputUID: Unmanaged<CFString>?
        guard Self.get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultSystemOutputDevice, &outputID),
              Self.get(outputID, kAudioDevicePropertyDeviceUID, &outputUID), let output = outputUID?.takeRetainedValue() as String? else {
            throw CaptureError.systemAudio("No sound output device.")
        }
        let device: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Recorder Others",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        try check(AudioHardwareCreateAggregateDevice(device as CFDictionary, &deviceID), "create the audio device")
        var asbd = AudioStreamBasicDescription()
        guard Self.get(tapID, kAudioTapPropertyFormat, &asbd), let format = AVAudioFormat(streamDescription: &asbd) else {
            throw CaptureError.systemAudio("Couldn't read the app sound's format.")
        }
        let bytesPerFrame = asbd.mBytesPerFrame
        // The IOProc runs on Core Audio's thread; the buffer is a fresh copy and `onBuffer` only runs on `bufferQueue`.
        nonisolated(unsafe) let onBuffer = onBuffer
        let bufferQueue = bufferQueue
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, input, time, _, _ in
            guard time.pointee.mFlags.contains(.hostTimeValid), bytesPerFrame > 0, let buffer = Self.sampleBuffer(
                input, frames: input.pointee.mBuffers.mDataByteSize / bytesPerFrame, format: format,
                at: CMClockMakeHostTimeFromSystemUnits(time.pointee.mHostTime)) else { return }
            nonisolated(unsafe) let sendable = buffer
            bufferQueue.async { onBuffer(sendable) }
        }, "listen to the audio device")
        try check(AudioDeviceStart(deviceID, procID), "start the audio device")
    }

    private func teardown() {
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        procID = nil
        if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        current = nil
    }

    /// A copy of `list` (it lives only during the IOProc).
    private static func sampleBuffer(_ list: UnsafePointer<AudioBufferList>, frames: UInt32, format: AVAudioFormat, at time: CMTime) -> CMSampleBuffer? {
        var buffer: CMSampleBuffer?
        guard frames > 0, CMAudioSampleBufferCreateWithPacketDescriptions(
                allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                formatDescription: format.formatDescription, sampleCount: CMItemCount(frames),
                presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &buffer) == noErr, let buffer,
              CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                             flags: 0, bufferList: list) == noErr else { return nil }
        return buffer
    }

    private func check(_ status: OSStatus, _ what: String) throws {
        guard status != noErr else { return }
        teardown()
        throw CaptureError.systemAudio("Couldn't \(what) for the app sound (\(status)).")
    }

    private static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return withUnsafeMutableBytes(of: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) } == noErr
    }
}
