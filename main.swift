// TapAside — アプリのウインドウ(特に iPhone ミラーリング)に置いた番号付きの白い丸へ、
//            決めた回数・間隔でタップ / 長押し / スワイプ / スクロールを送る。
// 安全装置: 合計上限 / 最短間隔 / 開始前カウントダウン / Esc で停止 /
//           丸が対象のウインドウの外なら開始しない・停止
// 入力は本物のカーソルを動かさず、対象ウインドウのプロセスへ直接送る(前面にもしない。互換モードは押す瞬間だけカーソルを動かす)
import AppKit
import ApplicationServices
import Carbon
import UserNotifications

let circleSize: CGFloat = 44
let minIntervalMs = 10
let hardCapMax = 100000
let maxRounds = 1_000_000
let maxIntervalMs = 3_600_000
let maxLimitMin = 1440
let maxWaitMs = 3_600_000

/// 表示する言語: macOS の優先言語が日本語なら日本語、それ以外は英語
let isJapanese = Locale.preferredLanguages.first?.hasPrefix("ja") ?? false
func L(_ ja: String, _ en: String) -> String { isJapanese ? ja : en }

// MARK: - キー操作 (前面のアプリに関係なく効くホットキー)
// Esc   = 停止。動いている間だけ登録 (止まっている間はほかのアプリで普通に使える)
// Space = 開始 / 一時停止 / 再開。マウスが TapAside の板の上にあるときだけ登録 (文字入力の邪魔をしない)
weak var hotKeyTarget: Controller?
final class HotKey {
    static var handlerInstalled = false
    var ref: EventHotKeyRef?
    let keyCode: UInt32
    let id: UInt32
    init(keyCode: Int, id: UInt32) { self.keyCode = UInt32(keyCode); self.id = id }

    static func installHandler() {
        guard !handlerInstalled else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { hotKeyTarget?.hotKeyPressed(id) }
            return noErr
        }, 1, &spec, nil, nil)
        handlerInstalled = true
    }
    func set(_ on: Bool) {
        HotKey.installHandler()
        if on, ref == nil {
            RegisterEventHotKey(keyCode, 0, EventHotKeyID(signature: OSType(0x54415054), id: id),
                                GetApplicationEventTarget(), 0, &ref)
        } else if !on, let r = ref {
            UnregisterEventHotKey(r)
            ref = nil
        }
    }
}

// MARK: - 色の意味 (1色に1つの意味だけを持たせる)
// 基本はモノクロ。色を出すのは「押せば始まる場所」と「今止めるべき場所」だけ。
enum Palette {
    static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
    static let neutral = hex(0xE5E5EA)  // 通常のアイコン
    static let muted = hex(0x8E8E93)    // 今は使わないもの (止まっているときの停止)
    static let go = hex(0x30D158)       // 開始 / 実行中の縁
    static let halt = hex(0xFF453A)     // 動いているときの停止
}

// MARK: - 座標変換 (AppKit: 左下原点 / CoreGraphics: 左上原点)
func primaryHeight() -> CGFloat { NSScreen.screens.first?.frame.height ?? 0 }
func toCG(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x, y: primaryHeight() - p.y) }
func toNS(_ p: CGPoint) -> NSPoint { NSPoint(x: p.x, y: primaryHeight() - p.y) }

/// 押す先のアプリの窓が動いた・大きさが変わった、と知らせてもらう (待っている間は何もしないので軽い)
let axWindowCallback: AXObserverCallback = { _, _, _, ref in
    guard let ref else { return }
    Unmanaged<Controller>.fromOpaque(ref).takeUnretainedValue().scheduleFollow()
}

// MARK: - バックグラウンドクリック (本物のカーソルを動かさない)
// SkyLight の非公開関数で、ウインドウ番号とウインドウ内座標を書き込んだイベントを pid 宛てに送る。
enum BG {
    /// 送ってよいか (アプリ一覧などが開いていないか)。Controller が設定する
    static var gate: () -> Bool = { true }
    /// 実行中の動作を打ち切るための世代番号。cancelAll() で進める
    static var generation = 0
    private static var finishers: [Int: () -> Void] = [:]
    private static var nextFinisherID = 0
    /// スワイプ・長押しなどの長さの上限 (ms)
    static let maxGestureMs = 10_000
    /// 動作の締め (指を離す・スクロールを終える・カーソルを戻す) を登録する。予定の時刻か cancelAll() の早いほうで1回だけ実行
    static func addFinisher(_ f: @escaping () -> Void) -> Int {
        nextFinisherID += 1
        finishers[nextFinisherID] = f
        return nextFinisherID
    }
    static func runFinisher(_ id: Int) { if let f = finishers.removeValue(forKey: id) { f() } }
    /// 予約済みの途中の動きを捨て、締めだけすぐ実行する (Esc・停止・一時停止のとき)
    static func cancelAll() {
        generation += 1
        let fs = finishers
        finishers = [:]
        for k in fs.keys.sorted() { fs[k]?() }
    }
    typealias PostFn = @convention(c) (pid_t, CGEvent) -> Void
    typealias SetIntFn = @convention(c) (CGEvent, UInt32, Int64) -> Void
    typealias SetWLocFn = @convention(c) (CGEvent, CGPoint) -> Void
    static let sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    static func sym<T>(_ n: String, _ t: T.Type) -> T? {
        guard let sl, let p = dlsym(sl, n) else { return nil }
        return unsafeBitCast(p, to: t)
    }
    static let post = sym("SLEventPostToPid", PostFn.self)
    static let setInt = sym("SLEventSetIntegerValueField", SetIntFn.self)
    static let setWLoc = sym("CGEventSetWindowLocation", SetWLocFn.self)
    /// 本物のマウスとは別の「押している/離した」状態を持つ発生元。
    /// これを使わないと、合成した「離す」がユーザーのドラッグ中のボタン状態まで離したことにしてしまい、
    /// 実行中にほかのウインドウを動かせなくなる。
    static let privateSource = CGEventSource(stateID: .privateState)
    static var available: Bool { post != nil && setInt != nil && setWLoc != nil }

    static func event(_ type: CGEventType, _ p: CGPoint, pid: pid_t, wid: Int, local: CGPoint,
                      clickState: Int64, phase: Int64, group: Int64) -> CGEvent? {
        guard let e = CGEvent(mouseEventSource: privateSource, mouseType: type, mouseCursorPosition: p, mouseButton: .left),
              let setInt, let setWLoc else { return nil }
        setInt(e, 0, phase)            // mouse event number
        setInt(e, 1, clickState)       // click state
        setInt(e, 3, 0)                // left button
        setInt(e, 7, 3)                // subtype
        setInt(e, 40, Int64(pid))      // target pid
        setInt(e, 51, Int64(wid))      // window number
        setInt(e, 91, Int64(wid))
        setInt(e, 92, Int64(wid))
        setInt(e, 58, group)
        setWLoc(e, local)
        if type == .leftMouseDown || type == .leftMouseDragged { e.setDoubleValueField(.mouseEventPressure, value: 1.0) }
        return e
    }

    typealias PSNForPidFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
    typealias PostRecordFn = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32
    static let aps = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)
    static let psnForPid: PSNForPidFn? = { guard let aps, let p = dlsym(aps, "GetProcessForPID") else { return nil }
        return unsafeBitCast(p, to: PSNForPidFn.self) }()
    static let postRecord = sym("SLPSPostEventRecordTo", PostRecordFn.self)

    /// ウインドウを前面にせず、そのアプリの中でだけキーウインドウ扱いにする(前面アプリには何も送らない)
    static func focus(pid: pid_t, wid: Int) {
        guard let psnForPid, let postRecord else { return }
        var psn = [UInt32](repeating: 0, count: 2)
        guard psn.withUnsafeMutableBytes({ psnForPid(pid, $0.baseAddress!) }) == 0 else { return }
        var rec = [UInt8](repeating: 0, count: 0xF8)
        rec[0x04] = 0xF8
        rec[0x08] = 0x0D
        withUnsafeBytes(of: UInt32(wid).littleEndian) { b in for i in 0..<4 { rec[0x3C + i] = b[i] } }
        rec[0x8A] = 0x01
        _ = psn.withUnsafeBytes { ps in rec.withUnsafeBytes { rs in postRecord(ps.baseAddress!, rs.baseAddress!) } }
    }

    /// 互換モード: 本物の入力経路でクリックし、すぐにカーソルを元の位置へ戻す
    /// 1回のタップにかける時間 (秒)。間隔の 4 割を押している時間にし、4ms〜30ms に収める。
    /// 例: 間隔 10ms → 押す 4ms / 50ms → 20ms / 100ms 以上 → 30ms。次のタップと重ならない。
    static func hold(_ intervalMs: Int) -> Double { Double(min(30, max(4, intervalMs * 4 / 10))) / 1000 }
    /// ポインタ移動から押すまでの待ち。間隔に余裕があるときだけ取る。
    static func lead(_ intervalMs: Int) -> Double { intervalMs >= 50 ? 0.015 : 0.001 }

    static func clickWarp(at p: CGPoint, intervalMs: Int) {
        let gen = generation
        let back = CGEvent(source: nil)?.location ?? p
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        let fid = addFinisher {
            CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?
                .post(tap: .cghidEventTap)
            CGWarpMouseCursorPosition(back)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold(intervalMs)) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
    }

    /// 長押し: 押してから holdMs 後に離す
    static func longPress(pid: pid_t, wid: Int, rect r: CGRect, at p: CGPoint, holdMs: Int) -> Bool {
        let holdMs = min(holdMs, maxGestureMs)
        guard available, let post else { return false }
        let local = CGPoint(x: p.x - r.minX, y: p.y - r.minY)
        let g = Int64(DispatchTime.now().uptimeNanoseconds % 1_000_000_000)
        guard let mv = event(.mouseMoved, p, pid: pid, wid: wid, local: local, clickState: 0, phase: 2, group: g),
              let dn = event(.leftMouseDown, p, pid: pid, wid: wid, local: local, clickState: 1, phase: 3, group: g),
              let up = event(.leftMouseUp, p, pid: pid, wid: wid, local: local, clickState: 1, phase: 3, group: g)
        else { return false }
        let gen = generation
        post(pid, mv)
        post(pid, dn)
        let fid = addFinisher { post(pid, up) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(holdMs) / 1000) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
        return true
    }

    /// スワイプ: a で押し、8ms ごとに少しずつ動かして durationMs かけて b まで運び、離す
    static func swipe(pid: pid_t, wid: Int, rect r: CGRect, from a: CGPoint, to b: CGPoint, durationMs: Int) -> Bool {
        let durationMs = min(durationMs, maxGestureMs)
        guard available, let post else { return false }
        func loc(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - r.minX, y: p.y - r.minY) }
        let g = Int64(DispatchTime.now().uptimeNanoseconds % 1_000_000_000)
        guard let mv = event(.mouseMoved, a, pid: pid, wid: wid, local: loc(a), clickState: 0, phase: 2, group: g),
              let dn = event(.leftMouseDown, a, pid: pid, wid: wid, local: loc(a), clickState: 1, phase: 3, group: g)
        else { return false }
        let gen = generation
        post(pid, mv)
        post(pid, dn)
        let fid = addFinisher {
            if let e = event(.leftMouseUp, b, pid: pid, wid: wid, local: loc(b), clickState: 1, phase: 3, group: g) {
                post(pid, e)
            }
        }
        let total = Double(durationMs) / 1000
        let steps = max(2, durationMs / 8)
        var prev = a
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            let d = CGPoint(x: p.x - prev.x, y: p.y - prev.y)
            prev = p
            DispatchQueue.main.asyncAfter(deadline: .now() + total * t) {
                guard gen == generation else { return }
                if let e = event(.leftMouseDragged, p, pid: pid, wid: wid, local: loc(p), clickState: 1, phase: 3, group: g) {
                    // 動いた量も入れる (0 のままだと iPhone 側は指が止まっている = 長押しと見なす)
                    e.setDoubleValueField(.mouseEventDeltaX, value: d.x)
                    e.setDoubleValueField(.mouseEventDeltaY, value: d.y)
                    post(pid, e)
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.008) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
        return true
    }

    /// 2本指スクロールの1コマ。指の動き (CG座標の d) を、ナチュラルスクロールと同じ向きのホイール量にする
    static func scrollEvent(_ p: CGPoint, finger d: CGPoint, phase: Int64, source: CGEventSource?) -> CGEvent? {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                              wheel1: Int32((d.y).rounded()), wheel2: Int32((d.x).rounded()), wheel3: 0) else { return nil }
        e.location = p
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)   // 1 始め / 2 途中 / 4 終わり
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        e.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: Double(d.y))
        e.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: Double(d.x))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(d.y))
        e.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: Double(d.x))
        return e
    }

    /// a から b へ指を動かしたのと同じだけ、2本指スクロールを裏で送る
    static func scroll(pid: pid_t, wid: Int, rect r: CGRect, from a: CGPoint, to b: CGPoint, durationMs: Int) -> Bool {
        let durationMs = min(durationMs, maxGestureMs)
        guard available, let post, let setInt, let setWLoc else { return false }
        let local = CGPoint(x: a.x - r.minX, y: a.y - r.minY)
        func send(_ d: CGPoint, _ phase: Int64) {
            guard let e = scrollEvent(a, finger: d, phase: phase, source: privateSource) else { return }
            setInt(e, 40, Int64(pid)); setInt(e, 51, Int64(wid)); setInt(e, 91, Int64(wid)); setInt(e, 92, Int64(wid))
            setWLoc(e, local)
            post(pid, e)
        }
        let gen = generation
        if let mv = event(.mouseMoved, a, pid: pid, wid: wid, local: local, clickState: 0, phase: 2, group: 0) { post(pid, mv) }
        send(.zero, 1)
        let fid = addFinisher { send(.zero, 4) }
        let total = Double(durationMs) / 1000
        let steps = max(2, durationMs / 8)
        let step = CGPoint(x: (b.x - a.x) / CGFloat(steps), y: (b.y - a.y) / CGFloat(steps))
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + total * Double(i) / Double(steps)) {
                guard gen == generation else { return }
                send(step, 2)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.008) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
        return true
    }

    static func scrollWarp(from a: CGPoint, to b: CGPoint, durationMs: Int) {
        let durationMs = min(durationMs, maxGestureMs)
        let gen = generation
        let back = CGEvent(source: nil)?.location ?? a
        let src = CGEventSource(stateID: .hidSystemState)
        CGWarpMouseCursorPosition(a)
        func send(_ d: CGPoint, _ phase: Int64) { scrollEvent(a, finger: d, phase: phase, source: src)?.post(tap: .cghidEventTap) }
        send(.zero, 1)
        let fid = addFinisher {
            send(.zero, 4)
            restore(back)
        }
        let total = Double(durationMs) / 1000
        let steps = max(2, durationMs / 8)
        let step = CGPoint(x: (b.x - a.x) / CGFloat(steps), y: (b.y - a.y) / CGFloat(steps))
        for i in 1...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + total * Double(i) / Double(steps)) {
                guard gen == generation else { return }
                send(step, 2)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.008) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
    }

    // 互換モード (本物の入力経路。終わったらカーソルを元の位置へ戻す)
    static func hid(_ t: CGEventType, _ p: CGPoint) {
        CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: t,
                mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    }
    static func restore(_ back: CGPoint) {
        CGWarpMouseCursorPosition(back)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
    static func longPressWarp(at p: CGPoint, holdMs: Int) {
        let holdMs = min(holdMs, maxGestureMs)
        let gen = generation
        let back = CGEvent(source: nil)?.location ?? p
        hid(.leftMouseDown, p)
        let fid = addFinisher {
            hid(.leftMouseUp, p)
            restore(back)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(holdMs) / 1000) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
    }
    static func swipeWarp(from a: CGPoint, to b: CGPoint, durationMs: Int) {
        let durationMs = min(durationMs, maxGestureMs)
        let gen = generation
        let back = CGEvent(source: nil)?.location ?? a
        hid(.leftMouseDown, a)
        let fid = addFinisher {
            hid(.leftMouseUp, b)
            restore(back)
        }
        let total = Double(durationMs) / 1000
        let steps = max(2, durationMs / 8)
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            DispatchQueue.main.asyncAfter(deadline: .now() + total * t) {
                guard gen == generation else { return }
                hid(.leftMouseDragged, p)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + total + 0.008) {
            guard gen == generation else { return }
            runFinisher(fid)
        }
    }

    /// 画面外 (-1,-1) で一度押して離す。アプリに「ユーザーが操作した」と認識させる下準備。
    static func primer(pid: pid_t, wid: Int) {
        guard let post else { return }
        let off = CGPoint(x: -1, y: -1)
        if let d = event(.leftMouseDown, off, pid: pid, wid: wid, local: off, clickState: 1, phase: 1, group: 0),
           let u = event(.leftMouseUp, off, pid: pid, wid: wid, local: off, clickState: 1, phase: 2, group: 0) {
            post(pid, d)
            post(pid, u)
        }
    }

    /// 画面座標 p (CG座標) を、pid のウインドウ wid へクリックする。カーソルも前面アプリも変えない。
    static func click(pid: pid_t, windowID wid: Int, windowRect r: CGRect, at p: CGPoint, intervalMs: Int) -> Bool {
        guard available, let post else { return false }
        let local = CGPoint(x: p.x - r.minX, y: p.y - r.minY)
        let group = Int64(DispatchTime.now().uptimeNanoseconds % 1_000_000_000)
        guard let mv = event(.mouseMoved, p, pid: pid, wid: wid, local: local, clickState: 0, phase: 2, group: group),
              let dn = event(.leftMouseDown, p, pid: pid, wid: wid, local: local, clickState: 1, phase: 3, group: group),
              let up = event(.leftMouseUp, p, pid: pid, wid: wid, local: local, clickState: 1, phase: 3, group: group)
        else { return false }
        let gen = generation
        post(pid, mv)
        let holdS = hold(intervalMs)
        DispatchQueue.main.asyncAfter(deadline: .now() + lead(intervalMs)) {
            guard gen == generation else { return }
            guard gate() else { return }   // 押す直前にもう一度確かめる
            post(pid, dn)
            let fid = addFinisher { post(pid, up) }
            DispatchQueue.main.asyncAfter(deadline: .now() + holdS) {
                guard gen == generation else { return }
                runFinisher(fid)
            }
        }
        return true
    }
}

/// 前面にないパネルでも、1回目のクリックでそのまま押せるボタン
final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 操作板の背景。ぼかしを使わず単色で描く(軽い)。マウスの出入りはトラッキングで受け取る(監視ループ不要)
final class BoardView: NSView {
    var onHover: ((Bool) -> Void)?
    override var mouseDownCanMoveWindow: Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

// MARK: - iPhone ミラーリングの接続切れを見つける
enum Mirroring {
    static let bundleID = "com.apple.ScreenContinuity"
    // つながっている間、ミラーリングの窓には文字やボタンが無い (画面の映像だけ)。
    // 切れると「接続が中断されました」「やり直す」などが出るので、その言葉を探す。
    static let words = ["中断", "やり直す", "ロック", "接続", "できません", "Interrupted", "Try Again",
                        "Locked", "locked", "Unable", "Disconnected"]

    static func isMirroring(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
    }

    /// 窓の中に接続切れの文言があれば、その文言を返す (無ければ nil)。軽くするため深さと数を制限して探す
    static func disconnectedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var winsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &winsRef) == .success,
              let wins = winsRef as? [AXUIElement] else { return nil }
        var queue: [(AXUIElement, Int)] = wins.map { ($0, 0) }
        var seen = 0
        while !queue.isEmpty, seen < 200 {
            let (e, depth) = queue.removeFirst()
            seen += 1
            for attr in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                var v: CFTypeRef?
                if AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success, let t = v as? String,
                   words.contains(where: { t.contains($0) }) { return t }
            }
            guard depth < 8 else { continue }
            var kids: CFTypeRef?
            if AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success,
               let k = kids as? [AXUIElement] { queue += k.map { ($0, depth + 1) } }
        }
        return nil
    }
}

// MARK: - 丸ごとの動作
enum ActionKind: Int {
    case tap = 0, longPress = 1, swipe = 2, scroll = 3
    /// 終点 (向きと距離) を持つ動作
    var hasVector: Bool { self == .swipe || self == .scroll }
}

/// 丸が押す先のウインドウ (どのアプリでもよい)
struct Target { let pid: pid_t; let wid: Int; var rect: CGRect }

/// 丸を「どのアプリの窓の、どこ」として覚える。窓が動いたら丸もついていく
struct Anchor {
    var bundle: String      // アプリ (再起動しても同じ)
    var wid: Int            // 窓の番号 (生きている間はこれを優先)
    var title: String
    var dx: CGFloat, dy: CGFloat   // 窓の左上から丸の中心まで (CG座標)
    var w: CGFloat, h: CGFloat     // 覚えたときの窓の大きさ (拡大縮小に合わせるため)
    /// 窓の中身ごと拡大縮小するアプリ (iPhone ミラーリング) は比率で、ほかは左上からの距離で追う
    var scales: Bool { bundle == Mirroring.bundleID }
    func center(in r: CGRect) -> CGPoint {
        scales && w > 0 && h > 0 ? CGPoint(x: r.minX + dx * r.width / w, y: r.minY + dy * r.height / h)
                                 : CGPoint(x: r.minX + dx, y: r.minY + dy)
    }
}

// MARK: - 白い丸
final class CircleView: NSView {
    var number = 1 { didSet { needsDisplay = true } }
    var flash = false { didSet { needsDisplay = true } }
    var dim = false { didSet { needsDisplay = true } }
    var selected = false { didSet { needsDisplay = true } }
    var kind = ActionKind.tap { didSet { needsDisplay = true } }
    var onSelect: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // クリックで選び、そのままドラッグで動かせる
    override func mouseDown(with event: NSEvent) {
        onSelect?()
        window?.performDrag(with: event)
    }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        let path = NSBezierPath(ovalIn: r)
        (flash ? NSColor.systemGray : NSColor.white).withAlphaComponent(dim ? 0.5 : 0.92).setFill()
        path.fill()
        NSColor.black.withAlphaComponent(0.75).setStroke()
        path.lineWidth = selected ? 4 : 2   // 選んでいる丸は縁を太く
        path.stroke()
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        NSColor.black.setFill()
        NSBezierPath(ovalIn: NSRect(x: c.x - 2, y: c.y - 2, width: 4, height: 4)).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 11),
                                                    .foregroundColor: NSColor.black]
        let s = "\(number)" as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: c.x - sz.width / 2, y: c.y + 3), withAttributes: attrs)
        // 動作の印: 長押し / スワイプ / スクロールの略号を丸に描く (タップは無印)
        let mark = [ActionKind.longPress: L("長押", "HOLD"), .swipe: L("スワ", "SWP"), .scroll: L("スク", "SCR")][kind] ?? ""
        if !mark.isEmpty {
            let a2: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 8),
                                                     .foregroundColor: NSColor.black]
            let m = mark as NSString
            let ms = m.size(withAttributes: a2)
            m.draw(at: NSPoint(x: c.x - ms.width / 2, y: c.y - 13), withAttributes: a2)
        }
    }
}

final class CircleWindow: NSPanel {
    let circle = CircleView(frame: NSRect(x: 0, y: 0, width: circleSize, height: circleSize))
    var kind = ActionKind.tap { didSet { circle.kind = kind } }
    var holdMs = 500
    var swipeMs = 300
    var waitMs = 0                 // 動作のあとに足す待ち時間
    var anchor: Anchor?
    var isFollowing = false        // 窓に合わせて動かしている最中 (自分で動かした分は覚え直さない)
    var endMarker: EndMarkerWindow?
    var arrow: ArrowWindow?
    var swipeVec = CGVector(dx: 0, dy: 120)   // 丸の中心から終点まで (画面の上が +y)
    var target: Target?
    init(center: NSPoint, number: Int) {
        super.init(contentRect: NSRect(x: center.x - circleSize / 2, y: center.y - circleSize / 2,
                                       width: circleSize, height: circleSize),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        contentView = circle
        circle.number = number
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    var centerNS: NSPoint { NSPoint(x: frame.midX, y: frame.midY) }
}

/// スワイプの終点 (白い輪)
final class MarkerView: NSView {
    var number = 1
    var dim = false { didSet { needsDisplay = true } }
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        let outer = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
        outer.lineWidth = 1
        NSColor.black.withAlphaComponent(0.6).setStroke()
        outer.stroke()
        let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        ring.lineWidth = 3
        NSColor.white.withAlphaComponent(dim ? 0.5 : 0.95).setStroke()
        ring.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 9),
                                                    .foregroundColor: NSColor.white]
        let s = "\(number)" as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2), withAttributes: attrs)
    }
}

final class EndMarkerWindow: NSPanel {
    let marker = MarkerView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
    init(center: NSPoint, number: Int) {
        super.init(contentRect: NSRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        contentView = marker
        marker.number = number
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    var centerNS: NSPoint { NSPoint(x: frame.midX, y: frame.midY) }
}

/// スワイプの向きを示す薄い矢印 (丸の縁から終点の輪まで)。スワイプ中は点が矢印をなぞる
final class ArrowView: NSView {
    var from = NSPoint.zero, to = NSPoint.zero
    var progress: CGFloat? { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let dx = to.x - from.x, dy = to.y - from.y
        let len = hypot(dx, dy)
        guard len > circleSize / 2 + 16 else { return }
        let ux = dx / len, uy = dy / len
        let a = NSPoint(x: from.x + ux * (circleSize / 2 + 2), y: from.y + uy * (circleSize / 2 + 2))
        let b = NSPoint(x: to.x - ux * 15, y: to.y - uy * 15)
        let line = NSBezierPath()
        line.move(to: a); line.line(to: b)
        let head = NSBezierPath()
        let hl: CGFloat = 9, hw: CGFloat = 5
        head.move(to: NSPoint(x: b.x - ux * hl + uy * hw, y: b.y - uy * hl - ux * hw))
        head.line(to: b)
        head.line(to: NSPoint(x: b.x - ux * hl - uy * hw, y: b.y - uy * hl + ux * hw))
        for p in [line, head] { p.lineCapStyle = .round; p.lineJoinStyle = .round }
        // 下地に薄い黒、上に薄い白 (明るい画面でも暗い画面でも見える)
        NSColor.black.withAlphaComponent(0.25).setStroke()
        line.lineWidth = 3.5; head.lineWidth = 3.5; line.stroke(); head.stroke()
        NSColor.white.withAlphaComponent(0.55).setStroke()
        line.lineWidth = 1.5; head.lineWidth = 1.5; line.stroke(); head.stroke()
        if let t = progress {
            let p = NSPoint(x: from.x + dx * t, y: from.y + dy * t)
            let dot = NSBezierPath(ovalIn: NSRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14))
            NSColor.white.withAlphaComponent(0.9).setFill(); dot.fill()
            NSColor.black.withAlphaComponent(0.6).setStroke(); dot.lineWidth = 1.5; dot.stroke()
        }
    }
}

final class ArrowWindow: NSPanel {
    let arrow = ArrowView()
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue - 1)   // 丸と輪の下
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        contentView = arrow
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// 始点・終点 (画面座標) に合わせて窓と矢印を置き直す
    func place(from a: NSPoint, to b: NSPoint) {
        let r = NSRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -12, dy: -12)
        setFrame(r, display: false)
        arrow.frame = NSRect(origin: .zero, size: r.size)
        arrow.from = NSPoint(x: a.x - r.minX, y: a.y - r.minY)
        arrow.to = NSPoint(x: b.x - r.minX, y: b.y - r.minY)
        arrow.needsDisplay = true
    }
    /// スワイプ中、点を始点から終点まで動かす
    func play(durationMs: Int) {
        let start = CACurrentMediaTime(), dur = max(0.05, Double(durationMs) / 1000)
        arrow.progress = 0
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] tm in
            guard let self else { tm.invalidate(); return }
            let t = (CACurrentMediaTime() - start) / dur
            if t >= 1.15 { self.arrow.progress = nil; tm.invalidate() }
            else { self.arrow.progress = CGFloat(min(1, t)) }
        }
    }
}

// MARK: - コントローラー
final class Controller: NSObject, NSWindowDelegate {
    enum State { case idle, countdown, running, paused }

    let panel: NSPanel
    var circles: [CircleWindow] = []
    var state = State.idle

    let roundsField = NSTextField(string: "10")
    let intervalField = NSTextField(string: "200")
    let capField = NSTextField(string: "100000")
    let delayField = NSTextField(string: "0")
    let limitField = NSTextField(string: "0")     // 何分で止めるか (0 = 止めない)
    let waitField = NSTextField(string: "0")      // 選んだ丸: 動作のあとに待つ ms
    var waitRow: NSStackView!
    let presetPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    var presetName: String? { didSet { UserDefaults.standard.set(presetName, forKey: "presetName") } }
    let msgLabel = NSTextField(wrappingLabelWithString: "")
    var msgWork: DispatchWorkItem?
    var modalOpen = false
    var runDeadline: Date?
    var runElapsed: TimeInterval = 0     // 実際に動いていた時間 (一時停止中は数えない)
    var runSegmentStart: Date?
    var statusItem: NSStatusItem?
    let modePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let summaryLabel = NSTextField(labelWithString: "")
    let statusLabel = NSTextField(labelWithString: "")
    var editButtons: [NSButton] = []
    var startButton: NSButton!

    var timer: DispatchSourceTimer?
    var countdownTimer: Timer?
    var limitTimer: Timer?
    var countdownLeft = 0
    var total = 0
    var done = 0
    var lastPos: CGPoint?
    var keyMonitors: [Any] = []
    let escKey = HotKey(keyCode: kVK_Escape, id: 1)
    var cachedAt: UInt64 = 0
    var runInterval = 200
    var runToken = 0
    var selected: CircleWindow?
    let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let kindSeg = NSSegmentedControl(labels: [L("タップ", "Tap"), L("長押し", "Hold"), L("スワイプ", "Swipe"), L("スクロール", "Scroll")], trackingMode: .selectOne,
                                     target: nil, action: nil)
    let holdField = NSTextField(string: "500")
    let swipeField = NSTextField(string: "300")
    let dirPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let distField = NSTextField(string: "120")
    var dirRow: NSStackView!
    var distRow: NSStackView!
    /// 8方向 (dx, dy)。画面の上が +y
    let directions: [(String, CGFloat, CGFloat)] = [
        (L("↑ 上", "↑ Up"), 0, 1), (L("↓ 下", "↓ Down"), 0, -1), (L("← 左", "← Left"), -1, 0), (L("→ 右", "→ Right"), 1, 0),
        (L("↗ 右上", "↗ Up-Right"), 1, 1), (L("↘ 右下", "↘ Down-Right"), 1, -1), (L("↖ 左上", "↖ Up-Left"), -1, 1), (L("↙ 左下", "↙ Down-Left"), -1, -1),
    ]
    var holdRow: NSStackView!
    var swipeRow: NSStackView!
    var settingsStack: NSStackView!
    var activity: NSObjectProtocol?
    let spaceKey = HotKey(keyCode: kVK_Space, id: 2)

    func hotKeyPressed(_ id: UInt32) {
        if id == 1 { stop(L("停止: Esc", "Stopped: Esc")) } else if id == 2 { startPressed() }
    }

    /// マウスが TapAside の板 (詳細 / 最小) の上にある間だけ Space を有効にする
    func startHoverWatch() { hotKeyTarget = self }

    func hoverChanged(_ inside: Bool) {
        // 詳細表示で数字を入力中は Space を奪わない
        let typing = settingsPanel.isKeyWindow && settingsPanel.firstResponder is NSTextView
        spaceKey.set(inside && !typing && !modalOpen)
    }

    let settingsPanel: NSPanel          // 詳細表示 (設定 + 実行)
    let miniLabel = NSTextField(labelWithString: "")

    override init() {
        // panel = 最小表示 (細い縦長)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 28, height: 130),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        settingsPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 260, height: 240),
                                styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        super.init()
        for p in [panel, settingsPanel] {
            p.level = .floating
            p.isFloatingPanel = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.appearance = NSAppearance(named: .darkAqua)
        }
        // 詳細表示もタイトルバーと ●●● を出さない
        settingsPanel.titleVisibility = .hidden
        settingsPanel.titlebarAppearsTransparent = true
        settingsPanel.isMovableByWindowBackground = true
        for k in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            settingsPanel.standardWindowButton(k)?.isHidden = true
        }
        buildUI()
        buildSettingsUI()
        presetName = UserDefaults.standard.string(forKey: "presetName")
        load()
        rebuildPresetPopup()
        installStatusItem()
        // くっつけたアプリを起動し直したら、窓の知らせを受け直して丸を合わせる
        let ws = NSWorkspace.shared.notificationCenter
        for n in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            ws.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                self?.syncObservers()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self?.syncObservers()
                    self?.followWindows()
                }
            }
        }
        // 窓の位置の保存名は旧名のまま (前の版の位置を引き継ぐ)
        panel.setFrameAutosaveName("TapToolStrip")
        settingsPanel.setFrameAutosaveName("TapToolFull")
        if let v = settingsPanel.contentView?.subviews.first {   // 保存された大きさではなく中身に合わせる
            let top = settingsPanel.frame.maxY
            settingsPanel.setContentSize(v.fittingSize)
            settingsPanel.setFrameTopLeftPoint(NSPoint(x: settingsPanel.frame.minX, y: top))
        }
        let d = UserDefaults.standard
        if let f = NSScreen.main?.visibleFrame {
            if d.string(forKey: "NSWindow Frame TapToolStrip") == nil {
                panel.setFrameTopLeftPoint(NSPoint(x: f.maxX - 60, y: f.midY + 120))
            }
            if d.string(forKey: "NSWindow Frame TapToolFull") == nil {
                settingsPanel.setFrameTopLeftPoint(NSPoint(x: f.maxX - 300, y: f.midY + 120))
            }
        }
        if d.bool(forKey: "mini") { panel.orderFrontRegardless() } else { settingsPanel.orderFrontRegardless() }
        settingsPanel.makeFirstResponder(nil)
        installKeyMonitors()
        startHoverWatch()
        updateSummary()
        setStatus(L("待機中", "Idle"))
    }

    // MARK: UI
    func button(_ t: String, _ s: Selector) -> NSButton {
        let b = NSButton(title: t, target: self, action: s)
        b.bezelStyle = .rounded
        return b
    }

    func symbolButton(_ symbol: String, _ tip: String, _ s: Selector, color: NSColor = Palette.neutral) -> NSButton {
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage()
        let b = FirstMouseButton(image: img, target: self, action: s)
        b.bezelStyle = .regularSquare
        b.isBordered = false
        b.toolTip = tip
        b.contentTintColor = color
        b.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        b.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return b
    }

    /// 背景(半透明の暗い板)を敷いて views を並べる
    func makeBoard(_ p: NSPanel, _ stack: NSStackView) {
        let bg = BoardView()
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(white: 0.13, alpha: 0.94).cgColor
        bg.onHover = { [weak self] inside in self?.hoverChanged(inside) }
        bg.layer?.cornerRadius = 8
        bg.layer?.borderWidth = 1.5
        bg.layer?.borderColor = NSColor.clear.cgColor
        boards.append(bg)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.isMovableByWindowBackground = true
        p.hasShadow = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor),
            stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
        ])
        p.contentView = bg
    }

    var playButtons: [NSButton] = []
    var stopButtons: [NSButton] = []
    var boards: [NSView] = []
    func stopButton(_ b: NSButton) -> NSButton { stopButtons.append(b); return b }
    let runLabel = NSTextField(labelWithString: "")

    func countLabel(_ l: NSTextField, width: CGFloat = 26) -> NSTextField {
        l.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        l.textColor = .white
        l.alignment = .center
        l.widthAnchor.constraint(equalToConstant: width).isActive = true
        return l
    }

    /// 実行の基本セット: 追加 / 最後を削除 / 開始 / 停止
    func runButtons() -> [NSButton] {
        let add = symbolButton("plus.circle.fill", L("丸を追加", "Add circle"), #selector(addPoint), color: Palette.neutral)
        let remove = symbolButton("minus.circle.fill", L("選んだ丸を削除 (選んでいなければ最後の丸)", "Remove selected circle (or last)"), #selector(removeLast), color: Palette.neutral)
        let play = symbolButton("play.fill", L("開始", "Start"), #selector(startPressed), color: Palette.go)
        if startButton == nil { startButton = play }
        playButtons.append(play)
        editButtons += [add, remove]
        return [add, remove, play, stopButton(symbolButton("stop.fill", L("停止 (Esc)", "Stop (Esc)"), #selector(stopPressed), color: Palette.halt))]
    }

    /// 最小表示: 追加 / 削除 / 開始 / 停止 / 数 / 詳細へ
    func buildUI() {
        let stack = NSStackView(views: runButtons() + [
            countLabel(runLabel),
            symbolButton("chevron.compact.down", L("詳細表示", "Expanded view"), #selector(goNormal)),
        ])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 3, left: 2, bottom: 3, right: 2)
        makeBoard(panel, stack)
    }

    /// 詳細表示: 実行の基本セット + 設定
    func buildSettingsUI() {
        func row(_ title: String, _ field: NSTextField, _ unit: String) -> NSStackView {
            let l = NSTextField(labelWithString: title)
            l.alignment = .right
            l.font = .systemFont(ofSize: 11)
            l.widthAnchor.constraint(equalToConstant: 56).isActive = true
            field.widthAnchor.constraint(equalToConstant: 64).isActive = true
            field.alignment = .right
            field.controlSize = .small
            field.font = .systemFont(ofSize: 11)
            field.target = self
            field.action = #selector(fieldChanged)
            field.delegate = self
            let u = NSTextField(labelWithString: unit)
            u.font = .systemFont(ofSize: 11)
            let r = NSStackView(views: [l, field, u])
            r.spacing = 4
            return r
        }
        modePopup.addItems(withTitles: [L("バックグラウンド", "Background"), L("互換モード", "Compatibility")])
        modePopup.toolTip = L("バックグラウンド: カーソルも前面のアプリも変えずに送ります (ふだんはこちら)\n互換モード: バックグラウンドの入力に反応しないアプリ用。押す瞬間だけカーソルを動かして戻します",
                              "Background: sends input without moving the cursor or changing the front app (use this normally)\nCompatibility: for apps that ignore background input. Moves the cursor only at the moment of each tap, then puts it back")
        modePopup.controlSize = .small
        modePopup.font = .systemFont(ofSize: 11)
        modePopup.target = self
        modePopup.action = #selector(fieldChanged)
        let clear = symbolButton("trash", L("丸を全部消す", "Clear all circles"), #selector(clearAll))
        editButtons.append(clear)
        let top = NSStackView(views: runButtons() + [clear, countLabel(miniLabel, width: 34),
                                                     symbolButton("chevron.compact.up", L("最小表示", "Compact view"), #selector(goMini)),
                                                     symbolButton("xmark", L("TapAside を終了", "Quit TapAside"), #selector(quitApp))])
        top.spacing = 2
        summaryLabel.font = .systemFont(ofSize: 10)
        summaryLabel.textColor = .secondaryLabelColor
        // 丸ごとの動作 (選んだ丸に対して設定する)
        targetPopup.controlSize = .small
        targetPopup.font = .systemFont(ofSize: 11)
        targetPopup.target = self
        targetPopup.action = #selector(selectFromPopup)
        let tl = NSTextField(labelWithString: L("対象の丸", "Circle"))
        tl.font = .systemFont(ofSize: 11)
        tl.alignment = .right
        tl.widthAnchor.constraint(equalToConstant: 56).isActive = true
        let tRow = NSStackView(views: [tl, targetPopup])
        tRow.spacing = 4
        kindSeg.controlSize = .small
        kindSeg.font = .systemFont(ofSize: 11)
        kindSeg.target = self
        kindSeg.action = #selector(kindChanged)
        for i in 0..<4 { kindSeg.setWidth(i == 3 ? 58 : 50, forSegment: i) }   // 枠に収まる幅
        holdRow = row(L("押す時間", "Hold"), holdField, "ms")
        swipeRow = row(L("かける時間", "Duration"), swipeField, "ms")
        waitRow = row(L("次まで", "Then wait"), waitField, L("ms 待つ", "ms"))
        for f in [holdField, swipeField, waitField] { f.action = #selector(actionFieldChanged) }
        // プリセット (名前をつけた丸の配置と設定)
        presetPopup.controlSize = .small
        presetPopup.font = .systemFont(ofSize: 11)
        presetPopup.autoenablesItems = false
        presetPopup.menu?.delegate = self
        let pl = NSTextField(labelWithString: L("プリセット", "Preset"))
        pl.font = .systemFont(ofSize: 11)
        pl.alignment = .right
        pl.widthAnchor.constraint(equalToConstant: 56).isActive = true
        presetPopup.widthAnchor.constraint(equalToConstant: 150).isActive = true
        let pRow = NSStackView(views: [pl, presetPopup])
        pRow.spacing = 4
        // 理由を一時的に出す行 (開始できなかった・止まったときだけ。数秒で消える)
        msgLabel.font = .systemFont(ofSize: 10)
        msgLabel.textColor = Palette.neutral
        msgLabel.preferredMaxLayoutWidth = 200
        msgLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        msgLabel.isHidden = true
        dirPopup.addItems(withTitles: directions.map { $0.0 } + [L("自由 (終点をドラッグ)", "Free (drag endpoint)")])
        dirPopup.controlSize = .small
        dirPopup.font = .systemFont(ofSize: 11)
        dirPopup.target = self
        dirPopup.action = #selector(swipeGeometryChanged)
        let dl = NSTextField(labelWithString: L("方向", "Direction"))
        dl.font = .systemFont(ofSize: 11)
        dl.alignment = .right
        dl.widthAnchor.constraint(equalToConstant: 56).isActive = true
        dirRow = NSStackView(views: [dl, dirPopup])
        dirRow.spacing = 4
        distRow = row(L("距離", "Distance"), distField, "pt")
        distField.action = #selector(swipeGeometryChanged)
        let sep = NSBox()
        sep.boxType = .separator
        sep.widthAnchor.constraint(equalToConstant: 200).isActive = true
        let stack = NSStackView(views: [
            top,
            row(L("繰り返し", "Repeat"), roundsField, L("回", "times")),
            row(L("間隔", "Interval"), intervalField, "ms"),
            row(L("安全上限", "Safety cap"), capField, L("回", "actions")),
            row(L("開始待ち", "Start delay"), delayField, L("秒", "s")),
            row(L("時間制限", "Time limit"), limitField, L("分 (0=なし)", "min (0=off)")),
            { () -> NSStackView in
                let l = NSTextField(labelWithString: L("送り方", "Input"))
                l.alignment = .right
                l.font = .systemFont(ofSize: 11)
                l.widthAnchor.constraint(equalToConstant: 56).isActive = true
                let r = NSStackView(views: [l, modePopup])
                r.spacing = 4
                return r
            }(),
            pRow,
            sep,
            tRow, kindSeg, holdRow, swipeRow, dirRow, distRow, waitRow,
            msgLabel,
        ])
        settingsStack = stack
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        makeBoard(settingsPanel, stack)
        settingsPanel.setContentSize(stack.fittingSize)
    }

    @objc func toggleSettings() { goNormal() }

    @objc func goMini() {
        settingsPanel.orderOut(nil)
        panel.orderFrontRegardless()
        UserDefaults.standard.set(true, forKey: "mini")
    }

    @objc func goNormal() {
        panel.orderOut(nil)
        settingsPanel.makeKeyAndOrderFront(nil)
        settingsPanel.makeFirstResponder(nil)   // 数字の欄に入力カーソルを置かない (Space がすぐ使える)
        UserDefaults.standard.set(false, forKey: "mini")
    }

    /// 状態は文字で出さず、開始ボタンの色と小さな数字、マウスを乗せたときの説明で示す
    func setStatus(_ s: String) {
        statusLabel.stringValue = s
        let short: String
        switch state {
        case .running, .paused: short = "\(done)"
        case .countdown: short = "…"
        case .idle: short = ""
        }
        for l in [runLabel, miniLabel] { l.stringValue = short; l.toolTip = s }
        let active = state != .idle
        let running = state == .running || state == .countdown
        // 実行中は ▶ が白い一時停止ボタンに変わる (一時停止中は緑の ▶ = 押せば再開)
        for b in playButtons {
            b.image = NSImage(systemSymbolName: running ? "pause.fill" : "play.fill",
                              accessibilityDescription: running ? L("一時停止", "Pause") : (state == .paused ? L("再開", "Resume") : L("開始", "Start")))
            b.contentTintColor = running ? Palette.neutral : Palette.go
            b.toolTip = running ? L("一時停止", "Pause") : (state == .paused ? L("再開", "Resume") : s)
        }
        // 停止: 止まっているときは灰、動いている(一時停止中も含む)ときだけ赤
        for b in stopButtons { b.contentTintColor = active ? Palette.halt : Palette.muted }
        // 実行中だけ、板の縁が細く緑に光る
        for b in boards { b.layer?.borderColor = (state == .running ? Palette.go : NSColor.clear).cgColor }
        for l in [runLabel, miniLabel] { l.textColor = Palette.neutral }
        statusItem?.button?.contentTintColor = state == .running ? Palette.go : nil
        statusItem?.button?.toolTip = "TapAside: \(s)"
        // 開始できなかった・止まった理由だけ、詳細表示の下に数秒出す (普段は何も出さない)
        let quiet = [L("待機中", "Idle"), L("実行中", "Running")].contains(s) || s.hasPrefix(L("実行中", "Running")) || state == .countdown || state == .running
        msgWork?.cancel()
        if quiet {
            if !msgLabel.isHidden { msgLabel.isHidden = true; refitSettings() }
        } else {
            msgLabel.stringValue = s
            msgLabel.isHidden = false
            refitSettings()
            let w = DispatchWorkItem { [weak self] in
                guard let self, !self.msgLabel.isHidden else { return }
                self.msgLabel.isHidden = true
                self.refitSettings()
            }
            msgWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: w)
        }
    }

    /// 「3,000」「３０００」のような入力も数として読む
    func intOf(_ f: NSTextField) -> Int {
        let t = f.stringValue.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? f.stringValue
        let s = t.filter { $0 != "," && !$0.isWhitespace }
        if s.isEmpty { return 0 }   // 空欄は 0 (時間制限なし など)
        guard s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return -1 }
        return Int(s) ?? -1
    }

    func numbers() -> (rounds: Int, interval: Int, cap: Int) {
        (max(0, intOf(roundsField)), intOf(intervalField), intOf(capField))
    }

    /// 丸の数 × 繰り返し (あふれたら Int.max)
    func totalFor(_ rounds: Int) -> Int {
        let r = rounds.multipliedReportingOverflow(by: circles.count)
        return r.overflow ? Int.max : r.partialValue
    }

    func updateSummary() {
        let n = numbers()
        let t = totalFor(n.rounds)
        let perRound = circles.reduce(0.0) { acc, c in
            var ms = Double(max(n.interval, minIntervalMs))
            if c.kind == .longPress { ms = max(ms, Double(c.holdMs) + 20) }
            if c.kind.hasVector { ms = max(ms, Double(c.swipeMs) + 30) }
            return acc + ms + Double(c.waitMs)
        }
        let secs = perRound * Double(n.rounds) / 1000
        let secsStr = String(format: "%.1f", secs)
        summaryLabel.stringValue = L("丸\(circles.count)個 × \(n.rounds)回 = \(t)動作 (約\(secsStr)秒)", "\(circles.count) circles × \(n.rounds) = \(t) actions (~\(secsStr)s)")
    }

    @objc func fieldChanged() { updateSummary(); save() }

    // MARK: 丸の管理
    func rectOf(_ w: [String: Any]) -> CGRect? {
        guard let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
        return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
    }

    /// 点 p (CG座標) の真下にある、ほかのアプリの普通のウインドウ (いちばん手前)
    func windowUnder(_ p: CGPoint) -> Target? {
        let me = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for w in list {
            guard let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let r = rectOf(w), r.contains(p) else { continue }
            return Target(pid: pid, wid: w[kCGWindowNumber as String] as? Int ?? 0, rect: r)
        }
        return nil
    }

    /// ウインドウの今の位置。閉じた・隠れた (画面にない) なら nil
    func currentRect(wid: Int) -> CGRect? {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(wid)) as? [[String: Any]] ?? []
        guard let w = info.first, (w[kCGWindowIsOnscreen as String] as? Bool) == true else { return nil }
        return rectOf(w)
    }

    func distinctTargets() -> [Target] {
        var seen = Set<Int>()
        return circles.compactMap { $0.target }.filter { seen.insert($0.wid).inserted }
    }

    // MARK: 丸の選択と動作の設定
    func select(_ c: CircleWindow) {
        selected = c
        refreshSelectionUI()
    }

    @objc func selectFromPopup() {
        let i = targetPopup.indexOfSelectedItem
        if circles.indices.contains(i) { select(circles[i]) }
    }

    @objc func kindChanged() {
        guard let c = selected, let k = ActionKind(rawValue: kindSeg.selectedSegment) else { return }
        setKind(c, k)
        save()
        refreshSelectionUI()
    }

    @objc func actionFieldChanged() {
        guard let c = selected else { return }
        let h = intOf(holdField)
        if h >= 0 { c.holdMs = min(max(50, h), BG.maxGestureMs) }
        let sw = intOf(swipeField)
        if sw >= 0 { c.swipeMs = min(max(50, sw), BG.maxGestureMs) }
        let w = intOf(waitField)
        if w >= 0 { c.waitMs = min(max(0, w), maxWaitMs) }
        updateSummary()
        save()
    }

    func setKind(_ c: CircleWindow, _ k: ActionKind, end: NSPoint? = nil) {
        c.kind = k
        if k.hasVector {
            if c.endMarker == nil {
                if let e = end { c.swipeVec = CGVector(dx: e.x - c.centerNS.x, dy: e.y - c.centerNS.y) }
                let m = EndMarkerWindow(center: NSPoint(x: c.centerNS.x + c.swipeVec.dx, y: c.centerNS.y + c.swipeVec.dy),
                                        number: c.circle.number)
                m.delegate = self
                m.orderFrontRegardless()
                c.endMarker = m
            }
            if c.arrow == nil { c.arrow = ArrowWindow() }
            updateArrow(c)
            c.arrow?.orderFrontRegardless()
        } else {
            c.endMarker?.orderOut(nil)
            c.endMarker = nil
            c.arrow?.orderOut(nil)
            c.arrow = nil
        }
    }

    func updateArrow(_ c: CircleWindow) {
        guard let a = c.arrow, let m = c.endMarker else { return }
        a.place(from: c.centerNS, to: m.centerNS)
    }

    func refreshSelectionUI() {
        if let s = selected, !circles.contains(where: { $0 === s }) { selected = nil }
        if selected == nil { selected = circles.last }
        circles.forEach { $0.circle.selected = ($0 === selected) }
        targetPopup.removeAllItems()
        targetPopup.addItems(withTitles: circles.indices.map { L("丸 \($0 + 1)", "Circle \($0 + 1)") })
        let editable = selected != nil && (state == .idle || state == .paused)
        targetPopup.isEnabled = editable
        kindSeg.isEnabled = editable
        holdField.isEnabled = editable
        swipeField.isEnabled = editable
        waitField.isEnabled = editable
        dirPopup.isEnabled = editable
        distField.isEnabled = editable
        if let s = selected, let i = circles.firstIndex(where: { $0 === s }) {
            targetPopup.selectItem(at: i)
            kindSeg.selectedSegment = s.kind.rawValue
            holdField.integerValue = s.holdMs
            swipeField.integerValue = s.swipeMs
            waitField.integerValue = s.waitMs
            let v = s.swipeVec
            let len = hypot(v.dx, v.dy)
            distField.integerValue = Int(len.rounded())
            // 8方向のどれかにぴったり合えばそれを、合わなければ「自由」を表示
            let idx = directions.firstIndex { d in
                let dl = hypot(d.1, d.2)
                return len > 0 && abs(v.dx / len - d.1 / dl) < 0.01 && abs(v.dy / len - d.2 / dl) < 0.01
            }
            dirPopup.selectItem(at: idx ?? directions.count)
        } else {
            kindSeg.selectedSegment = -1
        }
        holdRow.isHidden = selected?.kind != .longPress
        waitRow.isHidden = selected == nil
        swipeRow.isHidden = !(selected?.kind.hasVector ?? false)
        dirRow.isHidden = !(selected?.kind.hasVector ?? false)
        distRow.isHidden = !(selected?.kind.hasVector ?? false)
        refitSettings()
    }

    func refitSettings() {
        guard let st = settingsStack else { return }
        let top = settingsPanel.frame.maxY
        settingsPanel.setContentSize(st.fittingSize)
        settingsPanel.setFrameTopLeftPoint(NSPoint(x: settingsPanel.frame.minX, y: top))
    }

    @objc func addPoint() {
        let f = NSScreen.main?.visibleFrame ?? .zero
        var center = NSPoint(x: f.midX, y: f.midY)
        center.x += CGFloat(circles.count % 5) * 24
        center.y -= CGFloat(circles.count % 5) * 24
        let old = circles.count
        let c = makeCircle(at: center)
        select(c)   // 追加した丸はタップ。選んだ状態にする
        anchorCircle(c)
        syncObservers()
        if state == .paused { rebase(from: old) }
        save()
    }

    @discardableResult
    func makeCircle(at center: NSPoint) -> CircleWindow {
        let w = CircleWindow(center: center, number: circles.count + 1)
        w.delegate = self
        w.circle.onSelect = { [weak self, weak w] in
            guard let self, let w, self.state == .idle || self.state == .paused else { return }
            self.select(w)
        }
        w.orderFrontRegardless()
        circles.append(w)
        updateSummary()
        return w
    }

    @objc func removeLast() {
        guard state == .idle || state == .paused, !circles.isEmpty else { return }
        let old = circles.count
        let i = selected.flatMap { s in circles.firstIndex(where: { $0 === s }) } ?? circles.count - 1
        let w = circles.remove(at: i)
        if state == .paused { rebase(from: old) }
        w.orderOut(nil)
        w.endMarker?.orderOut(nil)
        w.arrow?.orderOut(nil)
        selected = nil
        // 番号を詰め直す
        for (n, c) in circles.enumerated() {
            c.circle.number = n + 1
            c.endMarker?.marker.number = n + 1
            c.endMarker?.marker.needsDisplay = true
        }
        updateSummary()
        refreshSelectionUI()
        save()
    }

    @objc func clearAll() {
        guard state == .idle || state == .paused else { return }
        let old = circles.count
        circles.forEach { $0.orderOut(nil); $0.endMarker?.orderOut(nil); $0.arrow?.orderOut(nil) }
        circles.removeAll()
        if state == .paused { rebase(from: old) }
        updateSummary()
        refreshSelectionUI()
        save()
    }

    func windowDidMove(_ notification: Notification) {
        let o = notification.object as AnyObject
        if let c = circles.first(where: { $0 === o }) {
            // 窓に合わせて自分で動かした分は覚え直さない。あなたが動かしたときだけ、窓のどこかを覚え直す
            if !c.isFollowing && (state == .idle || state == .paused) { scheduleReanchor(c) }
            // 丸を動かしたら、スワイプの終点も同じ向き・距離のままついていく
            if let m = c.endMarker {
                let want = NSPoint(x: c.centerNS.x + c.swipeVec.dx, y: c.centerNS.y + c.swipeVec.dy)
                if hypot(m.centerNS.x - want.x, m.centerNS.y - want.y) > 0.5 {
                    m.setFrameOrigin(NSPoint(x: want.x - 14, y: want.y - 14))
                }
            }
            updateArrow(c)
            save()
        } else if let c = circles.first(where: { $0.endMarker === o }), let m = c.endMarker {
            // 終点をドラッグしたら、向きと距離をそこから決め直す
            c.swipeVec = CGVector(dx: m.centerNS.x - c.centerNS.x, dy: m.centerNS.y - c.centerNS.y)
            updateArrow(c)
            if c === selected { refreshSelectionUI() }
            save()
        }
    }

    /// 方向・距離の欄を変えたら、終点をその位置へ動かす
    @objc func swipeGeometryChanged() {
        guard let c = selected, c.kind.hasVector else { return }
        let i = dirPopup.indexOfSelectedItem
        let dist = CGFloat(max(10, intOf(distField)))
        if directions.indices.contains(i) {
            let d = directions[i]
            let l = hypot(d.1, d.2)
            c.swipeVec = CGVector(dx: d.1 / l * dist, dy: d.2 / l * dist)
        } else {
            // 「自由」: 今の向きのまま距離だけ変える
            let l = max(0.001, hypot(c.swipeVec.dx, c.swipeVec.dy))
            c.swipeVec = CGVector(dx: c.swipeVec.dx / l * dist, dy: c.swipeVec.dy / l * dist)
        }
        if let m = c.endMarker {
            m.setFrameOrigin(NSPoint(x: c.centerNS.x + c.swipeVec.dx - 14, y: c.centerNS.y + c.swipeVec.dy - 14))
        }
        updateArrow(c)
        save()
    }

    // MARK: 窓にくっつける
    var reanchorPending: [CircleWindow] = []
    var reanchorWork: DispatchWorkItem?
    var followPending = false
    var observers: [pid_t: AXObserver] = [:]

    /// あなたが丸を動かし終えたら (動きが 0.25 秒止まったら)、どの窓のどこにあるかを覚え直す
    func scheduleReanchor(_ c: CircleWindow) {
        if !reanchorPending.contains(where: { $0 === c }) { reanchorPending.append(c) }
        reanchorWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.presetName != nil { self.rebuildPresetPopup() }
            self.reanchorPending.forEach { if self.circles.contains($0) { self.anchorCircle($0) } }
            self.reanchorPending.removeAll()
            self.syncObservers()
            self.save()
        }
        reanchorWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    func flushReanchor() {
        reanchorWork?.cancel()
        reanchorWork = nil
        guard !reanchorPending.isEmpty else { return }
        reanchorPending.forEach { if circles.contains($0) { anchorCircle($0) } }
        reanchorPending.removeAll()
        syncObservers()
    }

    /// 丸をくっつけた窓が画面にあって、丸がその中にあれば、その窓を押す先にする
    func anchoredTarget(_ c: CircleWindow) -> Target? {
        guard let a = c.anchor,
              let w = (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(a.wid)) as? [[String: Any]])?.first,
              (w[kCGWindowIsOnscreen as String] as? Bool) == true,
              let pid = w[kCGWindowOwnerPID as String] as? Int32, let r = rectOf(w), r.contains(toCG(c.centerNS))
        else { return nil }
        return Target(pid: pid, wid: a.wid, rect: r)
    }

    func anchorCircle(_ c: CircleWindow) {
        let p = toCG(c.centerNS)
        guard let t = windowUnder(p), let b = NSRunningApplication(processIdentifier: t.pid)?.bundleIdentifier else {
            c.anchor = nil      // 窓の上にない丸は画面の位置のまま
            return
        }
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(t.wid)) as? [[String: Any]] ?? []
        let title = info.first?[kCGWindowName as String] as? String ?? ""
        c.anchor = Anchor(bundle: b, wid: t.wid, title: title, dx: p.x - t.rect.minX, dy: p.y - t.rect.minY,
                          w: t.rect.width, h: t.rect.height)
    }

    /// 窓の移動の知らせはまとめて受ける (ドラッグ中は大量に来るので 1/30 秒ごと)
    func scheduleFollow() {
        guard !followPending else { return }
        followPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.033) { [weak self] in
            self?.followPending = false
            self?.followWindows()
        }
    }

    /// くっつけた窓の今の位置・大きさに合わせて丸を動かす (窓が見えないときは動かさない)
    func followWindows() {
        let anchored = circles.filter { $0.anchor != nil }
        guard !anchored.isEmpty else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for c in anchored {
            guard var a = c.anchor else { continue }
            var hit = list.first { ($0[kCGWindowNumber as String] as? Int) == a.wid }
            if hit == nil {   // 窓を開き直した・アプリを起動し直したときは、同じアプリの窓を探す
                if a.wid > 0,
                   let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(a.wid)) as? [[String: Any]],
                   !info.isEmpty { continue }
                let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: a.bundle).map(\.processIdentifier))
                let cands = list.filter {
                    pids.contains($0[kCGWindowOwnerPID as String] as? Int32 ?? -1) && ($0[kCGWindowLayer as String] as? Int) == 0
                }
                hit = cands.first { !a.title.isEmpty && ($0[kCGWindowName as String] as? String) == a.title } ?? (cands.count == 1 ? cands.first : nil)
            }
            guard let w = hit, let r = rectOf(w), let wid = w[kCGWindowNumber as String] as? Int else { continue }
            a.wid = wid
            c.anchor = a
            if c.target?.wid == wid { c.target?.rect = r }
            let want = toNS(a.center(in: r))
            if hypot(want.x - c.centerNS.x, want.y - c.centerNS.y) > 0.5 {
                c.isFollowing = true
                c.setFrameOrigin(NSPoint(x: want.x - circleSize / 2, y: want.y - circleSize / 2))
                c.isFollowing = false
            }
        }
    }

    /// くっつけたアプリだけ、窓の移動を知らせてもらう
    func syncObservers() {
        var want = Set<pid_t>()
        for c in circles {
            guard let a = c.anchor else { continue }
            NSRunningApplication.runningApplications(withBundleIdentifier: a.bundle)
                .filter { !$0.isTerminated }
                .forEach { want.insert($0.processIdentifier) }
        }
        for (pid, o) in observers where !want.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            observers[pid] = nil
        }
        let ref = Unmanaged.passUnretained(self).toOpaque()
        for pid in want where observers[pid] == nil {
            var obs: AXObserver?
            guard AXObserverCreate(pid, axWindowCallback, &obs) == .success, let o = obs else { continue }
            let app = AXUIElementCreateApplication(pid)
            var added = false
            for n in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowCreatedNotification,
                      kAXWindowDeminiaturizedNotification] {
                if AXObserverAddNotification(o, app, n as CFString, ref) == .success { added = true }
            }
            guard added else { continue }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            observers[pid] = o
        }
    }

    // MARK: 保存 (今の状態 = 1つの設定。プリセットも同じ形で保存する)
    func pointDict(_ c: CircleWindow) -> [String: Any] {
        var m: [String: Any] = ["x": Double(c.centerNS.x), "y": Double(c.centerNS.y), "kind": c.kind.rawValue,
                                "hold": c.holdMs, "swipe": c.swipeMs, "wait": c.waitMs]
        if let e = c.endMarker { m["ex"] = Double(e.centerNS.x); m["ey"] = Double(e.centerNS.y) }
        if let a = c.anchor {
            m["anchor"] = ["bundle": a.bundle, "wid": a.wid, "title": a.title, "dx": Double(a.dx), "dy": Double(a.dy),
                           "w": Double(a.w), "h": Double(a.h)] as [String: Any]
        }
        return m
    }

    func currentConfig() -> [String: Any] {
        ["points": circles.map(pointDict), "rounds": intOf(roundsField), "interval": intOf(intervalField),
         "cap": intOf(capField), "delay": delayField.doubleValue, "mode": modePopup.indexOfSelectedItem,
         "limit": intOf(limitField)]
    }

    func save() {
        let d = UserDefaults.standard
        for (k, v) in currentConfig() { d.set(v, forKey: k) }
    }

    func load() {
        let d = UserDefaults.standard
        var cfg: [String: Any] = [:]
        for k in ["points", "rounds", "interval", "cap", "delay", "mode", "limit"] { cfg[k] = d.object(forKey: k) }
        apply(cfg)
    }

    /// 設定を画面に反映する (今の丸は全部片付けてから置き直す)
    func apply(_ cfg: [String: Any]) {
        flushReanchor()
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        circles.forEach { $0.orderOut(nil); $0.endMarker?.orderOut(nil); $0.arrow?.orderOut(nil) }
        circles.removeAll()
        selected = nil
        if let v = num(cfg["rounds"]) { roundsField.integerValue = Int(v) }
        if let v = num(cfg["interval"]) { intervalField.integerValue = Int(v) }
        if let v = num(cfg["cap"]) { capField.integerValue = Int(v) }
        if let v = num(cfg["delay"]) { delayField.doubleValue = v }
        limitField.integerValue = Int(num(cfg["limit"]) ?? 0)
        modePopup.selectItem(at: min(max(0, Int(num(cfg["mode"]) ?? 0)), 1))
        for item in cfg["points"] as? [Any] ?? [] {
            if let p = item as? [Double], p.count == 2 {          // いちばん古い形式 (位置だけ)
                makeCircle(at: NSPoint(x: p[0], y: p[1]))
            } else if let m = item as? [String: Any], let x = num(m["x"]), let y = num(m["y"]) {
                let c = makeCircle(at: NSPoint(x: x, y: y))
                c.holdMs = min(max(50, Int(num(m["hold"]) ?? 500)), BG.maxGestureMs)
                c.swipeMs = min(max(50, Int(num(m["swipe"]) ?? 300)), BG.maxGestureMs)
                c.waitMs = min(max(0, Int(num(m["wait"]) ?? 0)), maxWaitMs)
                if let a = m["anchor"] as? [String: Any], let b = a["bundle"] as? String {
                    c.anchor = Anchor(bundle: b, wid: Int(num(a["wid"]) ?? 0), title: a["title"] as? String ?? "",
                                      dx: num(a["dx"]) ?? 0, dy: num(a["dy"]) ?? 0, w: num(a["w"]) ?? 0, h: num(a["h"]) ?? 0)
                }
                var end: NSPoint?
                if let ex = num(m["ex"]), let ey = num(m["ey"]) { end = NSPoint(x: ex, y: ey) }
                setKind(c, ActionKind(rawValue: Int(num(m["kind"]) ?? 0)) ?? .tap, end: end)
            }
        }
        updateSummary()
        refreshSelectionUI()
        syncObservers()
        followWindows()
    }

    // MARK: 開始・停止
    @objc func startPressed() {
        switch state {
        case .running: pause(); return
        case .paused: resume(); return
        case .countdown: stop(L("停止しました", "Stopped")); return
        case .idle: break
        }
        settingsPanel.makeFirstResponder(nil) // 入力中の値を確定
        updateSummary()
        save()

        guard AXIsProcessTrusted() else {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(opts)
            _ = CGRequestPostEventAccess()
            setStatus(L("許可が必要です", "Permission required"))
            return
        }
        let n = numbers()
        let mins = intOf(limitField)
        guard !circles.isEmpty else { return refuse(L("丸を1つ以上置いてください", "Add at least 1 circle")) }
        guard (1...maxRounds).contains(n.rounds) else { return refuse(L("繰り返しは 1〜\(maxRounds) 回にしてください", "Repeat must be 1–\(maxRounds)")) }
        guard (minIntervalMs...maxIntervalMs).contains(n.interval) else { return refuse(L("間隔は \(minIntervalMs)〜\(maxIntervalMs) ms にしてください", "Interval must be \(minIntervalMs)–\(maxIntervalMs) ms")) }
        guard n.cap >= 1, n.cap <= hardCapMax else { return refuse(L("安全上限は 1〜\(hardCapMax) にしてください", "Safety cap must be 1–\(hardCapMax)")) }
        guard (0...maxLimitMin).contains(mins) else { return refuse(L("時間制限は 0〜\(maxLimitMin) 分にしてください", "Time limit must be 0–\(maxLimitMin) min")) }
        let t = totalFor(n.rounds)
        guard t <= n.cap else { return refuse(L("合計 \(t) 回が安全上限 \(n.cap) 回を超えています", "Total \(t) actions exceeds safety cap \(n.cap)")) }
        if let err = resolveTargets() { return refuse(err) }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        total = t
        done = 0
        lastPos = nil
        state = .countdown
        escKey.set(true)
        setEditing(false)
        setCirclesMovable(false)
        let delay = max(0, delayField.doubleValue)
        if delay <= 0 {
            beginTapping(interval: n.interval)
            return
        }
        let delayStr = String(format: "%.1f", delay)
        setStatus(L("\(delayStr) 秒後に開始… (Esc で中止)", "Starting in \(delayStr)s… (Esc to cancel)"))
        countdownTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.beginTapping(interval: n.interval)
        }
    }

    /// 実行中は macOS の省電力 (App Nap / タイマーの間引き) を止める
    func beginRunActivity() {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical, .idleSystemSleepDisabled], reason: L("TapAside 実行中", "TapAside running"))
        }
    }
    /// 時間制限: 動作の合間を待たずに、時間になったら止める
    func scheduleLimitTimer() {
        limitTimer?.invalidate()
        limitTimer = nil
        guard let d = runDeadline else { return }
        limitTimer = Timer.scheduledTimer(withTimeInterval: max(0, d.timeIntervalSinceNow), repeats: false) { [weak self] _ in
            guard let self, self.state == .running else { return }
            self.stop(L("停止: 設定した時間になりました (\(self.done) 回)", "Stopped: time limit reached (\(self.done) actions)"), notify: true)
        }
    }

    func beginTapping(interval: Int) {
        prepareTargets()
        runInterval = interval
        LauncherWatch.start()
        // 実行中は macOS の省電力 (App Nap / タイマーの間引き) を止める。
        // これが無いと、ほかのアプリで文字を打っている間などに TapAside が後回しにされ、タップが止まる。
        beginRunActivity()
        let mins = intOf(limitField)
        runDeadline = mins > 0 ? Date().addingTimeInterval(Double(mins) * 60) : nil
        scheduleLimitTimer()
        runElapsed = 0
        runSegmentStart = Date()
        state = .running
        setStatus(L("実行中", "Running"))   // ボタンを一時停止 (灰) に切り替える。タップ中は数字だけ更新
        cachedAt = 0
        runToken += 1
        scheduleNext(after: 0, token: runToken)
    }

    /// 1つ動作を終えるごとに次を予約する (長押し・スワイプの長さに合わせて間を空けられる)
    func scheduleNext(after seconds: Double, token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.runToken == token, self.state != .idle else { return }
            let next = self.tick()
            self.scheduleNext(after: next, token: token)
        }
    }

    /// 1回分の動作をして、次までの秒数を返す
    func tick() -> Double {
        guard state == .running else { return 0.05 }   // 一時停止中は待つだけ
        // 全部済んだら止める。最後の動作の時間が過ぎてからここに来るので、最後のタップやスワイプは打ち切られない
        if done >= total { stop(L("完了: \(done) 回", "Done: \(done) actions"), notify: true); return 0 }
        if let d = runDeadline, Date() >= d {
            stop(L("停止: 設定した時間になりました (\(done) 回)", "Stopped: time limit reached (\(done) actions)"), notify: true)
            return 0
        }
        // あなたが本物のマウスボタンを押している間 (ウインドウのドラッグ中など) は送らない。
        // 合成のクリックが WindowServer に届くと、進行中のドラッグがそこで打ち切られるため。
        // (合成したクリックは、ユーザーのドラッグを打ち切ってしまうため)
        let mode = modePopup.indexOfSelectedItem
        if mode == 0, CGEventSource.buttonState(.hidSystemState, button: .left)
            || CGEventSource.buttonState(.hidSystemState, button: .right) { return 0.02 }
        // アプリ一覧 (Apps)・Spotlight などが開いている間は送らない。クリックを感じるとすぐ閉じてしまうため
        if checkSystemOverlay() { return 0.1 }
        let idx = done % circles.count
        let c = circles[idx]
        // ウインドウ一覧の取得は重いので、押す先の確認は約1秒ごとにまとめて行う
        let now = DispatchTime.now().uptimeNanoseconds
        if now - cachedAt > 1_000_000_000 {
            cachedAt = now
            followWindows()
            var fresh: [Int: CGRect] = [:]
            for t in distinctTargets() {
                guard let r = currentRect(wid: t.wid) else {
                    stop(L("停止: 対象のウインドウが閉じました", "Stopped: target window closed"), notify: true)
                    return 0
                }
                fresh[t.wid] = r
                // iPhone ミラーリングが切れていたら止める (窓は開いたまま「接続が中断されました」になるため)
                if Mirroring.isMirroring(t.pid), let msg = Mirroring.disconnectedText(pid: t.pid) {
                    stop(L("停止: iPhone ミラーリングが切れました (\(msg))", "Stopped: iPhone Mirroring disconnected (\(msg))"), notify: true)
                    NSSound(named: "Basso")?.play()
                    return 0
                }
                // ほかのアプリを使っている間も「入力を受ける窓」扱いに保つ (前面にはしない)
                if mode != 1 { BG.focus(pid: t.pid, wid: t.wid) }
            }
            for cc in circles { if let w = cc.target?.wid, let r = fresh[w] { cc.target?.rect = r } }
        }
        let p = toCG(c.centerNS)
        guard let t = c.target, t.rect.contains(p) else {
            stop(L("停止: 丸 \(idx + 1) が対象のウインドウの外です", "Stopped: Circle \(idx + 1) is outside target window"), notify: true)
            return 0
        }
        var next = Double(runInterval) / 1000
        var ok = true
        switch c.kind {
        case .tap:
            if mode == 1 { BG.clickWarp(at: p, intervalMs: runInterval) }
            else { ok = BG.click(pid: t.pid, windowID: t.wid, windowRect: t.rect, at: p, intervalMs: runInterval) }
        case .longPress:
            next = max(next, Double(c.holdMs) / 1000 + 0.02)
            if mode == 1 { BG.longPressWarp(at: p, holdMs: c.holdMs) }
            else { ok = BG.longPress(pid: t.pid, wid: t.wid, rect: t.rect, at: p, holdMs: c.holdMs) }
        case .swipe, .scroll:
            let e = c.endMarker.map { toCG($0.centerNS) } ?? p
            guard t.rect.contains(e) else {
                stop(L("停止: 丸 \(idx + 1) の終点が対象のウインドウの外です", "Stopped: Circle \(idx + 1) endpoint is outside target window"), notify: true)
                return 0
            }
            next = max(next, Double(c.swipeMs) / 1000 + 0.03)
            c.arrow?.play(durationMs: c.swipeMs)   // 点が矢印をなぞる (スワイプを送っている様子)
            if c.kind == .scroll {
                // スクロール: 2本指スクロールとして送る (ブラウザや一覧を読み進める。ドラッグだと文字の選択になる)
                if mode == 1 { BG.scrollWarp(from: p, to: e, durationMs: c.swipeMs) }
                else { ok = BG.scroll(pid: t.pid, wid: t.wid, rect: t.rect, from: p, to: e, durationMs: c.swipeMs) }
            } else if mode == 1 { BG.swipeWarp(from: p, to: e, durationMs: c.swipeMs) }
            else { ok = BG.swipe(pid: t.pid, wid: t.wid, rect: t.rect, from: p, to: e, durationMs: c.swipeMs) }
        }
        guard ok else {
            stop(L("停止: バックグラウンドで操作を送れませんでした", "Stopped: failed to send background event"), notify: true)
            return 0
        }
        next += Double(c.waitMs) / 1000
        lastPos = p
        done += 1
        if runInterval >= 50 {   // 速いときは光らせない (描き直しを減らす)
            c.circle.flash = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { c.circle.flash = false }
        }
        let n = "\(done)"
        runLabel.stringValue = n
        miniLabel.stringValue = n
        return next
    }

    /// Dock より上に出る一時的な画面 (アプリ一覧・Spotlight・コントロールセンターなど) が出ているか。
    /// メニューバー (Window Server) と TapAside 自身の窓は数えない。1回 0.3ms ほど
    /// 一時的な画面を最後に見た時刻。開く途中で一瞬一覧から消えることがあるので、消えてから 0.5 秒は待ち続ける
    var overlaySeenAt: Date?
    var systemPids: [pid_t: Bool] = [:]
    func checkSystemOverlay() -> Bool {
        if LauncherWatch.recentlyLaunched(within: 1.0) { return true }
        if overlayWindowPresent() { overlaySeenAt = Date(); return true }
        if let t = overlaySeenAt, Date().timeIntervalSince(t) < 0.5 { return true }
        return false
    }

    func overlayWindowPresent() -> Bool {
        let me = ProcessInfo.processInfo.processIdentifier
        // 注意: .excludeDesktopElements を付けるとアプリ一覧 (Siri の窓) が一覧から消えるので付けない
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for w in list {
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            if layer <= 0 { break }   // 手前 (層が高い) から並ぶので、普通の窓まで来たら終わり
            guard layer > Int(CGWindowLevelForKey(.dockWindow)), layer < 1000,
                  let pid = w[kCGWindowOwnerPID as String] as? Int32, pid != me,
                  (w[kCGWindowOwnerName as String] as? String) != "Window Server",
                  let r = rectOf(w), r.width > 200, r.height > 100 else { continue }
            // macOS 自身の画面 (アプリ一覧・Spotlight など) だけ。ほかのアプリの浮き窓では止まらない
            if systemPids[pid] == nil {
                let b = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                let path = NSRunningApplication(processIdentifier: pid)?.executableURL?.path ?? ""
                systemPids[pid] = b.hasPrefix("com.apple.") || path.hasPrefix("/System/")
            }
            if systemPids[pid] == true { return true }
        }
        return false
    }

    /// 丸ごとに、真下にあるアプリのウインドウを押す先として決める。問題があればその説明を返す
    func resolveTargets() -> String? {
        flushReanchor()
        followWindows()   // 窓を開き直した・アプリを起動し直したときは、まず同じ窓を探し直す
        for (i, c) in circles.enumerated() {
            // くっつけた窓があればそれを押す (ほかの窓の後ろに隠れていても、その窓に送る)
            let t: Target
            if c.anchor != nil {
                guard let a = anchoredTarget(c) else {
                    return L("丸 \(i + 1) をくっつけた窓が見つかりません (隠れているか閉じています)。丸を置き直してください", "Circle \(i + 1): its window was not found (hidden or closed). Place the circle again")
                }
                t = a
            } else {
                guard let u = windowUnder(toCG(c.centerNS)) else {
                    return L("丸 \(i + 1) の下にアプリのウインドウがありません", "No app window under Circle \(i + 1)")
                }
                t = u
            }
            if c.kind.hasVector, let e = c.endMarker, !t.rect.contains(toCG(e.centerNS)) {
                return L("丸 \(i + 1) の終点が同じウインドウの外です", "Circle \(i + 1) endpoint is outside the same window")
            }
            c.target = t
            if c.anchor?.wid != t.wid { anchorCircle(c) }
        }
        syncObservers()
        return nil
    }

    func prepareTargets() {
        cachedAt = 0
        guard modePopup.indexOfSelectedItem != 1 else { return }
        for t in distinctTargets() {
            BG.focus(pid: t.pid, wid: t.wid)
            BG.primer(pid: t.pid, wid: t.wid)
        }
    }

    /// 丸と終点をドラッグできるようにする / 実行中はクリックを素通しさせる
    func setCirclesMovable(_ on: Bool) {
        circles.forEach {
            $0.ignoresMouseEvents = !on; $0.circle.dim = !on
            $0.endMarker?.ignoresMouseEvents = !on; $0.endMarker?.marker.dim = !on
        }
    }

    /// 一時停止中に丸の数が変わったら、済んだ周回と周回内の位置を保ったまま合計を数え直す
    func rebase(from old: Int) {
        let new = circles.count
        let rounds = max(1, intOf(roundsField))
        if old > 0 { done = (done / old) * new + min(done % old, new) }
        total = totalFor(rounds)
        setStatus(L("一時停止中 \(done) / \(total)", "Paused \(done) / \(total)"))
    }

    /// 一時停止: 丸と終点を動かせる・動作の設定も変えられる・丸の追加と削除もできる
    func pause() {
        state = .paused
        BG.cancelAll()
        LauncherWatch.stop()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        limitTimer?.invalidate()
        limitTimer = nil
        if let st = runSegmentStart { runElapsed += Date().timeIntervalSince(st) }   // 一時停止中は時間を数えない
        runSegmentStart = nil
        runDeadline = nil
        setCirclesMovable(true)
        editButtons.forEach { $0.isEnabled = true; $0.alphaValue = 1 }
        setRunFieldsEditable(true)     // 回数・間隔・上限・時間制限・送り方も変えられる
        refreshSelectionUI()
        setStatus(L("一時停止中 \(done) / \(total)", "Paused \(done) / \(total)"))
    }

    /// 再開: 丸を動かしていたら押す先を決め直してから続ける
    func resume() {
        settingsPanel.makeFirstResponder(nil)   // 入力中の値を確定
        let n = numbers()
        let mins = intOf(limitField)
        let newTotal = totalFor(n.rounds)
        var problem: String? = nil
        if circles.isEmpty { problem = L("丸を1つ以上置いてください", "Add at least 1 circle") }
        else if !(1...maxRounds).contains(n.rounds) { problem = L("繰り返しは 1〜\(maxRounds) 回にしてください", "Repeat must be 1–\(maxRounds)") }
        else if !(minIntervalMs...maxIntervalMs).contains(n.interval) { problem = L("間隔は \(minIntervalMs)〜\(maxIntervalMs) ms にしてください", "Interval must be \(minIntervalMs)–\(maxIntervalMs) ms") }
        else if n.cap < 1 || n.cap > hardCapMax { problem = L("安全上限は 1〜\(hardCapMax) にしてください", "Safety cap must be 1–\(hardCapMax)") }
        else if !(0...maxLimitMin).contains(mins) { problem = L("時間制限は 0〜\(maxLimitMin) 分にしてください", "Time limit must be 0–\(maxLimitMin) min") }
        else if newTotal > n.cap { problem = L("合計 \(newTotal) 回が安全上限 \(n.cap) 回を超えています", "Total \(newTotal) actions exceeds safety cap \(n.cap)") }
        else if done >= newTotal { problem = L("その回数はもう済んでいます (\(done) 回済み)", "Target count already reached (\(done) done)") }
        else if mins > 0 && runElapsed >= Double(mins) * 60 { problem = L("時間制限 \(mins) 分はもう過ぎています", "Time limit of \(mins) min already passed") }
        if let err = problem ?? resolveTargets() {
            NSSound.beep()
            setStatus(err)          // 一時停止のまま (ボタンのヒントに理由が出る)
            return
        }
        prepareTargets()
        LauncherWatch.start()
        beginRunActivity()
        setCirclesMovable(false)
        editButtons.forEach { $0.isEnabled = false; $0.alphaValue = 0.3 }
        setRunFieldsEditable(false)
        // 一時停止中に変えた値で続ける
        total = newTotal
        runInterval = n.interval
        runDeadline = mins > 0 ? Date().addingTimeInterval(Double(mins) * 60 - runElapsed) : nil
        scheduleLimitTimer()
        runSegmentStart = Date()
        save()
        state = .running
        refreshSelectionUI()
        setStatus(L("実行中 \(done) / \(total)", "Running \(done) / \(total)"))
    }

    /// 開始できないとき: 音と、理由を数秒表示
    func refuse(_ why: String) {
        NSSound.beep()
        setStatus(why)
    }

    // MARK: 通知 (完了・異常で止まったときだけ。自分で止めたときは出さない)
    func notifyUser(_ message: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { st in
            guard st.authorizationStatus == .authorized || st.authorizationStatus == .provisional else { return }
            let c = UNMutableNotificationContent()
            c.title = "TapAside"
            c.body = message
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    // MARK: プリセット
    var presets: [String: [String: Any]] {
        get { UserDefaults.standard.dictionary(forKey: "presets") as? [String: [String: Any]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "presets") }
    }

    /// プリセットの一覧を menu に並べる (詳細表示のボタンとメニューバーで共通)
    func fillPresetItems(_ menu: NSMenu) {
        let names = presets.keys.sorted()
        for n in names {
            let i = NSMenuItem(title: n, action: #selector(loadPreset(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = n
            i.state = n == presetName ? .on : .off
            i.isEnabled = state == .idle
            menu.addItem(i)
        }
        if !names.isEmpty { menu.addItem(.separator()) }
        let save = NSMenuItem(title: L("今の丸と設定を保存…", "Save current setup…"), action: #selector(savePresetAs), keyEquivalent: "")
        save.target = self
        save.isEnabled = state == .idle
        menu.addItem(save)
        if let cur = presetName, presets[cur] != nil {
            let over = NSMenuItem(title: L("「\(cur)」に上書き保存", "Overwrite '\(cur)'"), action: #selector(overwritePreset), keyEquivalent: "")
            over.target = self
            over.isEnabled = state == .idle
            menu.addItem(over)
            let del = NSMenuItem(title: L("「\(cur)」を削除…", "Delete '\(cur)'…"), action: #selector(deletePreset), keyEquivalent: "")
            del.target = self
            del.isEnabled = state == .idle
            menu.addItem(del)
        }
    }

    func rebuildPresetPopup() {
        guard let m = presetPopup.menu else { return }
        m.removeAllItems()
        let title = NSMenuItem(title: presetName.flatMap { presets[$0] != nil ? $0 : nil } ?? L("なし", "None"), action: nil, keyEquivalent: "")
        m.addItem(title)      // pull-down の1つ目はボタンの表示
        fillPresetItems(m)
    }

    @objc func loadPreset(_ sender: NSMenuItem) {
        guard state == .idle, let n = sender.representedObject as? String, let cfg = presets[n] else { return }
        apply(cfg)
        presetName = n
        save()
        rebuildPresetPopup()
    }

    /// 前面に出して名前を聞く (Space で実行が始まらないよう、聞いている間はホットキーを止める)
    func ask(_ title: String, text: String, defaultName: String?) -> String? {
        modalOpen = true
        spaceKey.set(false)
        let prev = NSWorkspace.shared.frontmostApplication
        defer { modalOpen = false; if prev?.bundleIdentifier != Bundle.main.bundleIdentifier { prev?.activate() } }
        NSApp.activate(ignoringOtherApps: true)   // 名前の入力にはキーボードが要るので、この間だけ前に出る
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: L("保存", "Save"))
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        let f = NSTextField(string: defaultName ?? "")
        f.frame = NSRect(x: 0, y: 0, width: 220, height: 22)
        a.accessoryView = f
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let n = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? nil : n
    }

    @objc func savePresetAs() {
        guard state == .idle else { return }
        flushReanchor()
        settingsPanel.makeFirstResponder(nil)
        guard let n = ask(L("プリセットとして保存", "Save as Preset"), text: L("今の丸の配置と設定に名前をつけます。", "Name the current circles and settings."), defaultName: presetName) else { return }
        if presets[n] != nil, !confirm(L("「\(n)」はもうあります。上書きしますか？", "'\(n)' already exists. Overwrite?"), button: L("上書き", "Overwrite")) { return }
        presets[n] = currentConfig()
        presetName = n
        rebuildPresetPopup()
    }

    @objc func overwritePreset() {
        guard state == .idle else { return }
        flushReanchor()
        guard let n = presetName else { return }
        settingsPanel.makeFirstResponder(nil)
        presets[n] = currentConfig()
        rebuildPresetPopup()
    }

    @objc func deletePreset() {
        guard state == .idle else { return }
        guard let n = presetName, confirm(L("プリセット「\(n)」を削除しますか？", "Delete preset '\(n)'?"), button: L("削除", "Delete")) else { return }
        presets[n] = nil
        presetName = nil
        rebuildPresetPopup()
    }

    func confirm(_ text: String, button: String) -> Bool {
        modalOpen = true
        spaceKey.set(false)
        let prev = NSWorkspace.shared.frontmostApplication
        defer { modalOpen = false; if prev?.bundleIdentifier != Bundle.main.bundleIdentifier { prev?.activate() } }
        NSApp.activate(ignoringOtherApps: true)   // 名前の入力にはキーボードが要るので、この間だけ前に出る
        let a = NSAlert()
        a.messageText = text
        a.addButton(withTitle: button)
        a.addButton(withTitle: L("キャンセル", "Cancel"))
        return a.runModal() == .alertFirstButtonReturn
    }

    // MARK: メニューバー
    func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let img = NSImage(systemSymbolName: "hand.tap", accessibilityDescription: "TapAside")
        img?.isTemplate = true
        item.button?.image = img
        let m = NSMenu()
        m.delegate = self
        item.menu = m
        statusItem = item
    }

    @objc func showFull() { goNormal() }
    @objc func showMini() { goMini() }

    @objc func quitApp() {
        flushReanchor()
        stop(L("終了", "Quit"))
        save()
        NSApp.terminate(nil)
    }

    @objc func stopPressed() { stop(L("停止しました (\(done) / \(total))", "Stopped (\(done) / \(total))")) }

    func stop(_ message: String, notify: Bool = false) {
        BG.cancelAll()
        escKey.set(false)
        LauncherWatch.stop()
        limitTimer?.invalidate()
        limitTimer = nil
        runDeadline = nil
        runSegmentStart = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        guard state != .idle else { return }
        state = .idle
        runToken += 1
        countdownTimer?.invalidate()
        countdownTimer = nil
        timer?.cancel()
        timer = nil
        setCirclesMovable(true)
        circles.forEach { $0.circle.flash = false }
        setEditing(true)
        setStatus(message)
        NSSound.beep()
        if notify { notifyUser(message) }
    }

    /// 実行の数字 (開始待ちとプリセット以外)。一時停止中も変えられる
    func setRunFieldsEditable(_ on: Bool) {
        [roundsField, intervalField, capField, limitField].forEach { $0.isEnabled = on }
        modePopup.isEnabled = on
    }

    func setEditing(_ on: Bool) {
        editButtons.forEach { $0.isEnabled = on; $0.alphaValue = on ? 1 : 0.3 }
        [roundsField, intervalField, capField, delayField, limitField].forEach { $0.isEnabled = on }
        modePopup.isEnabled = on
        presetPopup.isEnabled = on
        refreshSelectionUI()
    }

    // MARK: Esc で停止
    func installKeyMonitors() {
        if let l = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            if e.keyCode == 53, let self, self.state != .idle { self.stop(L("停止: Esc", "Stopped: Esc")); return nil }
            return e
        }) { keyMonitors.append(l) }
    }
}

extension Controller: NSMenuDelegate {
    /// メニューを開いたときだけ中身を作る (普段は何もしない)
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === presetPopup.menu { rebuildPresetPopup(); return }
        guard menu === statusItem?.menu else { return }
        menu.removeAllItems()
        func add(_ t: String, _ s: Selector, enabled: Bool = true) {
            let i = NSMenuItem(title: t, action: s, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled
            menu.addItem(i)
        }
        menu.autoenablesItems = false
        let startTitle = state == .running || state == .countdown ? L("一時停止", "Pause") : (state == .paused ? L("再開", "Resume") : L("開始", "Start"))
        add(startTitle, #selector(startPressed))
        add(L("停止", "Stop"), #selector(stopPressed), enabled: state != .idle)
        menu.addItem(.separator())
        let pm = NSMenu()
        pm.autoenablesItems = false
        fillPresetItems(pm)
        let pi = NSMenuItem(title: L("プリセット", "Preset"), action: nil, keyEquivalent: "")
        pi.submenu = pm
        menu.addItem(pi)
        menu.addItem(.separator())
        add(L("詳細表示", "Expanded view"), #selector(showFull))
        add(L("最小表示", "Compact view"), #selector(showMini))
        menu.addItem(.separator())
        add(L("TapAside を終了", "Quit TapAside"), #selector(quitApp))
    }
}

extension Controller: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        let o = obj.object as AnyObject
        if o === holdField || o === swipeField || o === waitField { actionFieldChanged() }
        else if o === distField { swipeGeometryChanged() }
        else { updateSummary() }
    }
}

// MARK: - App
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var controller: Controller!
    /// TapAside が前面でも通知を出す
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound])
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        menu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: L("TapAside を終了", "Quit TapAside"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        menu.addItem(editItem)
        let editMenu = NSMenu(title: L("編集", "Edit"))
        editMenu.addItem(withTitle: L("カット", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: L("コピー", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: L("ペースト", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: L("すべて選択", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        NSApp.mainMenu = menu

        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(opts)
        }
        // クリックを送る権限を要求(これでアクセシビリティの一覧に TapAside が載る)
        if !CGPreflightPostEventAccess() { _ = CGRequestPostEventAccess() }
        UNUserNotificationCenter.current().delegate = self
        controller = Controller()
        BG.gate = { [weak c = controller] in !(c?.checkSystemOverlay() ?? false) }   // アプリ一覧などの一時的な画面が出ている間は押さない
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        guard let c = controller, c.state == .idle else { return }
        if AXIsProcessTrusted(), c.statusLabel.stringValue == L("許可が必要です", "Permission required") { c.setStatus(L("待機中", "Idle")) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

let app = NSApplication.shared
/// アプリ一覧 (Apps) が開く合図を早めにつかむ。
/// 一覧は、画面に出ている間か出る直前 (数十ms) に別の窓へクリックが届くと閉じてしまう。
/// 一覧を開くと、窓が出る約 80ms 前に Apps (com.apple.apps.launcher) のプロセスが 10〜20ms だけ動くので、
/// それを 2ms ごとに見張り、見えたらしばらくタップを待たせる (1回 約4µs。実行中だけ動かす)
enum LauncherWatch {
    private static var lock = os_unfair_lock()
    private static var lastSeen: TimeInterval = 0
    private static var running = false
    private static var generation = 0
    static func start() {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        guard !running else { return }
        running = true; generation += 1
        let gen = generation
        let t = Thread {
            while true {
                os_unfair_lock_lock(&lock); let go = running && generation == gen; os_unfair_lock_unlock(&lock)
                if !go { break }
                if !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.apps.launcher").isEmpty {
                    let now = Date().timeIntervalSinceReferenceDate
                    os_unfair_lock_lock(&lock); lastSeen = now; os_unfair_lock_unlock(&lock)
                }
                usleep(2000)
            }
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
    static func stop() {
        os_unfair_lock_lock(&lock); running = false; os_unfair_lock_unlock(&lock)
    }
    static func recentlyLaunched(within s: TimeInterval) -> Bool {
        os_unfair_lock_lock(&lock); let t = lastSeen; os_unfair_lock_unlock(&lock)
        return Date().timeIntervalSinceReferenceDate - t < s
    }
}

let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // Dock に出さず、前面アプリにならない (操作はメニューバーと浮き窓)
app.run()
