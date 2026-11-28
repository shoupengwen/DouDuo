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
@MainActor
final class DDIdleTimer {
    static let shared = DDIdleTimer()
    private var holders: Set<ObjectIdentifier> = []
    private init() {}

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

    private func apply() {
        let want = !holders.isEmpty
        guard UIApplication.shared.isIdleTimerDisabled != want else { return }
        UIApplication.shared.isIdleTimerDisabled = want
    }
}
