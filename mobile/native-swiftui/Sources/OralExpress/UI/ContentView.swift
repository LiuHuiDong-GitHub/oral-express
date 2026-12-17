//  ContentView.swift
//  主界面布局对齐原版 mobile/www-shim/ipad.css 的移动端覆盖层：
//
//   - main.stage 是纵向流式 + 垂直居中，底部固定留 240pt 给麦克风（≈原版 padding-bottom 240px）
//   - 方块间距 gap：手机 18 / iPad 26
//   - 麦克风沉底：iPhone 105.6pt、iPad 142.6pt，并额外上移自身高度 16%
//   - iPhone（<=600）顶栏移到底部避开刘海；iPad（>=700）顶栏在顶部
//   - 英文 手机 30 / iPad 38，中文 手机 18 / iPad 22；听力英文 24、中文 16
//   - 听力：句子在上、纠正在下，iPhone 的纠错整体上移 30pt
//   - 抽屉 iPhone 272 / iPad 320，打开时舞台右移同宽
//   - 听力右下角 60pt 复播按钮（替代键盘 P/A）

import SwiftUI
import UIKit

struct ContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    private func drawerWidth(for size: CGSize) -> CGFloat {
        isPhoneSize(size) ? 272 : (isPadSize(size) ? 320 : 288)
    }
    private func isPhoneSize(_ size: CGSize) -> Bool { size.width <= 600 }
    private func isPadSize(_ size: CGSize) -> Bool { size.width >= 700 }

    /// 听力点击复播区底边：位于麦克风顶部再上移半个按钮高。
    private func replayZoneHeight(h: CGFloat, isPhone: Bool, micBottom: CGFloat, micSize: CGFloat) -> CGFloat {
        let top: CGFloat = isPhone ? 0 : 46   // iPad 顶栏占据了最上方 46pt，点击区避开
        let bottom = h - micBottom - micSize - 24 - micSize * 0.5
        return max(0, bottom - top)
    }

    /// 屏幕安全区（一次性缓存，避免在 body 内实时读取 UIKit 造成 AttributeGraph 更新环）
    @State private var windowInsets: (top: CGFloat, bottom: CGFloat) = (0, 0)

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                Color.paper.ignoresSafeArea()

                stage(size: size)
                    .offset(x: model.showDrawer ? drawerWidth(for: size) : 0)
                    .animation(.easeInOut(duration: 0.28), value: model.showDrawer)
                    .zIndex(20)

                // 顶部云同步状态提示：居中显示，出现后 3 秒自动消失
                if model.cloudHintVisible {
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        Text(model.cloudHintText == "已云同步" ? "☁ 已云同步" : "☁ 未云同步（退出时自动提交）")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(model.cloudHintText == "已云同步"
                                             ? Color(0x166534)
                                             : Color(0x991b1b))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(model.cloudHintText == "已云同步"
                                        ? Color(0x166534).opacity(0.12)
                                        : Color(0x991b1b).opacity(0.12))
                            .clipShape(Capsule())
                        Spacer(minLength: 0)
                    }
                    // iPad 的统计栏在顶部，需要让开一条高度；iPhone 统计栏在底部，直接贴状态栏下方
                    .padding(.top, size.width > 600 ? 44 : 6)
                    .transition(.opacity)
                    .animation(.easeInOut(duration: 0.25), value: model.cloudHintVisible)
                }

                if model.showDrawer {
                    Color.black.opacity(0.2)
                        .frame(width: size.width, height: size.height)
                        .zIndex(19)
                        .onTapGesture { model.showDrawer = false }

                    DrawerView(model: model)
                        .frame(width: drawerWidth(for: size), height: size.height)
                        .background(Color.drawer)
                        .transition(.move(edge: .leading))
                        .zIndex(30)
                }
            }
            .animation(.easeInOut(duration: 0.28), value: model.showDrawer)
            // 原版 #edge-swipe：左边缘 24pt 热区右滑打开抽屉；打开后右往左滑收回
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        if model.showDrawer {
                            if value.translation.width <= -48 { model.showDrawer = false }
                        } else if value.startLocation.x <= 24, value.translation.width >= 48 {
                            model.showDrawer = true
                        }
                    }
            )
        }
        .background(Color.paper)
        .sheet(isPresented: $model.showSetup) {
            SetupView(model: model)
                .interactiveDismissDisabled(true)
        }
        .overlay(alignment: .top) { toastView }
        .overlay { loadingView }
        .overlay { phaseModal }
        .onAppear {
            BootTrace.mark("首帧 onAppear（视图已挂载）")
            AudioService.shared.activateSession()
            AudioService.shared.warmUp()
            model.startAsyncBoot()
            refreshWindowInsets()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                model.handleForeground()
                refreshWindowInsets()
                Task { await model.syncCloudInBackground() }
            } else if newPhase == .inactive || newPhase == .background {
                // .inactive 也要提交：上滑强杀时系统可能只到 inactive，等不到 background
                Task { await model.handleEnterBackground() }
            }
        }
        .onKeyPress { press in handleKeyPress(press) }
    }

    private func refreshWindowInsets() {
        let insets = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first(where: { $0.isKeyWindow })?
            .safeAreaInsets
        windowInsets = (insets?.top ?? 0, insets?.bottom ?? 0)
    }

    // MARK: - 舞台

    private func stage(size: CGSize) -> some View {
        let w = size.width
        let h = size.height
        let isPhone = isPhoneSize(size)
        let isPad = isPadSize(size)
        let isListen = model.phase == .listening
        // 原版 main.stage 的 padding-top：safe-top + 6vh（手机）/ 10vh（iPad），此时已在安全区内
        let topY = h * (isPhone ? 0.06 : 0.10)
        // 麦克风尺寸：iPhone 96→105.6（+10%）、iPad 124→142.6（+15%）
        let micSize: CGFloat = isPhone ? 96 * 1.10 : 124 * 1.15
        // 再上移 1.1 个按钮高度，并额外上移自身高度的 16%；口语/听力共用同一位置
        let micLift: CGFloat = micSize * 0.16
        let micBottom: CGFloat = isPhone ? 108 + micSize * 1.1 : 30 + micSize * 1.1
        let gap: CGFloat = isPhone ? 18 : 26
        // 前 6% 超长中文句：收窄左右边距，让 3 行字号不至于太小、行数也不会过多
        let isSuperLongZh = !isListen && model.isSuperLongOralSentence(model.currentSentence)
        let sideMargin: CGFloat = isSuperLongZh ? 16 : 24
        let contentWidth = min(w - sideMargin * 2, isPad ? 760 : 560)

        return ZStack(alignment: .topLeading) {
            // --- 内容区：在 [topY, h-240] 区间垂直居中（原版 main.stage 的 justify-content: center） ---
            VStack(spacing: gap) {
                if isListen {
                    sentenceSection(isListen: true, isPhone: isPhone, isPad: isPad, textWidth: contentWidth)
                    feedbackSection(isListen: true, isPhone: isPhone)
                        .padding(.top, isPhone ? -30 : 0)
                } else {
                    feedbackSection(isListen: false, isPhone: isPhone)
                    sentenceSection(isListen: false, isPhone: isPhone, isPad: isPad, textWidth: contentWidth)
                }
            }
            .frame(width: contentWidth, height: max(0, h - topY - 240), alignment: .center)
            .offset(x: (w - contentWidth) / 2, y: topY)

            // --- 麦克风沉底 ---
            MicButton(
                size: micSize,
                isRecording: model.isRecording,
                isEnabled: model.currentSentence != nil && !model.isThinking && !model.isWaitingAdvance,
                onPress: { model.startRecordingForPhase() },
                onRelease: { model.stopRecordingForPhase() }
            )
            .frame(width: w)
            .offset(y: h - micBottom - micSize - 24 - micLift)

            VStack(spacing: 0) {
                Text(caption(isListen: isListen))
                    .font(.system(size: isPhone ? 12 : 11))
                    .tracking(isPhone ? 0.5 : 1.8)
                    .foregroundStyle(Color(red: 0.659, green: 0.635, blue: 0.620))

                // En/中 角标仅手机显示（原版 iPad 不显示 mode-badge）
                if isPhone, isListen, model.currentSentence != nil {
                    Text(model.listenMode == "zh" ? "中" : "En")
                        .font(.system(size: 12, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(Color(0x2563EB))
                        .padding(.top, 6)
                }
            }
            .frame(width: w)
            // 交互提示再下移一个文字行高（约 1.35 倍字号）
            .offset(y: h - micBottom - 12 + (isPhone ? 16 : 14) - micLift)

            // --- 听力：整片句子区点一下即复播（原来那个喇叭按钮已移除）---
            if isListen, model.currentSentence != nil {
                Color.clear
                    .contentShape(Rectangle())
                    .frame(width: w, height: replayZoneHeight(h: h, isPhone: isPhone, micBottom: micBottom, micSize: micSize))
                    .offset(y: isPhone ? 0 : 46)
                    .onTapGesture {
                        guard !model.isRecording, !model.isThinking, !model.awaitingNext else { return }
                        model.playCurrentAudio(replay: true)
                    }
                    .accessibilityLabel("点击复播此句英文")
            }

        }
        .frame(width: w, height: h, alignment: .topLeading)
        .overlay(alignment: isPhone ? .bottom : .top) {
            statsBar(isPhone: isPhone)
                .frame(maxWidth: .infinity)
                .background(Color.bar.ignoresSafeArea(edges: isPhone ? .bottom : .top))
                // iPhone：下移到屏幕物理底边，下边距与内边距一致；iPad：贴状态栏下方
                .offset(y: isPhone ? windowInsets.bottom - 1 : 0)
        }
    }

    // MARK: - 顶栏

    private func statsBar(isPhone: Bool) -> some View {
        let s = model.currentUser.map { model.stats($0) } ?? (errors: 0, done: 0, total: AppModel.totalOral, pct: 0.0)
        let pctText = formatPercent(s.pct)

        return HStack(spacing: 8) {
            Button {
                model.showDrawer.toggle()
            } label: {
                Text(model.currentUser.map { String($0.name.prefix(1)) } ?? "口")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.avatarColor(for: model.currentUser?.name ?? "口"))
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 2))
            }
            .accessibilityLabel("用户")

            Spacer(minLength: 0)

            HStack(spacing: 0) {
                statCell("\(s.errors)", "fail", Color(red: 0.937, green: 0.333, blue: 0.314), minWidth: 44)
                statSep()
                statCell("\(s.done)", "pass", Color(red: 0.980, green: 0.800, blue: 0.082), minWidth: 44)
                statSep()
                statCell("\(s.total)", "total", .white, minWidth: 48)
                statSep()
                statCell(pctText, "pass rate", Color(red: 0.376, green: 0.647, blue: 0.980), minWidth: 60)
            }

            Spacer(minLength: 0)

            Color.clear.frame(width: 32)
        }
        .padding(.horizontal, 16)
        // 条高 = 账号头像高度(32) + 头像高度的 2% + 上下各 2pt 内边距，内容垂直居中 → 上下间距一致
        .frame(height: 32 * 1.02 + 4)
    }

    private func formatPercent(_ pct: Double) -> String {
        let raw = String(format: pct >= 10 ? "%.1f" : "%.2f", pct)
        let trimmed = raw.hasSuffix(".0") ? String(raw.dropLast(2)) : raw
        return trimmed + "%"
    }

    private func statSep() -> some View {
        Text("/")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.35))
            .padding(.horizontal, 3)
    }

    private func statCell(_ value: String, _ label: String, _ color: Color, minWidth: CGFloat) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(minWidth: minWidth)
    }

    // MARK: - 反馈区

    private func feedbackSection(isListen: Bool, isPhone: Bool) -> some View {
        VStack(spacing: 4) {
            if model.showMarking, !model.markedSegments.isEmpty {
                MarkedTextRenderer(segments: model.markedSegments,
                                   fontSize: isListen ? 22 : (isPhone ? 16 : 17))
                    .multilineTextAlignment(.center)
            } else if !model.correctionText.isEmpty {
                Text(model.correctionText)
                    // 练习通过后的英文原句：字号比反馈默认大 2 号，用黑色
                    .font(.system(size: model.showingPassedOriginal
                                  ? (isPhone ? 19 : 20)
                                  : (isListen ? 22 : (isPhone ? 16 : 17)),
                                  weight: .medium))
                    .foregroundStyle(model.showingPassedOriginal
                        ? Color.black
                        : (isListen
                            ? Color(red: 0.227, green: 0.216, blue: 0.204)
                            : Color(red: 0.016, green: 0.471, blue: 0.341)))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
            }
            if !model.altsText.isEmpty {
                Text(model.altsText)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(red: 0.471, green: 0.443, blue: 0.424))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
        }
        .frame(minHeight: isListen ? 66 : 52)
        .frame(maxWidth: 640)
    }

    // MARK: - 句子区

    private func sentenceSection(isListen: Bool, isPhone: Bool, isPad: Bool, textWidth: CGFloat) -> some View {
        // 口语阶段的中文原句再小一号（-2pt），听力的中文字号不变
        let primarySize: CGFloat = isListen ? 24 : (isPhone ? 26 : 34)
        let secondarySize: CGFloat = isListen ? 16 : (isPhone ? 18 : 22)
        let maxTextWidth: CGFloat = isPad ? 700 : 560
        // 英文原句是否被遮罩（口语：首次说错前 / 听力：通过前）
        let hideEnglish = model.coversOn
        // 口语中文原句的自适应字号：普通长句最多 2 行、前 6% 超长句最多 3 行且边距收窄
        let superLongZh = model.isSuperLongOralSentence(model.currentSentence)
        let zhMaxLines = isListen ? 6 : (superLongZh ? 3 : 2)
        // 测量必须用「实际可用宽度」：超长句用收窄边距后的宽度，其余受 contentWidth 约束
        let zhWidth = min(maxTextWidth, textWidth)
        let zhText = model.currentSentence?.zhText ?? ""
        let zhFontSize = isListen
            ? secondarySize
            : SentenceFit.fittedFontSize(text: zhText,
                                         base: primarySize,
                                         minSize: primarySize * 0.58,
                                         width: zhWidth - 2,
                                         maxLines: zhMaxLines)

        return VStack(spacing: 0) {
            if isListen {
                // 听力：英文原句在上（主样式），中文在下，未通过前两者都不显示
                if !hideEnglish {
                    Text(model.currentSentence?.en ?? "")
                        .font(.system(size: primarySize, weight: .medium))
                        .foregroundStyle(Color.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .minimumScaleFactor(0.65)
                        .frame(maxWidth: maxTextWidth)

                    Text(model.currentSentence?.zhText ?? "")
                        .font(.system(size: secondarySize))
                        .foregroundStyle(.black)
                        .multilineTextAlignment(.center)
                        .lineLimit(6)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: maxTextWidth)
                        .padding(.top, isPhone ? 12 : 20)
                }
            } else {
                // 口语：中文提示在上（主样式，始终显示），英文原句在下（次样式，遮罩时隐藏）
                Text(zhText)
                    .font(.system(size: zhFontSize, weight: .medium))
                    .foregroundStyle(Color.ink)
                    .multilineTextAlignment(.center)
                    .lineLimit(zhMaxLines)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: zhWidth)

                if !hideEnglish {
                    Text(model.currentSentence?.en ?? "")
                        .font(.system(size: secondarySize))
                        .foregroundStyle(.black)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: maxTextWidth)
                        .padding(.top, isPhone ? 12 : 20)
                }
            }

            Text(model.hintText)
                .font(.system(size: 12))
                .foregroundStyle(Color(red: 0.659, green: 0.635, blue: 0.620))
                .multilineTextAlignment(.center)
                .padding(.top, 12)
        }
    }

    // MARK: - 文案

    private func caption(isListen: Bool) -> String {
        if model.isThinking { return "正在识别…" }
        if model.isRecording { return "正在听…" }
        if isListen {
            return model.awaitingNext ? "即将进入下一句" : "按住复述 · 空格键"
        }
        return "按住说话 · 空格键"
    }

    // MARK: - 快捷键

    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .space {
            if model.phase == .listening && model.awaitingNext {
                model.advanceListen()
                return .handled
            }
            switch press.phase {
            case .down: model.startRecordingForPhase()
            case .up: model.stopRecordingForPhase()
            default: break
            }
            return .handled
        }
        if let ch = press.characters.uppercased().first, ch == "P" || ch == "A" {
            if model.phase == .listening, !model.isRecording, !model.isThinking, !model.awaitingNext {
                model.playCurrentAudio(replay: true)
            }
            return .handled
        }
        return .ignored
    }

    // MARK: - Toast / Loading / Modal

    @ViewBuilder
    private var toastView: some View {
        if let toast = model.toast {
            Text(toast)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.black.opacity(0.72))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .padding(.top, 8)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var loadingView: some View {
        if let text = model.loadingText {
            ZStack {
                Color.paper.ignoresSafeArea()
                VStack(spacing: 16) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color(0x2563EB)))
                        .scaleEffect(1.3)
                    Text(text)
                        .font(.system(size: 14))
                        .foregroundStyle(Color(red: 0.341, green: 0.325, blue: 0.306))
                }
            }
        }
    }

    @ViewBuilder
    private var phaseModal: some View {
        if model.showPhaseModal {
            ZStack {
                Color.black.opacity(0.3).ignoresSafeArea()
                VStack(spacing: 8) {
                    Text("开始进入下一个阶段🎧听力练习")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.ink)
                        .multilineTextAlignment(.center)
                    Text("听英文，再按英文或中文轮流复述，真正听懂整句意思。")
                        .font(.system(size: 14))
                        .foregroundStyle(Color(red: 0.471, green: 0.443, blue: 0.424))
                        .multilineTextAlignment(.center)
                    Button {
                        model.showPhaseModal = false
                        Task { await model.enterListeningPhase() }
                    } label: {
                        Text("开始听力练习")
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(0x2563EB))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .padding(.top, 8)
                }
                .padding(24)
                .frame(width: 360)
                .background(Color.paper)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: .black.opacity(0.18), radius: 20, y: 20)
            }
        }
    }
}
