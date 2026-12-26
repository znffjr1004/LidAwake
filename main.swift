// LidAwake — 켜짐(☀︎)이면 뚜껑을 닫아도 Mac 이 잠들지 않는다 (pmset disablesleep + IOPM assertion).
// 뚜껑 절전 해제는 root 가 필요: /etc/sudoers.d/lidawake 에 NOPASSWD 규칙이 있으면 프롬프트 없이, 없으면 관리자 암호 창.
// 끄거나 종료하면 기본 절전으로 복원. (ponytail: 앱이 강제 종료되면 disablesleep 1 이 남는다 → `sudo pmset -a disablesleep 0`)
// 상태가 바뀌는 경로는 넷뿐: 메뉴(토글·시간 지정)/재열기(더블클릭) 토글, URL, 타이머 만료, 배터리 10% 이하. 화면을 강제로 끄는 건 덮개 닫힘과 "지금 화면 끄기" 메뉴뿐.
// 메뉴 "시간 지정…" 으로 켜면 입력한 시간만큼, 그 밖에는 어떤 경로로 켜든 기본 24시간 세션이며, URL(on) 이 올 때마다 마감이 다시 24시간 뒤로 밀린다 (이미 켜진 상태의 연장은 HUD 없이 조용히).
// 시스템 절전만 막는다 — 화면 절전·화면 보호기 차단은 Notchy 의 "깨어있게" 가 맡는다. 덮개가 닫히면 화면을 끈다(패널이 닫힌 채 켜져 있지 않게).
// 덮개 변화는 IOPMrootDomain 의 IOKit 관심 알림으로 받는다 — 폴링 없음.
// URL: lidawake://on?minutes=N → N분 뒤 자동 꺼짐 (minutes 없음·0 이하·숫자 아님·inf → 기본 1440분, 최대 43200분), lidawake://off → 즉시 끔, lidawake://toggle → 메뉴의 "잠들지 않기" 와 같은 토글 (앱이 꺼져 있으면 실행하며 켠다).
// 마감은 UserDefaults "deadline"(epoch 초) 로 노출: `defaults read local.roamer.LidAwake deadline`
// 배터리에서도 켜지지만 10% 이하가 되면 꺼진다. 이미 10% 이하일 때 사용자가 켠 세션은 유지한다 — 방전으로 강제 종료되면 disablesleep 1 이 남는다 (3행의 복구 명령).
// 실행 시 disablesleep 이 1로 남아 있으면(이전 강제 종료 잔재) 0으로 되돌린다.
// 뚜껑 절전 설정이 실패하거나 실제 값과 다르면 경고 아이콘과 "뚜껑 절전 다시 설정" 메뉴를 보인다.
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
var assertionID: IOPMAssertionID = 0
var isOn: Bool { assertionID != 0 }

/// 양수가 아니거나 유한하지 않으면 기본값, 너무 길면 상한.
func clampMinutes(_ m: Double) -> Double { m.isFinite && m > 0 ? min(m, maxMinutes) : defaultMinutes }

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

/// 마지막 키/마우스 입력 후 경과 초. 못 읽으면 nil.
func hidIdleSeconds() -> Double? {
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
    guard svc != 0 else { return nil }
    defer { IOObjectRelease(svc) }
    guard let ns = IORegistryEntryCreateCFProperty(svc, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int64 else { return nil }
    return Double(ns) / 1_000_000_000
}

var hud: NSPanel?
func showHUD(_ text: String) {
    hud?.orderOut(nil)
    let size = NSSize(width: 360, height: 84)
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.level = .statusBar
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
    bg.material = .hudWindow
    bg.state = .active
    bg.wantsLayer = true
    bg.layer?.cornerRadius = 16
    let label = NSTextField(labelWithString: text)
    label.font = .systemFont(ofSize: 18, weight: .semibold)
    label.alignment = .center
    label.sizeToFit()
    label.frame = NSRect(x: 0, y: (size.height - label.frame.height) / 2, width: size.width, height: label.frame.height)
    bg.addSubview(label)
    panel.contentView = bg
    panel.center()
    panel.orderFrontRegardless()
    hud = panel
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { if hud === panel { panel.orderOut(nil); hud = nil } }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let toggle = NSMenuItem(title: "", action: #selector(toggleTapped), keyEquivalent: "")
    let custom = NSMenuItem(title: "시간 지정…", action: #selector(customTapped), keyEquivalent: "")
    let retry = NSMenuItem(title: "뚜껑 절전 다시 설정", action: #selector(retryTapped), keyEquivalent: "")
    let screenOff = NSMenuItem(title: "", action: #selector(screenOffTapped), keyEquivalent: "")
    var deadline: Date?
    var expiry: Timer?
    var lidFailed = false   // 뚜껑 절전 설정이 isOn 과 어긋남
    var forced = false      // 잔량이 이미 낮을 때 사용자가 켠 세션
    var lidWasClosed = lidClosed()
    var lidWatcher: LidWatcher?

    func applicationWillFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURL(_:with:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        toggle.target = self
        retry.target = self
        custom.target = self
        screenOff.target = self
        menu.addItem(toggle)
        menu.addItem(retry)
        menu.addItem(custom)
        menu.addItem(screenOff)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "LidAwake 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = menu
        if !isOn { defaults.removeObject(forKey: "deadline") }   // 이전 실행의 잔재 (URL 로 실행돼 이미 켜졌으면 방금 쓴 마감이다)
        log("launch lidClosed=\(lidClosed()) onBattery=\(onBattery())")
        if !isOn && sleepDisabled() {   // URL 로 실행되면 handleURL 이 먼저 켜 둔다 — 그 설정은 잔재가 아니다
            lidFailed = !setLidSleepDisabled(false); log("launch reset disablesleep lid=\(!lidFailed)")
        }
        lidWatcher = LidWatcher { [self] in lidChanged() }
        let power = IOPSNotificationCreateRunLoopSource({ _ in delegate.powerChanged() }, nil).takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), power, .commonModes)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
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

    func menuWillOpen(_ menu: NSMenu) { lidFailed = sleepDisabled() != isOn; refresh() }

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

    func turnOn(minutes: Double) {
        let minutes = clampMinutes(minutes), start = Date(), wasOn = isOn
        forced = shouldStopForBattery(percent: batteryPercent(), onBattery: onBattery(), forced: false)
        if !wasOn { setOn(true) }
        if !wasOn || lidFailed { lidFailed = !setLidSleepDisabled(true) }
        if !wasOn && lidClosed() { pmset(["displaysleepnow"]) }
        log("on minutes=\(minutes) lidClosed=\(lidClosed()) lid=\(!lidFailed) took=\(ms(since: start))")
        setDeadline(Date().addingTimeInterval(minutes * 60))
        refresh()
        if !wasOn { showHUD(!lidFailed ? "☀︎ LidAwake 켜짐 · \(remainingText())" : "☀︎ 켜짐 · 뚜껑 절전은 못 막음 (권한 실패)") }   // 이미 켜진 세션의 연장(훅 URL)은 HUD 없이 조용히
    }

    func turnOff(reason: String = "기본 절전") {
        let start = Date()
        setOn(false)
        lidFailed = !setLidSleepDisabled(false)
        log("off reason=\(reason) lid=\(!lidFailed) took=\(ms(since: start))")
        setDeadline(nil)
        refresh()
        showHUD(lidFailed ? "꺼졌지만 뚜껑 절전 복원 실패" : "☾ LidAwake 꺼짐 · \(reason)")
    }

    func ms(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    @objc func retryTapped() {
        lidFailed = !setLidSleepDisabled(isOn)
        log("retry lid=\(!lidFailed)")
        refresh()
        showHUD(lidFailed ? "뚜껑 절전 설정 실패 (권한 필요)" : "뚜껑 절전 설정 완료")
    }

    func setDeadline(_ d: Date?) {
        deadline = d
        expiry?.invalidate(); expiry = nil
        guard let d else { defaults.removeObject(forKey: "deadline"); return }
        defaults.set(d.timeIntervalSince1970, forKey: "deadline")
        expiry = Timer.scheduledTimer(withTimeInterval: max(1, d.timeIntervalSinceNow), repeats: false) { [self] _ in turnOff(reason: "세션 만료") }
        RunLoop.main.add(expiry!, forMode: .common)   // "시간 지정…" 대화상자가 열려 있어도 만료되게
    }

    func remainingText() -> String {
        guard let d = deadline else { return "무기한" }
        let s = max(0, Int(d.timeIntervalSinceNow))
        return "\(s / 3600)시간 \(s % 3600 / 60)분 남음"
    }

    func refresh() {
        toggle.state = isOn ? .on : .off
        toggle.title = isOn ? "켜짐 · \(remainingText())" : "잠들지 않기"
        screenOff.title = isOn ? "지금 화면 끄기" : "잠들지 않기 (지금 화면 끄기)"
        retry.isHidden = !lidFailed
        let symbol = lidFailed ? "exclamationmark.triangle.fill" : isOn ? "sun.max.fill" : "moon.zzz.fill"
        item.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "LidAwake")
        let state = isOn ? "켜짐 · \(remainingText())" : "꺼짐"
        let detail = lidFailed ? (isOn ? " · 덮개를 닫으면 잠듭니다" : " · 덮개를 닫아도 잠들지 않습니다") : isOn ? "" : " (기본 절전)"
        item.button?.toolTip = "LidAwake: \(state)\(detail)"
    }

    @objc func toggleTapped() { isOn ? turnOff() : turnOn(minutes: defaultMinutes) }

    /// 입력한 시간(소수 가능)만큼 지금부터 켠다. 이미 켜져 있으면 마감을 지금 기준으로 다시 잡는다.
    @objc func customTapped() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
        field.placeholderString = "예: 3 또는 1.5"
        let alert = NSAlert()
        alert.messageText = "몇 시간 동안 잠들지 않게 할까요?"
        alert.accessoryView = field
        alert.addButton(withTitle: "켜기"); alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        guard let h = Double(field.stringValue.trimmingCharacters(in: .whitespaces)), h > 0, h <= 720 else {
            showHUD("0 초과 720 이하 숫자만 가능"); return
        }
        let wasOn = isOn
        turnOn(minutes: h * 60)
        if wasOn { showHUD("☀︎ 시간 변경 · \(remainingText())") }
    }

    /// 꺼져 있으면 켜고, 잠시 뒤 화면만 끈다 — 시스템은 깨어 있고 입력이 오면 화면은 다시 켜진다.
    @objc func screenOffTapped() {
        if !isOn { turnOn(minutes: defaultMinutes) }
        guard isOn else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { pmset(["displaysleepnow"]) }   // 클릭 직후 손 움직임이 화면을 바로 깨우지 않게
    }

    /// 종료 시 뚜껑 절전 복원 (assertion 은 프로세스 종료로 자동 해제).
    func applicationWillTerminate(_ n: Notification) {
        if isOn || lidFailed { setLidSleepDisabled(false) }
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
