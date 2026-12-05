import SwiftUI

/// 推荐流新增内容的开关（设置 → 推荐与内容），默认都开。
enum DYFeedExtras {
    /// 推荐流里插入直播间
    static let liveKey = "douyin_feed_live_v1"
    /// 视频上的商品胶囊（小黄车）
    static let productKey = "douyin_feed_product_v1"
    /// 推荐里显示广告（默认开，和官方一样；关掉后推荐里不再出现广告）
    static let adKey = "douyin_feed_ads_v1"
    /// 推荐竖屏混排（每 10 条约 7 条竖屏、3 条横屏）；关掉 = 完全按抖音推荐原顺序
    static let portraitMixKey = "douyin_feed_portrait_mix_v1"
    /// 跳过超过 N 秒的推荐视频（网页推荐横屏长视频多）；0 = 不限
    static let maxDurationKey = "douyin_feed_max_duration_v1"
    static var liveEnabled: Bool { UserDefaults.standard.object(forKey: liveKey) as? Bool ?? true }
    static var portraitMixEnabled: Bool { UserDefaults.standard.object(forKey: portraitMixKey) as? Bool ?? true }
    static var maxDuration: Int { UserDefaults.standard.object(forKey: maxDurationKey) as? Int ?? 120 }
}

/// 清屏按钮（独立玻璃圆钮），供直播间使用：与视频页 / 推荐里直播卡的右侧胶囊列落位一致（贴右、抬到底部操作区上方）。
/// 两处尺寸统一由 `DDMediaRail` 提供，图标 21.6pt、按钮框 34；这里保留 44 圆钮是因为直播间没有整条侧栏做底板。
struct DDCleanScreenButton: View {
    let fg: Color
    var diameter: CGFloat = 44
    /// 图标尺寸：默认等于视频页 / 直播卡胶囊列里那颗（DDMediaRail.cleanGlyph(27) = 21.6）
    var glyph: CGFloat = 21.6
    var identifier: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "eye.slash")
                .font(.system(size: glyph, weight: .regular))
                .foregroundStyle(fg)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("清屏")
        .accessibilityIdentifier(identifier)
    }
}

extension DYAweme.FeedLive {
    var room: DYLiveRoom {
        DYLiveRoom(id: roomID, webRid: webRid, title: title, owner: owner, avatar: avatar, cover: cover,
                   viewers: viewers, hls: hls, flv: flv, portrait: portrait, def: def,
                   ownerSec: ownerSec, ownerUID: ownerUID, ownerFollow: ownerFollow)
    }
}

/// 推荐流里的直播间
/// 刷到就直接放直播画面（静音跟随全局），没出画前先铺封面；下方居中一颗「点击进入直播间」，
/// 左下角「直播中」+ 主播名 + 标题。点按钮 / 点画面进入完整直播间（弹幕、商品都在那边）。
/// 只有当前页拉流，滑走即停，不占后台带宽。
struct DYFeedLivePage: View {
    let item: DYAweme
    let live: DYAweme.FeedLive
    let isCurrent: Bool
    let insets: EdgeInsets
    let onEnter: (DYLiveRoom) -> Void
    /// 「不感兴趣」：和视频页同一个回调（从推荐流里去掉这一条）
    var onDislike: (() -> Void)? = nil
    var onToast: ((String) -> Void)? = nil
    @StateObject private var player = VLCPlayerController()
    @State private var started = false
    @State private var sourceIndex = 0
    @State private var failed = false
    /// 极省档下用户点过「播放直播」：本次停留期允许连（划走复位）
    @State private var liveArmed = false
    /// 变成当前条的时刻：记「视频划到直播 → 直播出画」等了多久（DDFEEDLIVE firstframe）
    @State private var shownAt: CFTimeInterval = 0
    /// 从预热拿来的那一路（有值时用它，不用自己的 player）
    @State private var warm: DYFeedLiveWarm.Handle?
    @AppStorage("douyin_muted_v1") private var muted = false
    /// 铺满：和直播间 / 视频页共用同一个偏好键（进房、卡片、短视频三处一起变）
    @AppStorage("douduo_live_fill_v1") private var fillScreen = true
    /// 界面模式：简洁 / 极简 的视频页没有底部进度条，整列会贴得更低，这里跟着走
    @AppStorage(DDChromeMode.key) private var chromeModeRaw = DDChromeMode.classic.rawValue
    private var chromeMode: DDChromeMode { DDChromeMode(rawValue: chromeModeRaw) ?? .classic }
    /// 正在跑的「把音量拉回来」循环：撤权 / 离开时必须取消（以前划走后它还会把直播声音拉回来 = 回响）
    @State private var restoreTask: Task<Void, Never>?
    /// 环境光跟视频共用设置（关 / 亮 / 中 / 暗 / 很暗）
    @AppStorage(DYVideoAmbient.key) private var ambientLevel = DYVideoAmbient.defaultLevel
    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme
    /// 推荐流 / 直播频道里的沉浸：由外层 feed 统一管理，和短视频共用同一个开关
    @Environment(\.duoCleanScreen) private var cleanScreen
    @Environment(\.duoCleanScreenToggle) private var toggleCleanScreen
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    /// 横屏矮屏：胶囊行距 / 内边距收紧，和视频页同一套量法
    private var short: Bool { vSize == .compact }

    private var room: DYLiveRoom { live.room }
    private var fg: Color { theme.media.onMedia.color(for: scheme) }

    var body: some View {
        ZStack {
            Color.black
            if isCurrent {
                GeometryReader { g in
                    let mode: ContentMode = live.portrait == (g.size.height >= g.size.width) ? .fill : .fit
                    // 不再先闪一张预截画面：划动时就提前连上了，直接出直播
                    if let cover = live.cover, let url = URL(string: cover) {
                        CachedAsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: mode) }
                            placeholder: { Color.black }
                            .frame(width: g.size.width, height: g.size.height).clipped()
                    }
                }
                .allowsHitTesting(false)
            }
            // 极省档：直播不自动连，先等用户点一下（一分钟直播 10~30MB，比刷视频费得多）
            if isCurrent, !started, !failed, !DYStream.autoPlayLive {
                VStack(spacing: 8) {
                    Button {
                        liveArmed = true
                        start()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "play.fill")
                            Text("点按播放直播")
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(fg)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(.black.opacity(0.42), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("douyin.feed.live.play")
                    Text("已关闭极省档直播自动播放")
                        .font(.caption2)
                        .foregroundStyle(fg.opacity(0.75))
                }
            }
            // 环境光：画面没铺满（横屏直播 / 竖屏直播在折叠屏外屏）时四周跟着画面颜色变，同视频页
            if isCurrent, ambientLevel > 0 {
                DYLiveAmbientBackdrop(controller: warm?.controller ?? player, active: isCurrent,
                                      dim: DYVideoAmbient.dim, fillWidth: fillScreen)
                    .id(warm?.roomID ?? "cold")
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("douyin.feed.live.ambient")
            }
            if isCurrent {
                // 预热过（上一条时已在后台连上）就用那一路，划到就有画面；否则现连
                DYFeedLiveVideo(controller: warm?.controller ?? player, warmView: warm?.view,
                                portrait: live.portrait, fillWidth: fillScreen) {
                    guard shownAt > 0 else { return }
                    DYLiveModel.log("DDFEEDLIVE firstframe room=\(live.roomID.suffix(6)) wait=\(Int((CACurrentMediaTime() - shownAt) * 1000))ms src=\(sourceIndex) warm=\(warm != nil)")
                    shownAt = 0
                }
                .id(warm?.roomID ?? "cold")
            }
            // 同抖音 App：「点击进入直播间」放在下方居中、紧挨左下信息上面，不挡画面中间
            VStack(spacing: 14) {
                Spacer()
                enterButton
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 6) {
                    Text("直播中")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(fg)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 3).fill(theme.status.danger.color(for: scheme)))
                    // 同普通视频左下角：@博主名 + 标题（两行），字号 / 颜色跟视频页一致
                    Text("@" + live.owner).font(.headline.weight(.bold)).foregroundStyle(fg).lineLimit(1)
                    Text(live.title.isEmpty ? "\(live.owner) 正在直播" : live.title)
                        .font(.subheadline).foregroundStyle(fg.opacity(0.9))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("douyin.feed.live.title")
                }
                .themeShadow(.mediaLabel)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, DDMediaRail.textLeading)
                // 留出右侧整条操作列（胶囊 54 + 右边距 12）再放 14 余量，文案不会压到胶囊
                .padding(.trailing, DDMediaRail.trailing + DDMediaRail.columnWidth + 14)
            }
            // 与视频页左下文案同一基线：底边内边距走同一个公式
            .padding(.bottom, DDMediaRail.textBottom(safeBottom: insets.bottom))
            // 沉浸：直播卡上的「点击进入直播间」、主播名、标题一起收起来，只留画面
            .opacity(cleanScreen ? 0 : 1)
            .allowsHitTesting(!cleanScreen)
            .animation(.easeInOut(duration: 0.2), value: cleanScreen)
            // 右侧操作列：和视频页同一套结构（竖向玻璃胶囊 + 下方「更多」圆钮），
            // 底边锚点也走同一个公式，所以从视频划到直播卡时整列原地不动。
            if isCurrent, !cleanScreen {
                VStack {
                    Spacer()
                    HStack(spacing: 0) {
                        Spacer()
                        railColumn
                    }
                    .padding(.trailing, DDMediaRail.trailing)
                    .padding(.bottom, DDMediaRail.railColumnBottom(safeBottom: insets.bottom,
                                                                  usesRail: chromeMode.usesRail))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        // 清屏时点任意处先恢复界面；平时才是进直播间
        .onTapGesture {
            if cleanScreen {
                withAnimation(.easeInOut(duration: 0.2)) { toggleCleanScreen?() }
            } else {
                enter()
            }
        }
        .ignoresSafeArea()
        .onAppear { if isCurrent { startIfAllowed() } }
        .onChange(of: isCurrent) { _, cur in cur ? startIfAllowed() : stop() }
        // 上划回桌面 / 下拉控制中心那一刻就静音：等到退到后台再停播，退出动画期间声音还在响
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            guard started else { return }
            restoreTask?.cancel(); restoreTask = nil
            DYFeedLiveWarm.silenceNow(warm?.controller ?? player)
            DYLiveModel.log("DDFEEDLIVE resign-mute room=\(live.roomID.suffix(6))")
        }
        // 只是下拉了控制中心又回来（没进后台、没停播）：把声音还回来
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            guard started, isCurrent, !muted else { return }
            unmuteSoon(warm?.controller ?? player)
        }
        // 出声权由分页器统一交接（DDAudioFloor）：抬手撤权立刻静音；只有明确的回弹 / 取消才把声音还回来
        .onReceive(NotificationCenter.default.publisher(for: DDAudioFloor.changed)) { note in
            guard started, !DYFeedLiveWarm.plain else { return }
            let phase = note.userInfo?["phase"] as? String
            let to = note.userInfo?["to"] as? String
            // 撤权点名到这一间，或权被提交 / 还给了别的页：立刻静音（不等 isCurrent 变 false）
            if (phase == DDAudioFloor.Phase.revoke.rawValue && !DDAudioFloor.may(item.id))
                || (phase != DDAudioFloor.Phase.revoke.rawValue && to != item.id && isCurrent) {
                restoreTask?.cancel(); restoreTask = nil
                DYFeedLiveWarm.silenceNow(warm?.controller ?? player)
                DYLiveModel.log("DDLIVEAUDIO lift-mute room=\(live.roomID.suffix(6))")
                DDAudioFloor.noteRevoked(item.id, engine: "vlc-live")
            } else if phase == DDAudioFloor.Phase.cancel.rawValue, to == item.id,
                      isCurrent, !muted, let t = DDAudioFloor.token(item.id) {
                DYLiveModel.log("DDLIVEAUDIO bounce-unmute room=\(live.roomID.suffix(6)) ep=\(t.epoch)")
                restoreVolume(warm?.controller ?? player, token: t)
            }
        }
        .onChange(of: muted) { _, m in
            let c = warm?.controller ?? player
            if m {
                restoreTask?.cancel(); restoreTask = nil
                c.outputMuted = true; c.mediaPlayer.audio?.isMuted = true
            } else if started, isCurrent, DYFeedLiveWarm.plain {
                c.outputMuted = false
                c.mediaPlayer.audio?.isMuted = false
                c.mediaPlayer.audio?.volume = 100
            } else if started, isCurrent, let t = DDAudioFloor.token(item.id) {
                c.outputMuted = false
                restoreVolume(c, token: t)
            }
        }

        .onDisappear { stop() }
        .accessibilityIdentifier("douyin.feed.live")
    }

    /// 右侧操作列：和视频页同构——一根竖向玻璃胶囊（铺满 / 清屏）+ 下方独立「更多」圆钮。
    /// 直播没有点赞 / 评论 / 收藏接口，这三项缺省；放进来的项与视频页同名同尺寸同落位，
    /// 所以从视频划到直播卡，胶囊、「更多」、清屏键都不会跳位。
    private var railColumn: some View {
        VStack(spacing: theme.media.actionGroupSpacing) {
            capsule
            moreButton
        }
        .frame(width: DDMediaRail.columnWidth)
    }

    private var capsule: some View {
        VStack(spacing: DDMediaRail.spacing(short: short)) {
            railIcon(identifier: "douyin.feed.live.fill",
                     label: fillScreen ? "还原画面" : "铺满全屏") {
                fillScreen.toggle()
                onToast?(fillScreen ? "铺满：开" : "完整画面")
            } glyph: {
                DYFitCornerGlyph(inward: !fillScreen)
                    .stroke(fg, style: StrokeStyle(lineWidth: theme.media.actionGlyphStroke, lineCap: .round, lineJoin: .round))
                    .frame(width: theme.media.actionGlyphSize, height: theme.media.actionGlyphSize)
            }
            railIcon(identifier: "douyin.feed.live.clean", label: "清屏") {
                withAnimation(.easeInOut(duration: 0.2)) { toggleCleanScreen?() }
            } glyph: {
                Image(systemName: "eye.slash")
                    .font(.system(size: DDMediaRail.cleanGlyph(theme.media.actionGlyphSize),
                                  weight: .regular, design: .rounded))
                    .foregroundStyle(fg)
            }
        }
        .padding(.vertical, DDMediaRail.verticalPadding(short: short))
        .frame(width: DDMediaRail.width(compact: hSize == .compact))
        .ddMediaGlassCapsule()
        .frame(width: DDMediaRail.columnWidth)
    }

    /// 胶囊里的一颗：图标框 34、无数字行（和视频页 railItem 的无文字项同一套量法）
    private func railIcon<Glyph: View>(identifier: String, label: String,
                                       action: @escaping () -> Void,
                                       @ViewBuilder glyph: () -> Glyph) -> some View {
        Button(action: action) {
            glyph()
                .frame(width: DDMediaRail.itemBox, height: DDMediaRail.itemBox)
                .frame(width: DDMediaRail.width(compact: hSize == .compact),
                       height: DDMediaRail.plainItemHeight, alignment: .top)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    /// 「更多」：和视频页同一颗 50pt 玻璃圆钮（图标 23、列宽 54），菜单里放直播能做的事
    private var moreButton: some View {
        Menu {
            Button { enter() } label: { Label("进入直播间", systemImage: "play.rectangle") }
                .accessibilityIdentifier("douyin.feed.live.enter.menu")
            Button {
                UIPasteboard.general.string = "https://live.douyin.com/\(live.webRid)"
                onToast?("直播链接已复制")
            } label: {
                Label("复制直播链接", systemImage: "link")
            }
            if let onDislike {
                Button(role: .destructive) { onDislike() } label: {
                    Label("不感兴趣", systemImage: "hand.thumbsdown")
                }
                .accessibilityIdentifier("douyin.feed.live.dislike")
            }
            Section {
                Toggle(isOn: $fillScreen) {
                    Label(DYVideoFit.title, systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .accessibilityIdentifier("douyin.feed.live.fit")
                Toggle(isOn: $muted) { Label("静音", systemImage: "speaker.slash") }
                    .accessibilityIdentifier("douyin.feed.live.muted")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: theme.media.moreGlyphSize, weight: .regular, design: .rounded))
                .foregroundStyle(fg)
                .frame(width: 50, height: 50)
                .contentShape(Circle())
                .ddMediaGlassCircle()
                .frame(width: DDMediaRail.columnWidth)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityIdentifier("douyin.feed.live.more")
    }

    private var enterButton: some View {
        Button(action: enter) {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.fill")
                Text(failed ? "直播加载失败，点击进入直播间" : (live.viewers.isEmpty ? "点击进入直播间" : "点击进入直播间 · \(live.viewers)人在看"))
            }
            .font(.subheadline)
            .foregroundStyle(fg)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background(Capsule().fill(.black.opacity(0.28)))
            .overlay(Capsule().stroke(fg.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("douyin.feed.live.enter")
    }

    private func enter() {
        stop()
        DYLiveModel.log("DDFEEDLIVE enter room=\(live.roomID) rid=\(live.webRid)")
        onEnter(room)
    }

    /// 划到这一条时要不要自动连直播：极省档下等用户点一下，其它档位照旧
    private func startIfAllowed() {
        guard DYStream.autoPlayLive || liveArmed else { return }
        start()
    }

    private func start() {
        if warm == nil, let h = DYFeedLiveWarm.shared.take(live.roomID) {
            warm = h
            started = true
            failed = false
            shownAt = CACurrentMediaTime()
            // 划动时才连的那一路：已经停在这一页了，按静音设置直接出声
            if DYFeedLiveWarm.plain {
                h.controller.outputMuted = muted
                h.controller.mediaPlayer.audio?.isMuted = muted
                h.controller.mediaPlayer.audio?.volume = muted ? 0 : 100
            } else {
                let token = muted ? nil : DDAudioFloor.token(item.id)
                h.controller.outputMuted = token == nil
                if token == nil { h.controller.mediaPlayer.audio?.isMuted = true }
                h.controller.mediaPlayer.audio?.volume = token == nil ? 0 : 100
                if let token { noteGranted(h.controller, token: token) }
            }
            h.controller.onError = {
                Task { @MainActor in
                    // 预热那一路断了：丢掉它，走现连
                    guard started, isCurrent, let w = warm else { return }
                    warm = nil; DYFeedLiveWarm.dispose(w); started = false; start()
                }
            }
            DYLiveModel.log("DDFEEDLIVE play room=\(live.roomID) warm=1 title=\(live.title.prefix(20))")
            Self.traceAudio(h.controller, room: live.roomID, tag: "warm")
            // 这一路现在正对着用户：接管自动锁屏（划走时在 stop() 里还回去）
            h.controller.keepsScreenAwake = true
            return
        }
        let sources = room.liveStreams
        guard !sources.isEmpty else { failed = true; return }
        if sourceIndex >= sources.count { sourceIndex = 0 }
        let s = sources[sourceIndex]
        failed = false
        started = true
        // 刚离开 0.6 秒内又划回来：取消还没执行的停播；离开时音量拉到了 0，这里拉回来
        DYFeedLiveWarm.cancelPendingStop(player)
        if DYFeedLiveWarm.plain {
            player.outputMuted = muted
            // 离开 / 退出时静音过（silenceNow 把音量拉到 0），重新开播要拉回来
            if !muted { unmuteSoon(player) }
        } else {
            let token = muted ? nil : DDAudioFloor.token(item.id)
            player.outputMuted = token == nil
            if let token { restoreVolume(player, token: token) }
        }
        player.onError = { [sourceIndex] in
            Task { @MainActor in
                // 当前线路起不来就换下一条（FLV → HLS / 换清晰度），全挂了显示「加载失败」
                guard started, isCurrent else { return }
                if sourceIndex + 1 < sources.count { self.sourceIndex = sourceIndex + 1; start() } else { failed = true }
            }
        }
        if shownAt == 0 { shownAt = CACurrentMediaTime() }
        DYLiveModel.log("DDFEEDLIVE play room=\(live.roomID) q=\(s.quality) flv=\(s.isFLV) title=\(live.title.prefix(20))")
        player.play(url: s.url, headers: DYMedia.liveHeaders, cachingMs: s.cacheMS)
        player.keepsScreenAwake = true
        Self.traceAudio(player, room: live.roomID, tag: "cold")
    }

    /// 划到直播后 3 秒内每 100ms 记一笔音频状态：解出几块音频、播出几块、音轨号、音量、静音。
    /// 用来看「画面有了、声音晚一会」到底卡在哪一步（没解出 / 解出没播 / 播了但音量没起来）。
    private static func traceAudio(_ c: VLCPlayerController, room: String, tag: String) {
        let t0 = CACurrentMediaTime()
        Task { @MainActor [weak c] in
            var last = ""
            var firstPlayed: Int?
            for _ in 0..<30 {
                guard let c else { return }
                let st = c.mediaPlayer.media?.statistics
                let dec = Int(st?.decodedAudio ?? -1), played = Int(st?.playedAudioBuffers ?? -1), lost = Int(st?.lostAudioBuffers ?? -1)
                let a = c.mediaPlayer.audio
                let line = "dec=\(dec) played=\(played) lost=\(lost) track=\(c.mediaPlayer.currentAudioTrackIndex) vol=\(a?.volume ?? -9) mute=\(a?.isMuted == true ? 1 : 0) state=\(c.mediaPlayer.state.rawValue)"
                let ms = Int((CACurrentMediaTime() - t0) * 1000)
                if line != last { DYLiveModel.log("DDLIVEAUDIO \(tag) room=\(room.suffix(6)) +\(ms)ms \(line)"); last = line }
                if firstPlayed == nil, played > 0 { firstPlayed = played }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stop() {
        liveArmed = false
        if shownAt > 0 { DYLiveModel.log("DDFEEDLIVE leave-before-frame room=\(live.roomID.suffix(6)) after=\(Int((CACurrentMediaTime() - shownAt) * 1000))ms"); shownAt = 0 }
        guard started else { return }
        let t0 = CACurrentMediaTime()
        defer { let ms = Int((CACurrentMediaTime() - t0) * 1000); if ms > 8 { DYLiveModel.log("DDFEEDLIVE stop-main=\(ms)ms") } }
        started = false
        restoreTask?.cancel(); restoreTask = nil
        // 这一路不再给用户看：把自动锁屏还回去
        player.keepsScreenAwake = false
        warm?.controller.keepsScreenAwake = false
        // 先静音、0.6 秒后再停播：别跟下一条视频开播撞在同一刻（见 DYFeedLiveWarm.stopDelay）
        if let w = warm { warm = nil; DYFeedLiveWarm.disposeLater(w); return }
        DYFeedLiveWarm.stopLater(player)
    }

    /// 静音过的这一路重新出声：音频输出建好前设音量无效，前 3 秒盯着拉回来（离开 / 退到后台立刻停手）
    private func unmuteSoon(_ c: VLCPlayerController) {
        restoreTask?.cancel()
        c.outputMuted = false
        restoreTask = Task { @MainActor [weak c] in
            for _ in 0..<30 {
                guard !Task.isCancelled, let c, !muted, started, isCurrent,
                      UIApplication.shared.applicationState == .active,
                      c === (warm?.controller ?? player) else { return }
                if let a = c.mediaPlayer.audio {
                    if a.isMuted { a.isMuted = false }
                    if a.volume == 0 { a.volume = 100 }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// 离开时把音量拉到了 0：重新开播后音频输出建好前设音量无效，前 3 秒盯着拉回 100。
    /// 每一轮都校验：出声权令牌（本次切页编号 + 条目）还有效、控制器还是这一页正在用的那只、用户没静音、
    /// 这一页还在播。任何一条不成立立刻停手——不能只看条目 id（同一间直播划走再划回来 id 不变）。
    private func restoreVolume(_ c: VLCPlayerController, token: DDAudioFloor.Token) {
        restoreTask?.cancel()
        noteGranted(c, token: token)
        restoreTask = Task { @MainActor [weak c] in
            for _ in 0..<30 {
                guard !Task.isCancelled, let c, !muted, started, DDAudioFloor.valid(token),
                      c === (warm?.controller ?? player) else { return }
                if let a = c.mediaPlayer.audio {
                    if a.isMuted { a.isMuted = false }   // 离开时静音过（DYFeedLiveWarm.silenceNow）
                    if a.volume == 0 { a.volume = 100 }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// 获权后看「真的在往外送声音」：VLC 已播出的音频块在涨、没静音、音量不为 0（指令下了 ≠ 耳朵听见）
    private func noteGranted(_ c: VLCPlayerController, token: DDAudioFloor.Token) {
        let base = Int(c.mediaPlayer.media?.statistics.playedAudioBuffers ?? 0)
        DDAudioFloor.noteGranted(item.id, engine: "vlc-live") { [weak c] in
            guard let c, let a = c.mediaPlayer.audio, !a.isMuted, a.volume > 0 else { return false }
            return Int(c.mediaPlayer.media?.statistics.playedAudioBuffers ?? 0) > base
        }
    }
}
