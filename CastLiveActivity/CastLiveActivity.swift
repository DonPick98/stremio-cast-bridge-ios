import ActivityKit
import WidgetKit
import SwiftUI
import AppIntents

@main
struct CastBridgeWidgets: WidgetBundle {
    var body: some Widget {
        CastLiveActivity()
#if !CAST_AUTONOMOUS_PREVIEW
        if #available(iOS 18.0, *) {
            CastPlayControl()
            CastStopControl()
        }
#endif
    }
}

@available(iOS 18.0, *)
struct CastPlayControl:ControlWidget {
    var body:some ControlWidgetConfiguration {
        StaticControlConfiguration(kind:"app.castbridge.playpause") {
            ControlWidgetButton(action:CastToggleIntent()) {
                Label("Play e pausa TV",systemImage:"playpause.fill")
            }
        }
        .displayName("Play e pausa TV")
        .description("Riproduci o metti in pausa sul Chromecast collegato.")
    }
}

@available(iOS 18.0, *)
struct CastStopControl:ControlWidget {
    var body:some ControlWidgetConfiguration {
        StaticControlConfiguration(kind:"app.castbridge.stop") {
            ControlWidgetButton(action:CastStopIntent()) {
                Label("Stop TV",systemImage:"stop.fill")
            }
        }
        .displayName("Stop TV")
        .description("Interrompi la trasmissione di Cast Bridge.")
    }
}

struct CastLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CastActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                Text((context.state.title ?? context.attributes.title)).font(.headline).lineLimit(1)
                Text(isStale(context) ? "Ultimo stato noto" : context.state.status).font(.subheadline)
                timeline(context)
                if #available(iOS 17.0, *) {
#if CAST_AUTONOMOUS_PREVIEW
                    HStack {
                        Button(intent: CB2ControlIntent("back",on:context.state.previewDelivery)) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"gobackward") }
                        Spacer()
                        Button(intent: CB2ControlIntent("toggle",on:context.state.previewDelivery)) { Image(systemName: context.state.playing ? "pause.fill" : "play.fill") }
                        Spacer()
                        Button(intent: CB2ControlIntent("forward",on:context.state.previewDelivery)) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"goforward") }
                        Spacer()
                        Button(intent:CB2ControlIntent("stop",on:context.state.previewDelivery)) { Image(systemName:"stop.fill") }.accessibilityLabel("Interrompi trasmissione")
                    }.buttonStyle(.plain)
#else
                    HStack {
                        Button(intent: CastBackIntent()) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"gobackward") }
                        Spacer()
                        Button(intent: CastToggleIntent()) { Image(systemName: context.state.playing ? "pause.fill" : "play.fill") }
                        Spacer()
                        Button(intent: CastForwardIntent()) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"goforward") }
                        Spacer()
                        Button(intent:CastStopIntent()) { Image(systemName:"stop.fill") }.accessibilityLabel("Interrompi trasmissione")
                    }.buttonStyle(.plain)
#endif
                }

            }.padding()
#if !CAST_AUTONOMOUS_PREVIEW
             .widgetURL(URL(string: "stremiocast://controls"))
#endif
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "tv") }
                DynamicIslandExpandedRegion(.center) { Text((context.state.title ?? context.attributes.title)).lineLimit(1) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing:6) {
                        Text(isStale(context) ? "Ultima posizione nota" : context.state.status).font(.caption)
                        timeline(context)
                        if #available(iOS 17.0, *) {
#if CAST_AUTONOMOUS_PREVIEW
                            HStack {
                                Button(intent:CB2ControlIntent("back",on:context.state.previewDelivery)) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"gobackward") }
                                Spacer()
                                Button(intent:CB2ControlIntent("toggle",on:context.state.previewDelivery)) { Image(systemName:context.state.playing ? "pause.fill" : "play.fill") }
                                Spacer()
                                Button(intent:CB2ControlIntent("forward",on:context.state.previewDelivery)) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"goforward") }
                                Spacer()
                                Button(intent:CB2ControlIntent("stop",on:context.state.previewDelivery)) {Image(systemName:"stop.fill")}.accessibilityLabel("Interrompi trasmissione")
                            }.buttonStyle(.plain)
#else
                            HStack {
                                Button(intent:CastBackIntent()) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"gobackward") }
                                Spacer()
                                Button(intent:CastToggleIntent()) { Image(systemName:context.state.playing ? "pause.fill" : "play.fill") }
                                Spacer()
                                Button(intent:CastForwardIntent()) { Label("\(context.state.skipSeconds ?? 30)s",systemImage:"goforward") }
                                Spacer()
                                Button(intent:CastStopIntent()) {Image(systemName:"stop.fill")}.accessibilityLabel("Interrompi trasmissione")
                            }.buttonStyle(.plain)
#endif
                        }
                    }
                }
            } compactLeading: { Image(systemName: "tv") }
              compactTrailing: { Image(systemName: isStale(context) ? "questionmark" : (context.state.playing ? "play.fill" : "pause.fill")) }
              minimal: { Image(systemName: "tv") }
        }
    }

    @ViewBuilder private func timeline(_ context: ActivityViewContext<CastActivityAttributes>) -> some View {
        let state = context.state
        let position = max(0,min(state.position,state.duration > 0 ? state.duration : state.position))
        let start = state.updatedAt.addingTimeInterval(-position)
        let end = start.addingTimeInterval(max(1,state.duration))
        let advancing = state.playing && !isStale(context) && state.duration > position
        VStack(spacing:4) {
            if state.duration > 0 {
                if advancing { ProgressView(timerInterval:start...end,countsDown:false).labelsHidden() }
                else { ProgressView(value:position,total:state.duration) }

            }
            HStack {
                if advancing { Text(timerInterval:start...end,countsDown:false).monospacedDigit() }
                else { Text(time(position)).monospacedDigit() }
                Spacer()
                Text(state.duration > 0 ? time(state.duration) : "Durata non disponibile").monospacedDigit()
            }.font(.caption)

        }
    }
    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let n = Int(seconds)
        return n >= 3600 ? String(format:"%d:%02d:%02d",n/3600,(n/60)%60,n%60) : String(format:"%d:%02d",n/60,n%60)
    }

    private func isStale(_ context: ActivityViewContext<CastActivityAttributes>) -> Bool {
        if #available(iOS 16.2, *) { return context.isStale }
        return Date().timeIntervalSince(context.state.updatedAt) >= 60
    }
}
