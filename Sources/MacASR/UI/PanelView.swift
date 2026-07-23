import SwiftUI

/// 悬浮面板内容：波形动效 + 实时识别文本 + 状态提示
struct PanelView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 10) {
            header
            content
            footer
        }
        .padding(16)
        .frame(width: 540, height: 170)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.28), radius: 18, y: 6)
        )
    }

    // MARK: - 顶栏

    private var header: some View {
        HStack(spacing: 6) {
            switch state.phase {
            case .recording:
                Circle().fill(.red).frame(width: 8, height: 8)
                    .opacity(pulse ? 1 : 0.3)
                    .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                    .onAppear { pulse = true }
                    .onDisappear { pulse = false }
                Text("正在听…").font(.system(size: 12, weight: .medium))
            case .finishing:
                ProgressView().controlSize(.small)
                Text("正在生成终稿…").font(.system(size: 12, weight: .medium))
            case .correcting:
                ProgressView().controlSize(.small)
                Text("AI 纠错中…").font(.system(size: 12, weight: .medium))
            case .replacing:
                ProgressView().controlSize(.small)
                Text("正在替换为纠错稿…").font(.system(size: 12, weight: .medium))
            case .done(let message):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(message).font(.system(size: 12, weight: .medium))
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(message).font(.system(size: 12, weight: .medium)).lineLimit(2)
            case .idle:
                EmptyView()
            }

            Spacer()

            // 输出去向
            HStack(spacing: 4) {
                Image(systemName: state.isTextInputMode ? "keyboard" : "doc.on.clipboard")
                    .font(.system(size: 10))
                Text(state.isTextInputMode ? "输入到 \(state.targetAppName)" : "复制到剪贴板")
                    .font(.system(size: 11))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(.quaternary.opacity(0.5)))
        }
    }

    @State private var pulse = false

    // MARK: - 主体

    private var content: some View {
        HStack(alignment: .center, spacing: 12) {
            WaveformView(level: state.audioLevel, active: state.isRecording)
                .frame(width: 64, height: 40)

            transcript
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: .infinity)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                (Text(state.definiteText)
                    + Text(state.interimText).foregroundColor(.secondary))
                    .font(.system(size: 14))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .id("transcript")
                Color.clear.frame(height: 1).id("bottom")
            }
            .onChange(of: state.definiteText) { scrollToBottom(proxy) }
            .onChange(of: state.interimText) { scrollToBottom(proxy) }
        }
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.15)) {
            proxy.scrollTo("bottom", anchor: .bottom)
        }
    }

    // MARK: - 底栏

    private var footer: some View {
        HStack {
            if state.isRecording {
                Text("\(state.hotkeyDescription) 完成 · ⎋ 取消")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Spacer()
        }
    }
}

/// 音量驱动的等化器波形
struct WaveformView: View {
    var level: Float
    var active: Bool

    private let barCount = 5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let barWidth: CGFloat = 6
                let spacing = (size.width - CGFloat(barCount) * barWidth) / CGFloat(barCount - 1)
                let amplitude = CGFloat(max(0.08, min(1, level)))
                for i in 0..<barCount {
                    // 每根柱子相位错开，音量越大摆动越大
                    let phase = sin(t * 7 + Double(i) * 1.1)
                    let height = active
                        ? size.height * (0.2 + amplitude * 0.8 * CGFloat(0.55 + 0.45 * phase))
                        : size.height * 0.15
                    let x = CGFloat(i) * (barWidth + spacing)
                    let rect = CGRect(
                        x: x, y: (size.height - height) / 2,
                        width: barWidth, height: height)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: barWidth / 2),
                        with: .color(.accentColor))
                }
            }
        }
    }
}
