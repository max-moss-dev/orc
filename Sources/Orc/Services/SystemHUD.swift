import AppKit
import AudioToolbox
import Carbon
import CoreAudio
import IOKit.ps

/// A system change shown briefly in the island, like the volume or brightness overlay: an icon, a level bar or a short text.
struct IslandHUD: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case volume, brightness, keyboard, battery
        var id: String { rawValue }
        var title: String {
            switch self {
            case .volume: "Volume"
            case .brightness: "Brightness"
            case .keyboard: "Keyboard"
            case .battery: "Power"
            }
        }
        var icon: String {
            switch self {
            case .volume: "speaker.wave.2.fill"
            case .brightness: "sun.max.fill"
            case .keyboard: "globe"
            case .battery: "bolt.fill"
            }
        }
    }

    var kind: Kind
    var icon: String
    /// Left of the camera, beside the symbol.
    var label: String
    /// 0...1, drawn as a bar; nil shows `text` only.
    var level: Double?
    var text: String
}

/// Watches the system for changes worth a glance in the island: output volume and mute (Core Audio), built-in display
/// brightness (DisplayServices, polled), the keyboard input source, and the power source (plugged in or on battery).
/// Each kind can be turned off in Settings in the island → System. The macOS overlays still show; the island adds its own.
@MainActor
final class SystemHUD {
    static let shared = SystemHUD()

    private var outputDevice = AudioObjectID(kAudioObjectUnknown)
    private var lastVolume: (Double, Bool)?
    private var lastBrightness: Float?
    private var brightnessTimer: Timer?
    private var lastPower: Bool?
    private var powerSource: CFRunLoopSource?
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        watchVolume()
        watchKeyboard()
        watchPower()
        brightnessTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
            MainActor.assumeIsolated { SystemHUD.shared.pollBrightness() }
        }
    }

    static func enabled(_ kind: IslandHUD.Kind, in store: AppStore = .shared) -> Bool {
        !(store.settings.islandHUDOff ?? []).contains(kind.rawValue)
    }

    private func show(_ hud: IslandHUD) {
        guard Self.enabled(hud.kind) else { return }
        IslandService.shared.showHUD(hud)
    }

    // MARK: Volume

    private func watchVolume() {
        var defaultDevice = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                       mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &defaultDevice, .main) { _, _ in
            MainActor.assumeIsolated { SystemHUD.shared.attachOutputDevice() }
        }
        attachOutputDevice()
    }

    private func attachOutputDevice() {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != outputDevice else { return }
        outputDevice = device
        lastVolume = readVolume()
        // The volume macOS itself shows (the "virtual main volume" of Audio Hardware Services, which every output device
        // has, unlike a main volume control), and mute and channel volumes as a fallback.
        var virtual = AudioObjectPropertyAddress(mSelector: AudioObjectPropertySelector(kAudioHardwareServiceDeviceProperty_VirtualMainVolume),
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        if AudioHardwareServiceHasProperty(device, &virtual) {
            AudioHardwareServiceAddPropertyListener(device, &virtual, { object, _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { SystemHUD.shared.volumeChanged(object) } }
                return noErr
            }, nil)
        }
        for selector in [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            for element: UInt32 in [kAudioObjectPropertyElementMain, 1, 2] {
                var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
                guard AudioObjectHasProperty(device, &property) else { continue }
                AudioObjectAddPropertyListenerBlock(device, &property, .main) { _, _ in
                    MainActor.assumeIsolated { SystemHUD.shared.volumeChanged(device) }
                }
            }
        }
    }

    private func volumeChanged(_ device: AudioObjectID) {
        guard device == outputDevice, let now = readVolume() else { return }
        // Two channels report the same change one after the other; show it once.
        if let last = lastVolume, abs(last.0 - now.0) < 0.001, last.1 == now.1 { return }
        lastVolume = now
        let (level, muted) = now
        let icon = muted || level < 0.01 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        show(IslandHUD(kind: .volume, icon: icon, label: muted ? "Muted" : "Volume", level: muted ? nil : level, text: muted ? "Muted" : "\(Int((level * 100).rounded()))%"))
    }

    private func readVolume() -> (Double, Bool)? {
        func scalar(_ selector: AudioObjectPropertySelector, _ element: UInt32) -> Float32? {
            var property = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
            guard AudioObjectHasProperty(outputDevice, &property) else { return nil }
            if selector == kAudioDevicePropertyMute {
                var value: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                return AudioObjectGetPropertyData(outputDevice, &property, 0, nil, &size, &value) == noErr ? Float32(value) : nil
            }
            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(outputDevice, &property, 0, nil, &size, &value) == noErr ? value : nil
        }
        var virtual = AudioObjectPropertyAddress(mSelector: AudioObjectPropertySelector(kAudioHardwareServiceDeviceProperty_VirtualMainVolume),
                                                 mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var virtualValue: Float32 = 0
        var virtualSize = UInt32(MemoryLayout<Float32>.size)
        let hasVirtual = AudioHardwareServiceHasProperty(outputDevice, &virtual)
            && AudioHardwareServiceGetPropertyData(outputDevice, &virtual, 0, nil, &virtualSize, &virtualValue) == noErr
        let volume = (hasVirtual ? virtualValue : nil) ?? scalar(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain)
            ?? [scalar(kAudioDevicePropertyVolumeScalar, 1), scalar(kAudioDevicePropertyVolumeScalar, 2)].compactMap { $0 }.max()
        guard let volume else { return nil }
        let muted = (scalar(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain) ?? scalar(kAudioDevicePropertyMute, 1) ?? 0) > 0
        return (Double(volume), muted)
    }

    // MARK: Brightness

    /// DisplayServices is private, so it is looked up at run time; without it brightness is simply not shown.
    private typealias GetBrightness = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private lazy var getBrightness: GetBrightness? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let symbol = dlsym(handle, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(symbol, to: GetBrightness.self)
    }()

    private func pollBrightness() {
        guard Self.enabled(.brightness), let getBrightness else { return }
        var value: Float = 0
        guard getBrightness(CGMainDisplayID(), &value) == 0 else { return }
        defer { lastBrightness = value }
        guard let last = lastBrightness, abs(last - value) > 0.004 else { return }
        show(IslandHUD(kind: .brightness, icon: value < 0.34 ? "sun.min.fill" : "sun.max.fill", label: "Display", level: Double(value),
                       text: "\(Int((value * 100).rounded()))%"))
    }

    // MARK: Keyboard

    private func watchKeyboard() {
        DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                                            object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { SystemHUD.shared.keyboardChanged() }
        }
    }

    private func keyboardChanged() {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
        func property(_ key: CFString) -> AnyObject? {
            TISGetInputSourceProperty(source, key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
        }
        let name = property(kTISPropertyLocalizedName) as? String ?? "Keyboard"
        let language = (property(kTISPropertyInputSourceLanguages) as? [String])?.first.map { String($0.prefix(2)).uppercased() }
        show(IslandHUD(kind: .keyboard, icon: "globe", label: name, level: nil, text: language ?? ""))
    }

    // MARK: Power

    private func watchPower() {
        lastPower = Self.onAC()
        let source = IOPSNotificationCreateRunLoopSource({ _ in
            MainActor.assumeIsolated { SystemHUD.shared.powerChanged() }
        }, nil)?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
    }

    private func powerChanged() {
        let ac = Self.onAC()
        guard ac != lastPower else { return }
        lastPower = ac
        let percent = Self.batteryPercent()
        show(IslandHUD(kind: .battery, icon: ac ? "bolt.fill" : "battery.75percent", label: ac ? "Charging" : "On battery",
                       level: percent, text: percent.map { "\(Int($0 * 100))%" } ?? ""))
    }

    private static func onAC() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return type == kIOPSACPowerValue
    }

    private static func batteryPercent() -> Double? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for item in list {
            guard let description = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int, let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0
            else { continue }
            return Double(current) / Double(maximum)
        }
        return nil
    }
}

