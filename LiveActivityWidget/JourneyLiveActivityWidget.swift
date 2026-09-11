import ActivityKit
import WidgetKit
import SwiftUI

// ⚠️ Ce fichier appartient au target de l'extension Widget
// ("TransportsIDFWidgetExtension"), configuré directement dans le
// project.pbxproj — pas de manipulation manuelle nécessaire.
//
// Dépend de `JourneyActivityAttributes` (Core/JourneyActivityAttributes.swift),
// référencé explicitement dans ce même target.

struct JourneyLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JourneyActivityAttributes.self) { context in
            // Écran verrouillé / bannière
            JourneyLockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.75))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                // Vue étendue (appui long sur l'île)
                DynamicIslandExpandedRegion(.leading) {
                    lineBadge(context: context)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(context.state.minutesRemaining) min")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(context.attributes.arrivalTime, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(context.state.currentStepTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(context.state.currentStepDetail)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 4) {
                        ProgressView(value: context.state.progress)
                            .tint(Color(hex: context.state.lineColorHex))

                        if let status = context.state.statusMessage {
                            Text(status)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.orange)
                        } else if let next = context.state.nextStepTitle {
                            Text("Ensuite : \(next)")
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: "tram.fill")
                    .foregroundStyle(Color(hex: context.state.lineColorHex))
            } compactTrailing: {
                Text("\(context.state.minutesRemaining) min")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: "tram.fill")
                    .foregroundStyle(Color(hex: context.state.lineColorHex))
            }
            .widgetURL(URL(string: "transportsidf://journey"))
            .keylineTint(Color(hex: context.state.lineColorHex))
        }
    }

    @ViewBuilder
    private func lineBadge(context: ActivityViewContext<JourneyActivityAttributes>) -> some View {
        Circle()
            .fill(Color(hex: context.state.lineColorHex))
            .frame(width: 28, height: 28)
            .overlay {
                Image(systemName: "tram.fill")
                    .font(.caption2)
                    .foregroundStyle(.white)
            }
    }
}

private struct JourneyLockScreenView: View {
    let context: ActivityViewContext<JourneyActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(Color(hex: context.state.lineColorHex))
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "tram.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                    }

                VStack(alignment: .leading, spacing: 1) {
                    Text(context.state.currentStepTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(context.state.currentStepDetail)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 1) {
                    Text("\(context.state.minutesRemaining) min")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Arrivée \(context.attributes.arrivalTime.formatted(.dateTime.hour().minute()))")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.6))
                }
            }

            ProgressView(value: context.state.progress)
                .tint(Color(hex: context.state.lineColorHex))

            if let status = context.state.statusMessage {
                Text(status)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
            } else if let next = context.state.nextStepTitle {
                Text("Ensuite : \(next)")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .padding(16)
    }
}
