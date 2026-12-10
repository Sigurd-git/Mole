import AppKit
import ApplicationServices
import CoreAudio
import CoreMediaIO
import IOKit.pwr_mgt

enum MenuSensorState {
    case active, idle, unknown

    var text: String {
        switch self {
        case .active: localized("In use", "使用中")
        case .idle: localized("Idle", "未在使用")
        case .unknown: localized("Unavailable", "未读取")
        }
    }
}

struct MenuPrivacy {
    var camera: MenuSensorState = .unknown
    var microphone: MenuSensorState = .unknown

    static func sample() -> Self {
        Self(camera: cameraState(), microphone: microphoneState())
    }

    private static func cameraState() -> MenuSensorState {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = CMIOObjectPropertyAddress(
            mSelector: UInt32(kCMIOHardwarePropertyDevices), mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
            mElement: UInt32(kCMIOObjectPropertyElementMain)
        )
        var bytes: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == 0,
              validObjectList(bytes) else { return .unknown }
        var devices = [CMIOObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        let read = devices.withUnsafeMutableBufferPointer {
            CMIOObjectGetPropertyData(system, &address, 0, nil, bytes, &used, $0.baseAddress!)
        }
        guard read == 0, validObjectList(used), used <= bytes else { return .unknown }
        address.mSelector = UInt32(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var readable = true
        for device in devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size) {
            var running: UInt32 = 0
            var size: UInt32 = 0
            if CMIOObjectGetPropertyData(device, &address, 0, nil, 4, &size, &running) != 0 || size != 4 {
                readable = false
            } else if running > 0 {
                return .active
            }
        }
        return readable ? .idle : .unknown
    }

    private static func microphoneState() -> MenuSensorState {
        // The older per-device property can report speaker playback as input activity on duplex devices.
        guard #available(macOS 14.2, *) else { return .unknown }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &bytes) == 0 else { return .unknown }
        if bytes == 0 { return .idle }
        guard validObjectList(bytes) else { return .unknown }
        let capacity = bytes
        var processes = [AudioObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<AudioObjectID>.size)
        let result = processes.withUnsafeMutableBufferPointer {
            AudioObjectGetPropertyData(system, &address, 0, nil, &bytes, $0.baseAddress!)
        }
        guard result == 0, bytes <= capacity, validObjectList(bytes) else { return .unknown }
        address.mSelector = kAudioProcessPropertyIsRunningInput
        var readable = true
        for process in processes.prefix(Int(bytes) / MemoryLayout<AudioObjectID>.size) {
            var running: UInt32 = 0
            var size: UInt32 = 4
            if AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) != 0 || size != 4 {
                readable = false
            } else if running > 0 {
                return .active
            }
        }
        return readable ? .idle : .unknown
    }

    private static func validObjectList(_ bytes: UInt32) -> Bool {
        bytes > 0 && bytes <= 64 * 1024 && bytes.isMultiple(of: 4)
    }
}

@MainActor
final class MenuKeepAwake {
    private var assertion: IOPMAssertionID = 0
    private var timer: DispatchWorkItem?

    func start(minutes: Int, expired: @escaping () -> Void) -> Bool {
        guard [30, 60, 120].contains(minutes) else { return false }
        let seconds = TimeInterval(minutes * 60)
        var replacement: IOPMAssertionID = 0
        guard IOPMAssertionCreateWithDescription(
            "PreventUserIdleDisplaySleep" as CFString, "Burrow — Keep Display Awake" as CFString,
            nil, nil, nil, seconds, "TimeoutActionRelease" as CFString, &replacement
        ) == kIOReturnSuccess else { return false }
        stop()
        assertion = replacement
        let timer = DispatchWorkItem { [weak self] in
            self?.stop()
            expired()
        }
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: timer)
        return true
    }

    func stop() {
        timer?.cancel()
        timer = nil
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
    }
}

@MainActor
final class MenuScreenCleaning {
    enum StartResult { case started, needsAccessibility, unavailable }

    private static let duration: TimeInterval = 120
    private static let escapeKey: Int64 = 53
    private static let blockedTypes: [CGEventType] = [
        .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel
    ]
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var panels: [NSPanel] = []
    private var watchdog: DispatchWorkItem?
    private var deadline = DispatchTime.now()
    private var sleepObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    func start() -> StartResult {
        guard tap == nil, !NSScreen.screens.isEmpty else { return .unavailable }
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(prompt) else { return .needsAccessibility }
        let mask = Self.blockedTypes.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                return MainActor.assumeIsolated {
                    Unmanaged<MenuScreenCleaning>.fromOpaque(context).takeUnretainedValue().handle(type, event)
                }
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return .unavailable }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return .unavailable
        }
        self.tap = tap
        self.source = source
        deadline = .now() + Self.duration
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            stop()
            return .unavailable
        }

        for screen in NSScreen.screens {
            let panel = NSPanel(
                contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.setFrame(screen.frame, display: false)
            panel.level = .screenSaver
            panel.backgroundColor = .black
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let label = NSTextField(wrappingLabelWithString: localized(
                "Screen cleaning\nPress Esc to exit · Ends automatically after two minutes",
                "清洁屏幕\n按 Esc 退出 · 2 分钟后自动结束"
            ))
            label.alignment = .center
            label.textColor = NSColor(white: 0.88, alpha: 1)
            label.font = .systemFont(ofSize: 19, weight: .medium)
            if let content = panel.contentView {
                label.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(label)
                NSLayoutConstraint.activate([
                    label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                    label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
                    label.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.85)
                ])
            }
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        let watchdog = DispatchWorkItem { [weak self] in self?.stop() }
        self.watchdog = watchdog
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: watchdog)
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.stop() } }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.stop() } }
        return .started
    }

    func stop() {
        // Release the system input filter first, even if a window is slow to close.
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        watchdog?.cancel()
        watchdog = nil
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput || DispatchTime.now() >= deadline {
            stop()
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown, event.getIntegerValueField(.keyboardEventKeycode) == Self.escapeKey {
            stop()
            return nil
        }
        return nil
    }
}
