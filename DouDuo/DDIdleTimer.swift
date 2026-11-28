import UIKit

/// 自动锁屏的总开关（观看期间不让系统息屏）。
///
/// iOS 只会替系统自己接管的播放关掉自动锁屏：Safari 里的 `<video>`、全屏的 `AVPlayerViewController`。
/// DouDuo 的画面是 libVLC 直接画在 UIView 上的，没有任何系统组件管这件事，
/// 所以挂着看直播时到点就黑屏——声音还在，因为 AVAudioSession 是 playback 类别。
///
/// 这里用引用计数而不是直接赋 `isIdleTimerDisabled = true`：
/// 同时活着的播放器不止一只（直播预加载的下一间、推荐流预热的直播卡），
/// 其中一只停播就把开关复位，会把正在看的那一路一起带上。
///
/// 另外两条兜底，都是实测里开关会被「悄悄复位」的场景：
/// - App 切后台再回来（来电、通知中心、下拉控制中心），系统不保证这个位还留着；
/// - 长时间挂着不动，某些系统弹窗 / 屏幕截图 / 锁屏预览之后也会被清掉。
/// 所以除了开关自身，还有一个 20 秒的心跳，把「有人要看」这件事重新写回去。
@MainActor
final class DDIdleTimer {
    static let shared = DDIdleTimer()

    private var holders: Set<ObjectIdentifier> = []
    private var watchdog: Timer?
    private var foregroundObserver: NSObjectProtocol?

    private init() {
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in DDIdleTimer.shared.reassert() }
        }
    }

    /// 声明「我这只播放器正在给用户看，别息屏」。同一个持有者重复调用无副作用。
    func hold(_ owner: AnyObject) {
        guard holders.insert(ObjectIdentifier(owner)).inserted else { return }
        apply()
    }

    func release(id: ObjectIdentifier) {
        guard holders.remove(id) != nil else { return }
        apply()
    }

    func release(_ owner: AnyObject) {
        release(id: ObjectIdentifier(owner))
    }

    /// 兜底：退出登录、整页销毁时清空，避免有实例没走 deinit 时一直常亮。
    func releaseAll() {
        guard !holders.isEmpty else { return }
        holders.removeAll()
        apply()
    }

    /// 有人看着的时候，把开关重新写一遍（系统会在切前后台、锁屏预览后把它清成 false）。
    func reassert() {
        guard !holders.isEmpty else {
            stopWatchdog()
            return
        }
        if !UIApplication.shared.isIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    private func apply() {
        let want = !holders.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != want {
            UIApplication.shared.isIdleTimerDisabled = want
        }
        if want { startWatchdog() } else { stopWatchdog() }
    }

    private func startWatchdog() {
        guard watchdog == nil else { return }
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.reassert() }
        }
        // .common：滑动列表、手势跟踪时也照跑（默认模式在滚动时会被暂停）
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }
}
