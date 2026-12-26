// LidAwake — 켜짐(☀︎)이면 뚜껑을 닫아도 Mac 이 잠들지 않는다 (pmset disablesleep + IOPM assertion).
// 뚜껑 절전 해제는 root 가 필요: /etc/sudoers.d/lidawake 에 NOPASSWD 규칙이 있으면 프롬프트 없이, 없으면 관리자 암호 창.
// 끄거나 종료하면 기본 절전으로 복원. (ponytail: 앱이 강제 종료되면 disablesleep 1 이 남는다 → `sudo pmset -a disablesleep 0`)
// 상태가 바뀌는 경로는 넷뿐: 메뉴(토글·시간 선택·연장)/재열기(더블클릭) 토글, URL, 타이머 만료, 배터리 10% 이하. 화면을 강제로 끄는 건 덮개 닫힘과 "지금 화면 끄기" 메뉴뿐.
// 메뉴 "이 시간만큼 켜기"·"시간 지정…" 은 고른 시간만큼, 그 밖에는 어떤 경로로 켜든 기본 24시간 세션이며, URL(on) 이 올 때마다 마감이 다시 24시간 뒤로 밀린다 (이미 켜진 상태의 연장은 HUD 없이 조용히).
// 시스템 절전만 막는다 — 화면 절전·화면 보호기 차단은 Notchy 의 "깨어있게" 가 맡는다. 덮개가 닫히면 화면을 끈다(패널이 닫힌 채 켜져 있지 않게).
// 덮개 변화는 IOPMrootDomain 의 IOKit 관심 알림으로 받는다 — 폴링 없음.
// URL: lidawake://on?minutes=N → N분 뒤 자동 꺼짐 (minutes 없음·0 이하·숫자 아님·inf → 기본 1440분, 최대 43200분), lidawake://off → 즉시 끔, lidawake://toggle → 메뉴의 "켜기/끄기" 와 같은 토글 (앱이 꺼져 있으면 실행하며 켠다).
// 마감은 UserDefaults "deadline"(epoch 초) 로 노출: `defaults read local.roamer.LidAwake deadline`
// 마감 10분 전에 "1시간 연장" 버튼이 있는 안내를 띄운다 (10분 이하 세션은 띄우지 않는다).
// 배터리에서도 켜지지만 10% 이하가 되면 꺼진다. 이미 10% 이하일 때 사용자가 켠 세션은 유지한다 — 방전으로 강제 종료되면 disablesleep 1 이 남는다 (3행의 복구 명령).
// 실행 시 disablesleep 이 1로 남아 있으면(이전 강제 종료 잔재) 0으로 되돌린다.
// 뚜껑 절전 설정이 실패하거나 실제 값과 다르면 경고 아이콘과 "덮개 절전 다시 설정" 메뉴를 보인다.
// CLI: `--check` assertion 자체 검증, `--selftest` 순수 함수 검증 (PASS/FAIL), `--idle` 마지막 입력 후 경과 초, `--lid` 덮개 상태(closed/open), `--power` 전원(ac/battery).
// 로그: ~/Library/Logs/LidAwake.log (켜짐/꺼짐/덮개 전이).
import Cocoa
import IOKit
import IOKit.pwr_mgt
import IOKit.ps

let defaults = UserDefaults.standard
let defaultMinutes: Double = 1440   // 시간을 지정하지 않았을 때의 세션 길이 (24시간)
let maxMinutes: Double = 43200   // 세션 최대 길이 (30일)
let lowBattery = 10   // 이 잔량(%) 이하면 끈다
let warnLead: Double = 600   // 마감 몇 초 전에 예고하는가
let presets: [Double] = [30, 60, 180, 480, 1440]   // "이 시간만큼 켜기" (분)
let onSymbol = "sun.max.fill", offSymbol = "moon.zzz.fill", warnSymbol = "exclamationmark.triangle.fill"
var assertionID: IOPMAssertionID = 0
var isOn: Bool { assertionID != 0 }

/// 양수가 아니거나 유한하지 않으면 기본값, 너무 길면 상한.
func clampMinutes(_ m: Double) -> Double { m.isFinite && m > 0 ? min(m, maxMinutes) : defaultMinutes }

/// "3"·"1.5"·"1,5"(시간), "1:30", "90분"·"90m", "2시간 30분"·"2h 30m" 을 분으로. 해석할 수 없거나 0 이하·상한 초과면 nil.
func parseMinutes(_ text: String) -> Double? {
    let s = text.trimmingCharacters(in: .whitespaces).lowercased()
    func num(_ x: Substring) -> Double { Double(x.replacing(",", with: ".")) ?? 0 }
    let m: Double
    if let r = s.wholeMatch(of: #/([0-9]+):([0-5][0-9])/#) { m = num(r.1) * 60 + num(r.2) }
    else if let r = s.wholeMatch(of: #/([0-9]+)\s*(?:분|m)/#) { m = num(r.1) }
    else if let r = s.wholeMatch(of: #/([0-9]+)\s*(?:시간|h)\s*([0-9]+)\s*(?:분|m)/#) { m = num(r.1) * 60 + num(r.2) }
    else if let r = s.wholeMatch(of: #/([0-9]+(?:[.,][0-9]+)?)\s*(?:시간|h)?/#) { m = num(r.1) * 60 }
    else { return nil }
    return m > 0 && m <= maxMinutes ? m : nil
}

/// 분 단위로 올림한 길이. 예: "3시간", "1시간 30분", "45분".
func durationText(seconds: Double) -> String {
    let m = max(1, Int((seconds / 60).rounded(.up)))
    return [m >= 60 ? "\(m / 60)시간" : nil, m % 60 > 0 ? "\(m % 60)분" : nil].compactMap { $0 }.joined(separator: " ")
}

func remainingText(seconds: Double) -> String { durationText(seconds: seconds) + " 남음" }

/// 끝나는 시각. 예: "18:04까지", "내일 12:17까지", "12월 28일 12:17까지".
func endText(_ d: Date, now: Date = Date()) -> String {
    let c = Calendar.current, f = DateFormatter()
    f.locale = Locale(identifier: "ko_KR")
    switch c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: d)).day ?? 0 {
    case 0: f.dateFormat = "HH:mm까지"
    case 1: f.dateFormat = "내일 HH:mm까지"
    default: f.dateFormat = "M월 d일 HH:mm까지"
    }
    return f.string(from: d)
}

/// 배터리 때문에 꺼야 하는가. forced 는 이미 잔량이 낮을 때 사용자가 켠 세션.
func shouldStopForBattery(percent: Int?, onBattery: Bool, forced: Bool) -> Bool {
    guard let percent else { return false }
    return onBattery && !forced && percent <= lowBattery
}

func rootDomainFlag(_ key: String) -> Bool {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard svc != 0 else { return false }
    defer { IOObjectRelease(svc) }
    return (IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool) ?? false
}

/// 덮개가 닫혀 있는가.
func lidClosed() -> Bool { rootDomainFlag("AppleClamshellState") }

/// `pmset disablesleep` 의 실제 값.
func sleepDisabled() -> Bool { rootDomainFlag("SleepDisabled") }

/// 배터리로 구동 중인가.
func onBattery() -> Bool {
    let snap = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let type = IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() as String? ?? ""
    return type != kIOPMACPowerKey
}

/// 내장 배터리 잔량(%). 배터리가 없으면 nil.
func batteryPercent() -> Int? {
    let snap = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for ps in IOPSCopyPowerSourcesList(snap).takeRetainedValue() as [CFTypeRef] {
        guard let d = IOPSGetPowerSourceDescription(snap, ps)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let now = d[kIOPSCurrentCapacityKey] as? Int, let full = d[kIOPSMaxCapacityKey] as? Int, full > 0 else { continue }
        return now * 100 / full
    }
    return nil
}

/// IOPMrootDomain 알림을 구독한다. 어떤 메시지든 오면 onChange 를 호출하고, 실제 변화 여부는 호출부가 lidClosed() 로 판정한다
/// (메시지 타입 상수를 안 쓰므로 OS 버전과 무관). 메시지는 덮개·전원 이벤트 때만 드물게 온다.
final class LidWatcher {
    let onChange: () -> Void
    var notifier: io_object_t = 0
    init(_ onChange: @escaping () -> Void) {
        self.onChange = onChange
        let port = IONotificationPortCreate(kIOMainPortDefault)
        IONotificationPortSetDispatchQueue(port, .main)
        let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        IOServiceAddInterestNotification(port, svc, kIOGeneralInterest, { refcon, _, _, _ in
            Unmanaged<LidWatcher>.fromOpaque(refcon!).takeUnretainedValue().onChange()
        }, Unmanaged.passUnretained(self).toOpaque(), &notifier)
    }
}

/// 시스템 절전 assertion 을 생성하거나 해제한다.
func setOn(_ on: Bool) {
    if isOn { IOPMAssertionRelease(assertionID); assertionID = 0 }
    guard on else { return }
    IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                "LidAwake: keep awake for remote session" as CFString, &assertionID)
}

@discardableResult
func run(_ path: String, _ args: [String]) -> (status: Int32, out: String) {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
    try? p.run(); let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
    return (p.terminationStatus, out)
}

@discardableResult
func pmset(_ args: [String]) -> String { run("/usr/bin/pmset", args).out }

/// ~/Library/Logs/LidAwake.log 에 한 줄 기록 (상태 전이 추적용).
func log(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/LidAwake.log")
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

/// 뚜껑을 닫아도 잠들지 않게 `pmset disablesleep` 을 토글한다 (root 필요).
/// sudoers NOPASSWD 규칙이 있으면 프롬프트 없이, 없으면 관리자 암호 창(osascript)으로 실행한다.
@discardableResult
func setLidSleepDisabled(_ disabled: Bool) -> Bool {
    let args = ["-a", "disablesleep", disabled ? "1" : "0"]
    if run("/usr/bin/sudo", ["-n", "/usr/bin/pmset"] + args).status == 0 { return true }
    let script = "do shell script \"/usr/bin/pmset \(args.joined(separator: " "))\" with administrator privileges"
    return run("/usr/bin/osascript", ["-e", script]).status == 0
}

/// 권한 명령은 100ms 넘게 걸리고 암호 창이 뜰 수도 있어 메인 스레드 밖에서 돌린다. 직렬이라 켜기·끄기 순서가 바뀌지 않는다.
let privileged = DispatchQueue(label: "pmset")

/// 마지막 키/마우스 입력 후 경과 초. 못 읽으면 nil.
func hidIdleSeconds() -> Double? {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    guard let ns = IORegistryEntryCreateCFProperty(svc, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int64 else { return nil }
    return Double(ns) / 1_000_000_000
}

/// 앱이 활성 상태가 아니어도 첫 클릭에 눌리는 버튼.
final class HUDButton: NSButton { override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } }

var hud: NSPanel?
/// 화면 가운데 잠깐 뜨는 안내. extend 면 "1시간 연장" 버튼을 붙인다.
func showHUD(_ text: String, symbol: String, seconds: Double = 1.8, extend: Bool = false) {
    hud?.orderOut(nil)
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: 22, weight: .medium)
    icon.contentTintColor = symbol == warnSymbol ? .systemOrange : .labelColor
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 18, weight: .semibold)
    let stack = NSStackView(views: [icon, label])
    if extend {
        let button = HUDButton(title: "1시간 연장", target: delegate, action: #selector(AppDelegate.extendTapped))
        button.controlSize = .large
        stack.addArrangedSubview(button)
    }
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 24, right: 28)
    let bg = NSVisualEffectView()
    bg.material = .hudWindow
    bg.state = .active
    bg.wantsLayer = true
    bg.layer?.cornerRadius = 16
    bg.addSubview(stack)
    stack.translatesAutoresizingMaskIntoConstraints = false
    NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor), stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
                                 stack.topAnchor.constraint(equalTo: bg.topAnchor), stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor)])
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: stack.fittingSize),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]   // 어느 Space·전체 화면 앱 위에서도 보이게
    panel.hidesOnDeactivate = false
    panel.worksWhenModal = true   // "시간 지정…" 입력창이 열려 있어도 버튼이 눌리게
    panel.ignoresMouseEvents = !extend
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.contentView = bg
    panel.center()
    let fade = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.2
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { $0.duration = fade; panel.animator().alphaValue = 1 }
    hud = panel
    NSAccessibility.post(element: panel, notification: .announcementRequested,
                         userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        guard hud === panel else { return }
        hud = nil
        NSAnimationContext.runAnimationGroup({ $0.duration = fade; panel.animator().alphaValue = 0 }, completionHandler: { panel.orderOut(nil) })
    }
}

/// "시간 지정…" 입력창. 입력할 때마다 끝나는 시각을 보여 주고, 해석할 수 없으면 "켜기"를 막는다.
final class DurationPrompt: NSObject, NSTextFieldDelegate {
    let alert = NSAlert()
    let field = NSTextField(string: "")
    let preview = NSTextField(labelWithString: "")

    override init() {
        super.init()
        alert.messageText = "얼마 동안 잠들지 않게 할까요?"
        alert.informativeText = "숫자만 쓰면 시간 단위입니다."
        alert.addButton(withTitle: "켜기"); alert.addButton(withTitle: "취소")
        alert.buttons[1].keyEquivalent = "\u{1b}"   // NSAlert 는 제목이 "Cancel" 일 때만 Escape 를 연결한다
        field.placeholderString = "3"
        field.setAccessibilityLabel("시간")
        field.delegate = self
        field.frame = NSRect(x: 0, y: 24, width: 260, height: 24)
        preview.frame = NSRect(x: 0, y: 0, width: 260, height: 16)
        preview.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 48))
        box.addSubview(field); box.addSubview(preview)
        alert.accessoryView = box
        alert.window.initialFirstResponder = field
        update()
    }

    func controlTextDidChange(_ n: Notification) { update() }

    func update() {
        let minutes = parseMinutes(field.stringValue), wrong = minutes == nil && !field.stringValue.isEmpty
        alert.buttons[0].isEnabled = minutes != nil
        preview.stringValue = minutes.map { "\(endText(Date().addingTimeInterval($0 * 60))) 켜 둡니다" } ?? "\(wrong ? "입력 확인:" : "예:") 3, 1.5, 1:30, 90분 (최대 720시간)"
        preview.textColor = wrong ? .systemRed : .secondaryLabelColor
    }

    func run() -> Double? {
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? parseMinutes(field.stringValue) : nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let header = NSMenuItem.sectionHeader(title: "")
    let toggle = NSMenuItem(title: "", action: #selector(toggleTapped), keyEquivalent: "")
    let custom = NSMenuItem(title: "시간 지정…", action: #selector(customTapped), keyEquivalent: "")
    let retry = NSMenuItem(title: "덮개 절전 다시 설정", action: #selector(retryTapped), keyEquivalent: "")
    let extend = NSMenuItem(title: "1시간 연장", action: #selector(extendTapped), keyEquivalent: "")
    let screenOff = NSMenuItem(title: "", action: #selector(screenOffTapped), keyEquivalent: "")
    var deadline: Date?
    var expiry: Timer?
    var warning: Timer?
    var lidFailed = false   // 뚜껑 절전 설정이 isOn 과 어긋남
    var forced = false      // 잔량이 이미 낮을 때 사용자가 켠 세션
    var pending = 0         // 아직 끝나지 않은 권한 명령 수
    var lidWasClosed = lidClosed()
    var lidWatcher: LidWatcher?

    func applicationWillFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:with:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        let presetMenu = NSMenu()
        for m in presets {
            let i = NSMenuItem(title: durationText(seconds: m * 60), action: #selector(presetTapped(_:)), keyEquivalent: "")
            i.target = self; i.tag = Int(m)
            presetMenu.addItem(i)
        }
        let preset = NSMenuItem(title: "이 시간만큼 켜기", action: nil, keyEquivalent: "")
        preset.submenu = presetMenu
        for i in [toggle, retry, custom, extend, screenOff] { i.target = self }
        for i in [header, toggle, retry, .separator(), preset, custom, extend, .separator(), screenOff, .separator()] { menu.addItem(i) }
        menu.addItem(NSMenuItem(title: "LidAwake 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        if !isOn { defaults.removeObject(forKey: "deadline") }   // 이전 실행의 잔재 (URL 로 실행돼 이미 켜졌으면 방금 쓴 마감이다)
        log("launch lidClosed=\(lidClosed()) onBattery=\(onBattery())")
        if !isOn && sleepDisabled() {   // URL 로 실행되면 handleURL 이 먼저 켜 둔다 — 그 설정은 잔재가 아니다
            syncLid("launch reset disablesleep") {}
        }
        lidWatcher = LidWatcher { [self] in lidChanged() }
        let power = IOPSNotificationCreateRunLoopSource({ _ in delegate.powerChanged() }, nil).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), power, .commonModes)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [self] _ in refresh() }   // 아이콘 설명의 "내일" 을 갱신
        refresh()   // 실행만으로는 켜지지 않는다.
    }

    /// 덮개 상태가 실제로 바뀌었을 때만 기록하고, 켜진 채 닫혔으면 화면을 끈다.
    func lidChanged() {
        let closed = lidClosed()
        guard closed != lidWasClosed else { return }
        lidWasClosed = closed
        log("lid \(closed ? "closed" : "opened") isOn=\(isOn)")
        if isOn && closed { pmset(["displaysleepnow"]) }
    }

    /// 전원 상태가 바뀔 때만 불린다 (폴링 없음).
    func powerChanged() {
        let percent = batteryPercent(), battery = onBattery()
        if !battery || (percent ?? 100) > lowBattery { forced = false }
        if isOn && shouldStopForBattery(percent: percent, onBattery: battery, forced: forced) { turnOff(reason: "배터리 \(percent ?? 0)%") }
    }

    /// 잠든 동안에는 타이머가 멈추므로 깨어날 때 마감을 다시 본다.
    @objc func didWake() { if isOn, let d = deadline, d <= Date() { turnOff(reason: "세션 만료") } }

    /// 실행 중에 Finder 에서 다시 열면(더블클릭) 토글.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        isOn ? turnOff() : turnOn(minutes: defaultMinutes)
        return false
    }

    func menuWillOpen(_ menu: NSMenu) {
        if pending == 0 { lidFailed = sleepDisabled() != isOn }
        refresh()
    }

    @objc func handleURL(_ event: NSAppleEventDescriptor, with reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URLComponents(string: s) else { return }
        switch url.host {
        case "off": turnOff()
        case "toggle": isOn ? turnOff() : turnOn(minutes: defaultMinutes)
        case "on":
            let m = url.queryItems?.first { $0.name == "minutes" }?.value.flatMap(Double.init) ?? 0
            turnOn(minutes: m)
        default: break
        }
    }

    /// 뚜껑 절전을 isOn 에 맞추고, 끝나면 메인 스레드에서 결과를 반영한 뒤 done 을 부른다.
    /// 그사이 상태가 다시 바뀌었으면 결과를 버린다 — 뒤따르는 명령이 최종 상태를 정하고 알린다.
    func syncLid(_ event: String, done: @escaping () -> Void) {
        let on = isOn, start = Date()
        pending += 1
        privileged.async {
            let ok = setLidSleepDisabled(on)
            DispatchQueue.main.async { [self] in
                pending -= 1
                log("\(event) lid=\(ok) took=\(Int(Date().timeIntervalSince(start) * 1000))")
                guard on == isOn else { return }
                lidFailed = !ok
                refresh()
                done()
            }
        }
    }

    /// 이미 켜져 있으면 마감만 다시 잡는다. notify 가 false 면 그때는 알리지 않는다 (훅 URL 의 연장은 조용히).
    func turnOn(minutes: Double, notify: Bool = false) {
        let minutes = clampMinutes(minutes), wasOn = isOn
        forced = shouldStopForBattery(percent: batteryPercent(), onBattery: onBattery(), forced: false)
        if !wasOn { setOn(true) }
        setDeadline(Date().addingTimeInterval(minutes * 60))
        let event = "on minutes=\(minutes) lidClosed=\(lidClosed())"
        let done = { [self] in
            guard !wasOn || notify, let d = deadline else { return }
            showHUD("\(wasOn ? "시간 변경" : "켜짐") · \(endText(d))\(lidFailed ? " · 덮개를 닫으면 잠듭니다" : "")", symbol: lidFailed ? warnSymbol : onSymbol)
        }
        if !wasOn || lidFailed {
            syncLid(event, done: done)
            if !wasOn && lidClosed() { privileged.async { pmset(["displaysleepnow"]) } }
        } else { log("\(event) lid=true"); done() }
        refresh()
    }

    func turnOff(reason: String = "기본 절전") {
        setOn(false)
        setDeadline(nil)
        syncLid("off reason=\(reason)") { [self] in
            showHUD(lidFailed ? "꺼졌지만 덮개 절전 복원 실패" : "꺼짐 · \(reason)", symbol: lidFailed ? warnSymbol : offSymbol)
        }
        refresh()
    }

    @objc func retryTapped() {
        syncLid("retry") { [self] in
            showHUD(lidFailed ? "덮개 절전 설정 실패 (권한 필요)" : "덮개 절전 설정 완료", symbol: lidFailed ? warnSymbol : isOn ? onSymbol : offSymbol)
        }
    }

    func setDeadline(_ d: Date?) {
        deadline = d
        expiry?.invalidate(); expiry = nil
        warning?.invalidate(); warning = nil
        if hud?.ignoresMouseEvents == false { hud?.orderOut(nil); hud = nil }   // 마감이 바뀌면 떠 있던 예고는 틀린 말이 된다
        guard let d else { defaults.removeObject(forKey: "deadline"); return }
        defaults.set(d.timeIntervalSince1970, forKey: "deadline")
        expiry = timer(after: max(1, d.timeIntervalSinceNow)) { [self] in turnOff(reason: "세션 만료") }
        let lead = d.timeIntervalSinceNow - warnLead
        if lead > 0 { warning = timer(after: lead) { showHUD("\(Int(warnLead / 60))분 뒤 꺼집니다", symbol: "timer", seconds: 30, extend: true) } }
    }

    /// 메뉴나 "시간 지정…" 입력창이 열려 있어도 울리는 1회 타이머.
    func timer(after seconds: Double, _ fire: @escaping () -> Void) -> Timer {
        let t = Timer(timeInterval: seconds, repeats: false) { _ in fire() }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// 상태 문장. 남은 시간은 볼 때마다 새로 쓰는 메뉴에만 넣는다 — 아이콘 설명에 넣으면 시간이 지나도 그대로 남는다.
    func status(remaining: Bool) -> String {
        let time = deadline.map { endText($0) + (remaining ? " · " + remainingText(seconds: $0.timeIntervalSinceNow) : "") } ?? ""
        switch (isOn, lidFailed) {
        case (true, false): return "켜짐: \(time)"
        case (true, true): return "켜짐: \(time) · 덮개를 닫으면 잠듭니다"
        case (false, false): return "꺼짐 — 덮개를 닫으면 잠듭니다"
        case (false, true): return "꺼짐 — 덮개를 닫아도 잠들지 않습니다"
        }
    }

    func refresh() {
        header.title = status(remaining: true)
        let brief = "LidAwake \(status(remaining: false))"
        toggle.title = isOn ? "끄기" : "켜기 (\(durationText(seconds: defaultMinutes * 60)))"
        retry.isHidden = !lidFailed
        extend.isHidden = !isOn
        screenOff.title = isOn ? "지금 화면 끄기" : "켜고 지금 화면 끄기"
        item.button?.image = NSImage(systemSymbolName: lidFailed ? warnSymbol : isOn ? onSymbol : offSymbol, accessibilityDescription: brief)
        item.button?.toolTip = brief
    }

    @objc func toggleTapped() { isOn ? turnOff() : turnOn(minutes: defaultMinutes) }

    @objc func presetTapped(_ sender: NSMenuItem) { turnOn(minutes: Double(sender.tag), notify: true) }
    @objc func customTapped() { if let m = DurationPrompt().run() { turnOn(minutes: m, notify: true) } }
    @objc func extendTapped() { if isOn, let d = deadline { turnOn(minutes: d.timeIntervalSinceNow / 60 + 60, notify: true) } }

    /// 꺼져 있으면 켜고, 잠시 뒤 화면만 끈다 — 시스템은 깨어 있고 입력이 오면 화면은 다시 켜진다.
    @objc func screenOffTapped() {
        if !isOn { turnOn(minutes: defaultMinutes) }
        guard isOn else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pmset(["displaysleepnow"]) }   // 클릭 직후 손 움직임이 화면을 바로 깨우지 않게
    }

    /// 종료 시 뚜껑 절전 복원 (assertion 은 프로세스 종료로 자동 해제).
    func applicationWillTerminate(_ n: Notification) {
        privileged.sync {}   // 진행 중인 켜기·끄기가 끝난 뒤에 복원한다
        if isOn || sleepDisabled() { setLidSleepDisabled(false) }
        defaults.removeObject(forKey: "deadline")
    }
}

if CommandLine.arguments.contains("--lid") { print(lidClosed() ? "closed" : "open"); exit(0) }
if CommandLine.arguments.contains("--power") { print(onBattery() ? "battery" : "ac"); exit(0) }
if CommandLine.arguments.contains("--idle") { print(hidIdleSeconds().map { String(format: "%.1f", $0) } ?? "nil"); exit(0) }
if CommandLine.arguments.contains("--selftest") {
    var fails: [String] = []
    func expect<T: Equatable>(_ name: String, _ got: T, _ want: T) { if got != want { fails.append("\(name): \(got) != \(want)") } }
    for (m, want) in [(.infinity, 1440), (.nan, 1440), (0, 1440), (-5, 1440), (999_999, 43200), (5, 5)] as [(Double, Double)] {
        expect("clampMinutes_비정상값_기본또는상한 \(m)", clampMinutes(m), want)
    }
    for (p, battery, forced, want) in [(10, true, false, true), (11, true, false, false), (10, false, false, false), (5, true, true, false), (nil, true, false, false)] as [(Int?, Bool, Bool, Bool)] {
        expect("shouldStopForBattery_경계 \(String(describing: p))", shouldStopForBattery(percent: p, onBattery: battery, forced: forced), want)
    }
    for (text, want) in [("3", 180), ("1.5", 90), ("1,5", 90), ("1:30", 90), ("90분", 90), ("90m", 90), ("2시간", 120), ("2시간 30분", 150), (" 2h30m ", 150), ("720", 43200)] as [(String, Double)] {
        expect("parseMinutes_허용형식_분으로변환 \(text)", parseMinutes(text), want)
    }
    for text in ["", " ", "abc", "0", "0분", "-1", "721", "1:75", "1 30", "inf", "nan", "٣", String(repeating: "9", count: 400)] {
        expect("parseMinutes_잘못된입력_nil \(text)", parseMinutes(text), nil)
    }
    for (sec, want) in [(10800, "3시간 남음"), (10799.2, "3시간 남음"), (5400, "1시간 30분 남음"), (2700, "45분 남음"), (20, "1분 남음")] as [(Double, String)] {
        expect("remainingText_올림 \(sec)", remainingText(seconds: sec), want)
    }
    func day(_ d: Int, _ h: Int, _ m: Int) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))! }
    for (d, want) in [(day(26, 18, 4), "18:04까지"), (day(27, 12, 17), "내일 12:17까지"), (day(28, 12, 17), "12월 28일 12:17까지")] {
        expect("endText_날짜경계_표현", endText(d, now: day(26, 15, 4)), want)
    }
    print(fails.isEmpty ? "PASS" : "FAIL\n" + fails.joined(separator: "\n")); exit(fails.isEmpty ? 0 : 1)
}
if CommandLine.arguments.contains("--check") {
    let me = "pid \(getpid())("   // 다른 LidAwake 인스턴스와 구분
    setOn(true);  let a = isOn && pmset(["-g", "assertions"]).contains(me)
    setOn(false); let b = !isOn && !pmset(["-g", "assertions"]).contains(me)
    print(a && b ? "PASS" : "FAIL (create=\(a) release=\(b))"); exit(a && b ? 0 : 1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.mainMenu = NSMenu()   // AX 메뉴바 2개 구조 맞추기 — Bartender 가 상태 아이템을 찾게 함
let delegate = AppDelegate()
app.delegate = delegate
app.run()
