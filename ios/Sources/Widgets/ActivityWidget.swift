import ActivityKit
import SwiftUI
import WidgetKit

struct ActivityWidget: Widget {
    let accent = Color(eekrHex: "EED5A0")
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StudyActivity.self) { context in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(context.isStale ? "Ожидает обновления" : context.state.status).font(EekrType.body(11, .caption))
                    Spacer()
                    clock(context)
                }
                Text("№\(context.state.number) · \(context.state.title)").font(EekrType.brand(13)).lineLimit(2)
                if !context.state.room.isEmpty { Text("Кабинет \(context.state.room)").font(EekrType.body(11, .caption)) }
                if !context.state.next.isEmpty { Text("Далее · \(context.state.next)").font(EekrType.body(11, .caption)).lineLimit(1) }
                if !context.isStale && context.state.begin < context.state.end {
                    ProgressView(timerInterval: context.state.begin...context.state.end, countsDown: false).labelsHidden().tint(accent)
                }
            }
            .padding(13)
            .activityBackgroundTint(Color(eekrHex: "272522"))
            .activitySystemActionForegroundColor(accent)
            .widgetURL(URL(string: "eekrdnevnik://open/home"))
            .privacySensitive()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("№\(context.state.number)").font(EekrType.brand(12)) }
                DynamicIslandExpandedRegion(.trailing) { clock(context) }
                DynamicIslandExpandedRegion(.center) { Text(context.state.status).font(.caption2).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(context.state.title).font(EekrType.brand(13)).lineLimit(2)
                        if !context.state.room.isEmpty || !context.state.next.isEmpty {
                            Text([context.state.room, context.state.next].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: "calendar").foregroundStyle(accent)
            } compactTrailing: {
                clock(context).frame(maxWidth: 46).minimumScaleFactor(0.6)
            } minimal: {
                Image(systemName: "calendar").foregroundStyle(accent)
            }.widgetURL(URL(string: "eekrdnevnik://open/home")).keylineTint(accent)
        }
    }

    @ViewBuilder private func clock(_ context: ActivityViewContext<StudyActivity>) -> some View {
        if context.isStale {
            Text("—").foregroundStyle(accent)
        } else if context.state.begin < context.state.end {
            Text(timerInterval: context.state.begin...context.state.end, countsDown: true, showsHours: false)
                .font(.system(.caption, design: .monospaced).weight(.semibold)).lineLimit(1).foregroundStyle(accent)
        }
    }
}
