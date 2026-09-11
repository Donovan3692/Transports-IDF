import SwiftUI
import SwiftData

// MARK: - TrafficViewModel

@MainActor
@Observable
final class TrafficViewModel {
    static let shared = TrafficViewModel()

    var query = ""
    var lineResults: [Line] = []
    var allRailLines: [Line] = []
    var isLoading = false
    var isTrafficLoaded = false

    private let idfmService = IDFMService.shared
    private var allLinesCache: [Line] = []
    private var disruptionsByLineKey: [String: [Disruption]] = [:]

    func disruptions(for line: Line) -> [Disruption] {
        if let list = disruptionsByLineKey[line.id] {
            return list
        }
        let codeKey = line.shortName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !codeKey.isEmpty, let list = disruptionsByLineKey[codeKey] {
            return list
        }
        return []
    }

    func disruptions(forLineId lineId: String) -> [Disruption] {
        disruptionsByLineKey[lineId] ?? []
    }

    func setDisruptions(_ disruptions: [Disruption], for lineId: String) {
        disruptionsByLineKey[lineId] = disruptions
    }

    /// Charge les lignes et les perturbations globales en un appel unifié
    func loadData(force: Bool = false) async {
        if !force && !allRailLines.isEmpty && isTrafficLoaded { return }
        isLoading = true
        defer { isLoading = false }

        // 1. Charge les lignes si pas encore chargées
        if force || allLinesCache.isEmpty {
            if let lines = try? await idfmService.allLines() {
                allLinesCache = lines.filter { !$0.isSubstitutionService }
                allRailLines = allLinesCache.filter { line in
                    line.mode == .metro ||
                    line.mode == .rer ||
                    line.mode == .tramway ||
                    line.mode == .transilien ||
                    line.mode == .train
                }
            }
        }

        // 2. Charge les perturbations globales en 1 seul appel réseau sans spammer le serveur proxy
        await loadGlobalDisruptions()

        isTrafficLoaded = true
    }

    private func loadGlobalDisruptions() async {
        guard let result = try? await idfmService.disruptionsWithLineModes() else {
            return
        }

        var newMap: [String: [Disruption]] = [:]
        for disruption in result.disruptions where disruption.isTrafficRelevant {
            let associatedLines = result.linesByDisruptionId[disruption.id] ?? []
            for lineRef in associatedLines {
                newMap[lineRef.id, default: []].append(disruption)
                let codeKey = lineRef.shortName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !codeKey.isEmpty {
                    newMap[codeKey, default: []].append(disruption)
                }
            }
            if let impacted = disruption.impactedObjects {
                for obj in impacted where !obj.id.isEmpty {
                    newMap[obj.id, default: []].append(disruption)
                }
            }
        }

        for (k, list) in newMap {
            var seen = Set<String>()
            newMap[k] = list.filter { seen.insert($0.id).inserted }
        }

        self.disruptionsByLineKey = newMap
    }

    func updateResults() async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedQuery.isEmpty else {
            lineResults = []
            return
        }

        let normalized = trimmedQuery.folding(options: [.diacriticInsensitive], locale: .current).lowercased()

        // Détection des mots-clés de mode
        let modeKeywords: [(keyword: String, mode: TransportMode)] = [
            ("métro", .metro), ("metro", .metro),
            ("rer", .rer),
            ("tramway", .tramway), ("tram", .tramway),
            ("transilien", .transilien), ("train", .transilien),
            ("noctilien", .noctilien),
            ("bus", .bus)
        ]
        
        var detectedMode: TransportMode?
        var queryWithoutMode = normalized
        for (keyword, mode) in modeKeywords {
            if normalized.contains(keyword) {
                detectedMode = mode
                queryWithoutMode = normalized
                    .replacingOccurrences(of: keyword, with: " ")
                    .replacingOccurrences(of: "ligne", with: " ")
                    .split(whereSeparator: { $0.isWhitespace })
                    .joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        let effectiveQuery = detectedMode == nil ? normalized : queryWithoutMode

        // Recherche sur TOUTES les lignes (y compris les bus)
        lineResults = allLinesCache.filter { line in
            if let mode = detectedMode {
                if mode == .bus, line.mode != .bus && line.mode != .noctilien { return false }
                if mode == .railShuttle, line.mode != .railShuttle && line.mode != .orlyval && line.mode != .cdgval { return false }
                if mode != .bus && mode != .railShuttle && line.mode != mode { return false }
            }

            guard !effectiveQuery.isEmpty else { return true }

            let shortName = line.shortName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let name = line.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let longName = line.longName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)

            return shortName.contains(effectiveQuery)
                || name.contains(effectiveQuery)
                || longName.contains(effectiveQuery)
        }
        .sorted {
            let lhsPriority = lineRankPriority($0, query: effectiveQuery, detectedMode: detectedMode)
            let rhsPriority = lineRankPriority($1, query: effectiveQuery, detectedMode: detectedMode)
            if lhsPriority != rhsPriority {
                return lhsPriority > rhsPriority
            }
            return $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending
        }
        .prefix(20)
        .map { $0 }
    }

    private func lineRankPriority(_ line: Line, query: String, detectedMode: TransportMode?) -> Int {
        var score = 0
        let shortName = line.shortName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if !query.isEmpty && shortName == query { score += 100 }
        if !query.isEmpty && shortName.hasPrefix(query) { score += 50 }

        switch line.mode {
        case .metro: score += 30
        case .rer: score += 25
        case .tramway: score += 20
        case .transilien: score += 20
        case .train: score += 15
        case .railShuttle, .orlyval, .cdgval: score += 15
        case .funicular, .cableCar: score += 10
        case .bus, .noctilien: score += 0
        case .navette: score += 0
        }

        if let mode = detectedMode {
            if line.mode == mode { score += 40 }
            if mode == .bus && (line.mode == .bus || line.mode == .noctilien) { score += 40 }
            if mode == .railShuttle && (line.mode == .railShuttle || line.mode == .orlyval || line.mode == .cdgval) { score += 40 }
        }

        return score
    }
}

// MARK: - TrafficTabView

struct TrafficTabView: View {
    @State private var viewModel = TrafficViewModel.shared

    // Regroupement dynamique par mode
    private var rerLines: [Line] {
        viewModel.allRailLines.filter { $0.mode == .rer }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
    }

    private var metroLines: [Line] {
        viewModel.allRailLines.filter { $0.mode == .metro }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
    }

    private var transilienLines: [Line] {
        viewModel.allRailLines.filter { $0.mode == .transilien || $0.mode == .train }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
    }

    private var tramLines: [Line] {
        viewModel.allRailLines.filter { $0.mode == .tramway }
            .sorted { $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending }
    }

    private var isSearching: Bool {
        !viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Même barre de recherche Liquid Glass que sur l'onglet Accueil.
                GlassSearchBar(
                    placeholder: "Rechercher une ligne (Métro, Bus, RER…)",
                    text: $viewModel.query
                )
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 4)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if isSearching {
                            // Résultats de recherche (toutes lignes, y compris bus)
                            sectionHeader("Résultats")
                            if !viewModel.lineResults.isEmpty {
                                ForEach(viewModel.lineResults) { line in
                                    TrafficLineRowWrapper(line: line)
                                }
                            } else {
                                Text("Aucune ligne trouvée")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else if viewModel.isLoading && viewModel.allRailLines.isEmpty {
                            HStack {
                                Spacer()
                                ProgressView("Chargement des lignes et du trafic…")
                                Spacer()
                            }
                            .padding(.vertical, 20)
                        } else {
                            if !rerLines.isEmpty {
                                sectionHeader("RER")
                                ForEach(rerLines) { line in
                                    TrafficLineRowWrapper(line: line)
                                }
                            }

                            if !metroLines.isEmpty {
                                sectionHeader("Métro")
                                ForEach(metroLines) { line in
                                    TrafficLineRowWrapper(line: line)
                                }
                            }

                            if !transilienLines.isEmpty {
                                sectionHeader("Transilien")
                                ForEach(transilienLines) { line in
                                    TrafficLineRowWrapper(line: line)
                                }
                            }

                            if !tramLines.isEmpty {
                                sectionHeader("Tramway")
                                ForEach(tramLines) { line in
                                    TrafficLineRowWrapper(line: line)
                                }
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .scrollDismissesKeyboard(.immediately)
                .refreshable {
                    await viewModel.loadData(force: true)
                }
            }
            .background(Color(.systemBackground))
            .navigationTitle("Trafic")
            .keyboardDismissToolbar()
            .task(id: viewModel.query) {
                await viewModel.updateResults()
            }
            .task {
                await viewModel.loadData()
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
    }
}

// MARK: - Rangée de Ligne avec Chargement et Cache Unifié

struct TrafficLineRowWrapper: View {
    let line: Line

    @State private var showDisruptionsSheet = false

    private var disruptions: [Disruption] {
        TrafficViewModel.shared.disruptions(for: line)
    }

    var body: some View {
        HStack(spacing: 12) {
            // Badge Ligne officiel
            LineBadgeView(line: line)

            VStack(alignment: .leading, spacing: 2) {
                Text(line.mode == .rer ? "RER \(line.shortName)" : (line.mode == .metro ? "Métro \(line.shortName)" : (line.mode == .bus ? "Bus \(line.shortName)" : line.name)))
                    .font(.subheadline.weight(.medium))

                if TrafficViewModel.shared.isLoading && !TrafficViewModel.shared.isTrafficLoaded {
                    ProgressView()
                        .controlSize(.small)
                } else if disruptions.isEmpty {
                    Label("Trafic normal", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Button {
                        showDisruptionsSheet = true
                    } label: {
                        Label("\(disruptions.count) perturbation\(disruptions.count > 1 ? "s" : "") · voir", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            FavoriteLineButton(line: line)
        }
        .padding(12)
        .glassCard(cornerRadius: 14)
        .contentShape(Rectangle())
        .onTapGesture {
            if !disruptions.isEmpty {
                showDisruptionsSheet = true
            }
        }
        .sheet(isPresented: $showDisruptionsSheet) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(disruptions) { disruption in
                            TrafficDisruptionCard(disruption: disruption, lineReferences: [line])
                        }
                    }
                    .padding()
                }
                .navigationTitle("Ligne \(line.shortName)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Fermer") { showDisruptionsSheet = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(.ultraThinMaterial)
        }
    }
}
