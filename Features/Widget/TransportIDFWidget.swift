import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Widget de départs (écran d'accueil)
// À ajouter dans une nouvelle Target: File → New → Target → Widget Extension

// MARK: - Entry

struct DeparturesEntry: TimelineEntry {
    let date: Date
    let stopName: String
    let departures: [SimpleDeparture]
    let stopId: String
    
    struct SimpleDeparture: Identifiable {
        let id = UUID()
        let lineCode: String
        let lineColor: String
        let lineTextColor: String
        let direction: String
        let minutesUntil: Int
        let isDelayed: Bool
    }
}

// MARK: - Provider

struct DeparturesProvider: AppIntentTimelineProvider {
    typealias Entry = DeparturesEntry
    typealias Intent = DeparturesWidgetIntent
    
    func placeholder(in context: Context) -> DeparturesEntry {
        DeparturesEntry(
            date: .now,
            stopName: "Châtelet - Les Halles",
            departures: [
                .init(lineCode: "A", lineColor: "E2231A", lineTextColor: "FFFFFF", direction: "Boissy - Marne-la-Vallée", minutesUntil: 3, isDelayed: false),
                .init(lineCode: "4", lineColor: "BE418D", lineTextColor: "FFFFFF", direction: "Montrouge", minutesUntil: 5, isDelayed: false),
                .init(lineCode: "11", lineColor: "704B1C", lineTextColor: "FFFFFF", direction: "Mairie des Lilas", minutesUntil: 8, isDelayed: true),
            ],
            stopId: ""
        )
    }
    
    func snapshot(for configuration: DeparturesWidgetIntent, in context: Context) async -> DeparturesEntry {
        placeholder(in: context)
    }
    
    func timeline(for configuration: DeparturesWidgetIntent, in context: Context) async -> Timeline<DeparturesEntry> {
        let stopId = configuration.stopId ?? ""
        let stopName = configuration.stopName ?? "Arrêt favori"
        
        var entries: [DeparturesEntry] = []
        
        // Fetch real departures
        if let departures = try? await fetchDepartures(stopId: stopId) {
            let entry = DeparturesEntry(
                date: .now,
                stopName: stopName,
                departures: departures,
                stopId: stopId
            )
            entries.append(entry)
        } else {
            entries.append(placeholder(in: context))
        }
        
        // Refresh toutes les 5 minutes
        let nextUpdate = Calendar.current.date(byAdding: .minute, value: 5, to: .now) ?? .now
        return Timeline(entries: entries, policy: .after(nextUpdate))
    }
    
    private func fetchDepartures(stopId: String) async throws -> [DeparturesEntry.SimpleDeparture] {
        guard !stopId.isEmpty else { return [] }
        let departures = try await IDFMService.shared.departures(from: stopId, count: 5)
        return departures.prefix(4).map { dep in
            DeparturesEntry.SimpleDeparture(
                lineCode: dep.displayInformations.code,
                lineColor: dep.displayInformations.color,
                lineTextColor: dep.displayInformations.textColor,
                direction: dep.displayInformations.direction,
                minutesUntil: dep.stopDateTime.minutesUntilDeparture,
                isDelayed: dep.stopDateTime.isDelayed
            )
        }
    }
}

// MARK: - Intent Configuration

struct DeparturesWidgetIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Arrêt de transport"
    static var description = IntentDescription("Prochains départs d'un arrêt")
    
    @Parameter(title: "ID Arrêt") var stopId: String?
    @Parameter(title: "Nom de l'arrêt") var stopName: String?
}

// MARK: - Widget Views

struct DeparturesWidgetEntryView: View {
    var entry: DeparturesEntry
    @Environment(\.widgetFamily) var family
    
    var body: some View {
        switch family {
        case .systemSmall:  SmallWidgetView(entry: entry)
        case .systemMedium: MediumWidgetView(entry: entry)
        case .systemLarge:  LargeWidgetView(entry: entry)
        default:            SmallWidgetView(entry: entry)
        }
    }
}

struct SmallWidgetView: View {
    let entry: DeparturesEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(entry.stopName)
                .font(.caption.weight(.bold))
                .lineLimit(1)
                .foregroundStyle(.secondary)
            
            ForEach(entry.departures.prefix(3)) { dep in
                HStack(spacing: 6) {
                    Text(dep.lineCode)
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Color(hex: dep.lineColor))
                        .foregroundStyle(Color(hex: dep.lineColor).adaptedTextColor)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    
                    Spacer()
                    
                    Text("\(dep.minutesUntil)min")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(dep.minutesUntil <= 2 ? .orange : .primary)
                }
            }
            
            Spacer()
            
            Text(entry.date.formatted(.dateTime.hour().minute()))
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .padding(12)
        .containerBackground(.regularMaterial, for: .widget)
    }
}

struct MediumWidgetView: View {
    let entry: DeparturesEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "tram.fill")
                    .foregroundStyle(Color.idfmBlue)
                Text(entry.stopName)
                    .font(.subheadline.weight(.bold))
                    .lineLimit(1)
                Spacer()
                Text("Mis à jour \(entry.date.formatted(.dateTime.hour().minute()))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            
            ForEach(entry.departures.prefix(4)) { dep in
                HStack(spacing: 8) {
                    Text(dep.lineCode)
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color(hex: dep.lineColor))
                        .foregroundStyle(Color(hex: dep.lineColor).adaptedTextColor)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(minWidth: 32)
                    
                    Text(dep.direction)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    
                    Spacer()
                    
                    HStack(spacing: 3) {
                        if dep.isDelayed {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                                .font(.caption2)
                        }
                        Text(dep.minutesUntil == 0 ? "En gare" : "\(dep.minutesUntil) min")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(dep.minutesUntil <= 2 ? .orange : .primary)
                    }
                }
            }
        }
        .padding(14)
        .containerBackground(.regularMaterial, for: .widget)
    }
}

struct LargeWidgetView: View {
    let entry: DeparturesEntry
    
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "tram.fill")
                    .foregroundStyle(Color.idfmBlue)
                    .font(.title3)
                Text(entry.stopName)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
            }
            
            Divider()
            
            ForEach(entry.departures) { dep in
                HStack(spacing: 10) {
                    Text(dep.lineCode)
                        .font(.system(size: 13, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(hex: dep.lineColor))
                        .foregroundStyle(Color(hex: dep.lineColor).adaptedTextColor)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .frame(minWidth: 38)
                    
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dep.direction)
                            .font(.subheadline)
                            .lineLimit(1)
                        
                        if dep.isDelayed {
                            Text("Retard signalé")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                    
                    Spacer()
                    
                    Text(dep.minutesUntil == 0 ? "En gare" : "\(dep.minutesUntil) min")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(dep.minutesUntil <= 2 ? .orange : .primary)
                }
            }
            
            Spacer()
            
            Text("Actualisé à \(entry.date.formatted(.dateTime.hour().minute()))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(16)
        .containerBackground(.regularMaterial, for: .widget)
    }
}

// MARK: - Widget Declaration

struct TransportIDFWidget: Widget {
    let kind = "TransportIDFWidget"
    
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: DeparturesWidgetIntent.self,
            provider: DeparturesProvider()
        ) { entry in
            DeparturesWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Prochains départs")
        .description("Affiche les prochains départs de ton arrêt préféré.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
