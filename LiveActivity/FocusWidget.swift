import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LogoLightActivities: WidgetBundle {
    var body: some Widget { LogoLightConsoleWidget() }
}

struct LogoLightConsoleWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivityAttributes.self) { context in
            HStack {
                HStack(spacing: 8) { GlowingAppleMark(size: 28); Text(context.state.phase) }
                Spacer()
                Countdown(state: context.state, stale: context.isStale)
                SettingsLink()
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        VStack(spacing: 4) {
                            HStack(spacing: 8) { GlowingAppleMark(size: 30); Text(context.state.phase) }
                                .font(.system(size: 18, weight: .medium))
                            Text(timerStatus(context.state, stale: context.isStale))
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .overlay(alignment: .topTrailing) { SettingsLink() }

                        if let console = context.state.console {
                            VStack(spacing: 10) {
                                Countdown(state: context.state, stale: context.isStale)
                                    .font(.system(size: 44, weight: .medium))
                                    .frame(width: (context.state.phaseSeconds ?? 3_600) >= 6_000 ? 166 : 136)
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity, alignment: .center)
                                    .minimumScaleFactor(0.8)
                                TimerControls(state: console)
                                Button(intent: IslandConsoleIntent(
                                    token: console.token,
                                    timerToken: console.timerToken,
                                    action: "page",
                                    value: console.page == 1 ? 0 : 1
                                )) {
                                    Image(systemName: console.page == 1 ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(maxWidth: .infinity, minHeight: 26)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(console.page == 1 ? "收起调整选项" : "展开调整选项")
                                .help(console.page == 1 ? "收起时长和亮度" : "调整时长和亮度")
                                if console.page == 1 { DetailControls(state: console) }
                            }
                            .disabled(context.isStale)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            } compactLeading: {
                RemainingRing(state: context.state, stale: context.isStale)
            } compactTrailing: {
                Countdown(state: context.state, stale: context.isStale).frame(minWidth: 44)
            } minimal: {
                RemainingRing(state: context.state, stale: context.isStale)
            }
            .contentMargins(.horizontal, 16, for: .expanded)
            .contentMargins(.vertical, 12, for: .expanded)
        }
    }

    private func timerStatus(_ state: FocusActivityAttributes.ContentState, stale: Bool) -> String {
        if stale { return "待同步" }
        if state.console == nil { return state.deadline == nil ? "已暂停" : "进行中" }
        switch state.console?.timerState {
        case "running": return "进行中"
        case "paused": return "已暂停"
        case "decision": return "休息结束，开始下一轮？"
        default: return "未开始"
        }
    }
}

private struct Countdown: View {
    let state: FocusActivityAttributes.ContentState
    let stale: Bool
    var body: some View {
        Group {
            if stale {
                Text("待同步")
            } else if state.console?.timerState == "stopped" {
                Text(String(format: "%02d:00", state.console?.focusMinutes ?? 60))
            } else if let deadline = state.deadline {
                Text(timerInterval: deadline.addingTimeInterval(-14_400)...deadline, countsDown: true)
            } else {
                Text(String(format: "%02d:%02d", state.frozenSeconds / 60, state.frozenSeconds % 60))
            }
        }
        .monospacedDigit()
        .accessibilityLabel(stale ? "等待应用同步" : state.phase + "剩余时间")
    }
}

private struct SettingsLink: View {
    var body: some View {
        Link(destination: URL(string: "logolight-local://timer")!) {
            Image(systemName: "gearshape").font(.system(size: 19)).frame(width: 36, height: 36)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开完整设置")
    }
}

private struct TimerControls: View {
    let state: IslandConsoleState
    private func action(
        _ title: String,
        hint: String? = nil,
        symbol: String,
        command: String,
        enabled: Bool = true
    ) -> some View {
        Button(intent: IslandConsoleIntent(token: state.token, timerToken: state.timerToken, action: command)) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .help(hint ?? title)
    }

    var body: some View {
        HStack(spacing: 16) {
            if state.timerState == "decision" {
                action("是", symbol: "checkmark", command: "timerStart")
                action("否", symbol: "xmark", command: "timerStop")
                Text("下方可调整时长")
            } else {
                action("开始计时", hint: "开始：从专注阶段开始新一轮计时", symbol: "play.fill", command: "timerStart", enabled: state.timerState == "stopped")
                action("暂停计时", hint: "暂停：保留当前剩余时间", symbol: "pause.fill", command: "timerPause", enabled: state.timerState == "running")
                action("继续计时", hint: "继续：接着暂停的位置计时", symbol: "playpause.fill", command: "timerResume", enabled: state.timerState == "paused")
                action("终止计时", hint: "终止：结束本轮计时并重置", symbol: "stop.fill", command: "timerStop", enabled: state.timerState != "stopped")
            }
            action(
                state.enabled ? "恢复常亮" : "开启灯效",
                symbol: state.enabled ? "lightbulb.fill" : "lightbulb.slash",
                command: state.enabled ? "lightStop" : "lightStart"
            )
        }
        .padding(.top, 14)
        .padding(.bottom, 8)
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

private struct DetailControls: View {
    let state: IslandConsoleState
    private func set(_ title: String, command: String, value: Int) -> some View {
        Button(title, intent: IslandConsoleIntent(
            token: state.token,
            timerToken: state.timerToken,
            action: command,
            value: value
        ))
        .buttonStyle(.plain)
        .font(.system(size: 16, weight: .medium))
        .frame(minWidth: 34, minHeight: 30)
    }

    private func row(
        _ title: String,
        command: String,
        value: Int,
        range: ClosedRange<Int>,
        step: Int,
        unit: String
    ) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 16))
            Spacer(minLength: 12)
            set("−", command: command, value: max(range.lowerBound, value - step))
                .disabled(value <= range.lowerBound)
                .accessibilityLabel("减少" + title)
            Text("\(value)\(unit)").font(.system(size: 16)).monospacedDigit().frame(minWidth: 64)
            set("＋", command: command, value: min(range.upperBound, value + step))
                .disabled(value >= range.upperBound)
                .accessibilityLabel("增加" + title)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            Divider().overlay(Color.white.opacity(0.15))
            row("专注", command: "focusMinutes", value: state.focusMinutes, range: 1...240, step: 1, unit: " 分")
            row("休息", command: "restMinutes", value: state.restMinutes, range: 1...240, step: 1, unit: " 分")
            Text("时长修改从下一阶段生效").font(.system(size: 12)).foregroundStyle(.secondary)
            row("最高亮度", command: "brightness", value: state.brightness, range: 5...100, step: 5, unit: "%")
        }
        .padding(.bottom, 8)
    }
}

private struct GlowingAppleMark: View {
    let size: CGFloat
    var body: some View {
        Image("GlowingApple", bundle: .main)
            .resizable()
            .renderingMode(.original)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct RemainingRing: View {
    let state: FocusActivityAttributes.ContentState
    let stale: Bool
    private var duration: Double { max(1, state.phaseSeconds ?? 3_600) }
    var body: some View {
        Group {
            if !stale, let deadline = state.deadline {
                ProgressView(timerInterval: deadline.addingTimeInterval(-duration)...deadline, countsDown: true)
            } else {
                ProgressView(
                    value: stale || state.console?.timerState == "stopped"
                        ? 0
                        : min(1, max(0, Double(state.frozenSeconds) / duration))
                )
            }
        }
        .progressViewStyle(.circular)
        .labelsHidden()
        .tint(stale || state.console?.timerState == "stopped" ? .gray : .white)
        .frame(width: 25, height: 25)
        .accessibilityLabel(stale ? "计时待同步" : state.phase + "剩余进度")
    }
}
