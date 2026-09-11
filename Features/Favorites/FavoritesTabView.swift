import SwiftUI
import SwiftData
import UserNotifications

// MARK: - FavoritesTabView

@MainActor
@Observable
final class FavoritesManagementViewModel {
    enum SearchScope: String, CaseIterable, Identifiable {
        case stops
        case lines

        var id: String { rawValue }

        var title: String {
            switch self {
            case .stops: return "Arrêts"
            case .lines: return "Lignes"
            }
        }
    }

    var scope: SearchScope = .stops
    var query = ""
    var stopResults: [StopArea] = []
    var lineResults: [Line] = []
    var isLoading = false

    private let idfmService = IDFMService.shared
    private let locationService = LocationService.shared
    private var allLines: [Line] = []

    func updateResults() async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedQuery.isEmpty else {
            stopResults = []
            lineResults = []
            isLoading = false
            return
        }

        isLoading = true
        defer { isLoading = false }

        let searchOrigin = locationService.currentCoordinates ?? locationService.safeCoordinates
        async let searchedStops = idfmService.searchStopAreas(
            query: trimmedQuery,
            near: searchOrigin,
            count: 8
        )

        if allLines.isEmpty {
            allLines = (try? await idfmService.allLines()) ?? []
        }

        // Normalisation : on retire les diacritiques et on met en minuscules.
        let normalized = trimmedQuery.folding(options: [.diacriticInsensitive], locale: .current).lowercased()

        // Détection du mode de transport mentionné dans la requête
        // (ex: "métro 1", "rer a", "tram t3a", "bus 91").
        // Si un mode est détecté, on l'utilise pour filtrer/prioriser les résultats.
        // L'ordre compte : les mots-clés plus longs doivent être testés en premier
        // (ex: "tramway" avant "tram") pour éviter de tronquer "tramway" en "way".
        let modeKeywords: [(keyword: String, mode: TransportMode)] = [
            ("métro", .metro), ("metro", .metro),
            ("rer", .rer),
            ("tramway", .tramway), ("tram", .tramway),
            ("transilien", .transilien), ("train", .transilien),
            ("noctilien", .noctilien),
            ("bus", .bus),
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

        // Le terme de recherche effectif : si on a détecté un mode et retiré
        // le mot-clé, on cherche sur le reste (ex: "métro 1" -> cherche "1").
        // Si pas de mode détecté, on cherche sur la requête normale.
        // Si le reste est vide (ex: juste "métro"), on retourne toutes les
        // lignes du mode détecté, triées par nom.
        let effectiveQuery = detectedMode == nil ? normalized : queryWithoutMode

        lineResults = allLines.filter { line in
            guard !line.isSubstitutionService else { return false }

            // Si un mode est détecté dans la requête, on filtre par mode.
            if let mode = detectedMode {
                // Pour le bus, on inclut aussi les noctiliens (même onglet).
                if mode == .bus, line.mode != .bus && line.mode != .noctilien { return false }
                // Pour .railShuttle (Orlyval/CDG VAL), on accepte les deux.
                if mode == .railShuttle, line.mode != .railShuttle && line.mode != .orlyval && line.mode != .cdgval { return false }
                if mode != .bus && mode != .railShuttle && line.mode != mode { return false }
            }

            // Si effectiveQuery est vide (juste un mot-clé de mode), on accepte tout.
            guard !effectiveQuery.isEmpty else { return true }

            let shortName = line.shortName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let name = line.name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let longName = line.longName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            let modeName = line.mode.rawValue.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)

            // Correspondance : shortName exact ou contenu dans name/longName/mode.
            return shortName.contains(effectiveQuery)
                || name.contains(effectiveQuery)
                || longName.contains(effectiveQuery)
                || modeName.contains(effectiveQuery)
        }
        .sorted {
            // Tri intelligent : prioriser les lignes ferroviaires (métro/RER/tram/transilien)
            // sur les bus quand la recherche est ambiguë (ex: "1" peut être métro 1 ou bus 1).
            let lhsPriority = lineRankPriority($0, query: effectiveQuery, detectedMode: detectedMode)
            let rhsPriority = lineRankPriority($1, query: effectiveQuery, detectedMode: detectedMode)
            if lhsPriority != rhsPriority {
                return lhsPriority > rhsPriority
            }
            return $0.shortName.localizedStandardCompare($1.shortName) == .orderedAscending
        }
        .prefix(12)
        .map { $0 }

        stopResults = (try? await searchedStops) ?? []
    }

    /// Score de priorité pour le tri des résultats de recherche de lignes.
    /// Plus le score est élevé, plus la ligne est pertinente.
    private func lineRankPriority(_ line: Line, query: String, detectedMode: TransportMode?) -> Int {
        var score = 0

        // 1. Correspondance exacte du shortName = score maximal
        let shortName = line.shortName.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if !query.isEmpty && shortName == query { score += 100 }

        // 2. shortName commence par la requête
        if !query.isEmpty && shortName.hasPrefix(query) { score += 50 }

        // 3. Prioriser les modes ferroviaires sur les bus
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

        // 4. Si un mode a été détecté dans la requête, bonus pour le mode correspondant
        if let mode = detectedMode {
            if line.mode == mode { score += 40 }
            if mode == .bus && (line.mode == .bus || line.mode == .noctilien) { score += 40 }
            if mode == .railShuttle && (line.mode == .railShuttle || line.mode == .orlyval || line.mode == .cdgval) { score += 40 }
        }

        return score
    }
}

struct FavoritesTabView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \FavoriteStop.dateAdded, order: .reverse) private var favoriteStops: [FavoriteStop]
    @Query(sort: \FavoriteLine.dateAdded, order: .reverse) private var favoriteLines: [FavoriteLine]
    @Query(sort: \RecentSearch.date, order: .reverse) private var recentSearches: [RecentSearch]
    
    @State private var viewModel = FavoritesManagementViewModel()
    @State private var selectedStop: StopArea?
    @State private var routePlanningViewModel: RoutesViewModel? = nil
    @State private var isResolvingFavorite = false
    @ObservedObject private var notificationRouter = NotificationRouter.shared
    
    private var trimmedQuery: String {
        viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Même barre de recherche Liquid Glass que sur l'onglet Accueil.
                GlassSearchBar(
                    placeholder: "Rechercher un arrêt ou une ligne",
                    text: $viewModel.query
                )
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 4)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        if !trimmedQuery.isEmpty {
                            sectionHeader("Résultats")
                            if viewModel.isLoading {
                                HStack {
                                    ProgressView()
                                    Text("Recherche…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(12)
                                .glassCard(cornerRadius: 14)
                            } else if !viewModel.stopResults.isEmpty || !viewModel.lineResults.isEmpty {
                                ForEach(viewModel.stopResults) { stop in
                                    FavoriteStopSearchRow(stop: stop)
                                        .padding(12)
                                        .glassCard(cornerRadius: 14)
                                }

                                ForEach(viewModel.lineResults) { line in
                                    FavoriteLineSearchRow(line: line)
                                        .padding(12)
                                        .glassCard(cornerRadius: 14)
                                }
                            } else {
                                Text("Aucun résultat")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !favoriteLines.isEmpty {
                            sectionHeader("Lignes")
                            ForEach(favoriteLines) { fav in
                                FavoriteLineRow(favorite: fav) {
                                    modelContext.delete(fav)
                                    Task {
                                        await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
                                    }
                                }
                                .padding(12)
                                .glassCard(cornerRadius: 14)
                            }
                        }

                        if !favoriteStops.isEmpty {
                            sectionHeader("Arrêts")
                            ForEach(favoriteStops) { fav in
                                FavoriteStopRow(favorite: fav, onSelect: { favorite in
                                    openStopDetail(favorite)
                                }, onRoute: { favorite in
                                    planRouteToFavorite(favorite)
                                }, onDelete: {
                                    modelContext.delete(fav)
                                    Task {
                                        await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
                                    }
                                })
                                .padding(12)
                                .glassCard(cornerRadius: 14)
                            }
                        }

                        // MARK: - Recherches récentes
                        if !recentSearches.isEmpty {
                            sectionHeader("Recherches récentes")
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(recentSearches.prefix(5)) { search in
                                    HStack(spacing: 10) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28)
                                        Text(search.query)
                                            .font(.subheadline)
                                        Spacer()
                                    }
                                }
                                Button("Effacer l'historique", role: .destructive) {
                                    recentSearches.forEach { modelContext.delete($0) }
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.red)
                            }
                            .padding(12)
                            .glassCard(cornerRadius: 14)
                        }

                        // MARK: - Empty state
                        if favoriteStops.isEmpty && favoriteLines.isEmpty {
                            VStack(spacing: 16) {
                                Image(systemName: "star.circle")
                                    .font(.system(size: 50))
                                    .foregroundStyle(Color.idfmGold.opacity(0.6))

                                Text("Aucun favori")
                                    .font(.title3.weight(.semibold))

                                Text("Ajoute des arrêts ou des lignes en favoris\npour les retrouver rapidement ici.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                }
                .scrollDismissesKeyboard(.immediately)
            }
            .background(Color(.systemBackground))
            .navigationTitle("Favoris")
            .keyboardDismissToolbar()
            .task(id: viewModel.query) {
                let query = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else {
                    viewModel.stopResults = []
                    viewModel.lineResults = []
                    viewModel.isLoading = false
                    return
                }

                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await viewModel.updateResults()
            }
            // Même fiche "prochains passages" que lorsqu'on tape un résultat de
            // recherche d'arrêt (carte, page d'accueil...), pour rester cohérent.
            .sheet(item: $selectedStop) { stop in
                StopDetailSheet(stop: stop)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.ultraThinMaterial)
            }
            .sheet(item: $routePlanningViewModel) { vm in
                JourneyResultsSheet(viewModel: vm)
            }
            .overlay {
                if isResolvingFavorite {
                    ProgressView()
                        .padding(20)
                        .glassCard(cornerRadius: 16)
                }
            }
            // Tap sur la notification d'un arrêt favori : ouvre directement
            // la même fiche que si on tapait cet arrêt dans la liste.
            .onAppear { openPendingStopIfNeeded() }
            .onChange(of: notificationRouter.pendingStopId) { _, _ in openPendingStopIfNeeded() }
        }
    }

    private func openPendingStopIfNeeded() {
        guard let stopId = notificationRouter.pendingStopId,
              let favorite = favoriteStops.first(where: { $0.stopId == stopId }) else { return }
        notificationRouter.pendingStopId = nil
        openStopDetail(favorite)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
    }

    private func openStopDetail(_ favorite: FavoriteStop) {
        guard !isResolvingFavorite else { return }
        isResolvingFavorite = true
        Task {
            defer { isResolvingFavorite = false }
            if let stop = try? await IDFMService.shared.stopArea(id: favorite.stopId) {
                selectedStop = stop
            }
        }
    }

    private func planRouteToFavorite(_ favorite: FavoriteStop) {
        let vm = RoutesViewModel()
        let toPlace = Journey.Place(
            name: favorite.customName ?? favorite.stopName,
            id: favorite.stopId,
            embeddedType: "stop_area",
            stopArea: nil,
            stopPoint: nil,
            address: nil,
            poi: nil,
            coord: Coordinates(lat: favorite.lat, lon: favorite.lon)
        )
        Task {
            await vm.planRoute(to: toPlace)
        }
        routePlanningViewModel = vm
    }
}

struct FavoriteStopButton: View {
    let stop: StopArea
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \FavoriteStop.dateAdded, order: .reverse) private var favoriteStops: [FavoriteStop]

    private var isFavorite: Bool {
        favoriteStops.contains { $0.stopId == stop.id }
    }

    var body: some View {
        Button {
            toggleFavorite()
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? Color.idfmGold : .secondary)
        }
        .buttonStyle(.borderless)
    }

    private func toggleFavorite() {
        if let existing = favoriteStops.first(where: { $0.stopId == stop.id }) {
            modelContext.delete(existing)
        } else {
            modelContext.insert(FavoriteStop(stop: stop))
        }
    }
}

struct FavoriteLineButton: View {
    let line: Line
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \FavoriteLine.dateAdded, order: .reverse) private var favoriteLines: [FavoriteLine]

    private var isFavorite: Bool {
        favoriteLines.contains { $0.lineId == line.id }
    }

    var body: some View {
        Button {
            toggleFavorite()
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isFavorite ? Color.idfmGold : .secondary)
        }
        .buttonStyle(.borderless)
    }

    private func toggleFavorite() {
        if let existing = favoriteLines.first(where: { $0.lineId == line.id }) {
            modelContext.delete(existing)
        } else {
            modelContext.insert(FavoriteLine(line: line))
        }
    }
}

struct FavoriteStopSearchRow: View {
    let stop: StopArea

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(stop.mainMode.color.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: stop.mainMode.icon)
                    .foregroundStyle(stop.mainMode.color)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(stop.name ?? "Arrêt inconnu")
                    .font(.subheadline.weight(.semibold))
                Text(stop.label ?? stop.id)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            FavoriteStopButton(stop: stop)
        }
        .padding(.vertical, 4)
    }
}

struct FavoriteLineSearchRow: View {
    let line: Line

    var body: some View {
        HStack(spacing: 12) {
            LineBadgeView(line: line)

            VStack(alignment: .leading, spacing: 4) {
                Text("Ligne \(line.shortName)")
                    .font(.subheadline.weight(.semibold))
                Text(line.longName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            FavoriteLineButton(line: line)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Favorite Stop Row

struct FavoriteStopRow: View {
    let favorite: FavoriteStop
    let onSelect: (FavoriteStop) -> Void
    let onRoute: (FavoriteStop) -> Void
    let onDelete: () -> Void
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(favorite.customName ?? favorite.stopName)
                    .font(.subheadline.weight(.semibold))

                if let dist = LocationService.shared.formattedDistance(
                    from: Coordinates(lat: favorite.lat, lon: favorite.lon)
                ) {
                    Label(dist, systemImage: "location.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.idfmBlue)
                }
            }

            Spacer()

            // Bouton direct Itinéraire depuis ma position
            Button {
                onRoute(favorite)
            } label: {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.subheadline)
                    .foregroundStyle(Color.idfmBlue)
                    .padding(7)
                    .background(Color.idfmBlue.opacity(0.12))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Itinéraire depuis ma position")

            // Alerte notif
            Button {
                favorite.notificationsEnabled.toggle()
                if favorite.notificationsEnabled {
                    requestNotificationPermission()
                }
                Task {
                    await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
                }
            } label: {
                Image(systemName: favorite.notificationsEnabled ? "bell.fill" : "bell.slash")
                    .font(.subheadline)
                    .foregroundStyle(favorite.notificationsEnabled ? Color.idfmBlue : .secondary)
            }
            .buttonStyle(.plain)

            Button {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)

            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onSelect(favorite)
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }
}

struct QuickDepartureChip: View {
    let departure: Departure
    
    var body: some View {
        HStack(spacing: 4) {
            // Mini badge ligne
            Text(departure.displayInformations.code)
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(TransportPresentation.lineBackgroundColor(for: departure.displayInformations))
                .foregroundStyle(TransportPresentation.lineForegroundColor(for: departure.displayInformations))
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(.black.opacity(0.12), lineWidth: 1)
                )
            
            Text("\(departure.stopDateTime.minutesUntilDeparture)min")
                .font(.caption.weight(.medium))
                .foregroundStyle(departure.stopDateTime.minutesUntilDeparture <= 2 ? .orange : .primary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Favorite Line Row

struct FavoriteLineRow: View {
    let favorite: FavoriteLine
    let onDelete: () -> Void
    @Environment(\.modelContext) private var modelContext
    @ObservedObject private var notificationRouter = NotificationRouter.shared
    @State private var disruptions: [Disruption] = []
    @State private var isLoading = true
    @State private var showDisruptionsSheet = false
    
    var body: some View {
        HStack(spacing: 12) {
            // Badge ligne (reconstruit depuis les data sauvegardées)
            Text(favorite.lineName)
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color(hex: favorite.lineColor))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(minWidth: 40)
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Ligne \(favorite.lineName)")
                    .font(.subheadline.weight(.medium))
                
                if isLoading {
                    Label("Vérification du trafic…", systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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

            Button {
                favorite.notificationsEnabled.toggle()
                if favorite.notificationsEnabled {
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                }
                Task {
                    await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
                }
            } label: {
                Image(systemName: favorite.notificationsEnabled ? "bell.fill" : "bell.slash")
                    .font(.subheadline)
                    .foregroundStyle(favorite.notificationsEnabled ? Color.idfmBlue : .secondary)
            }
            .buttonStyle(.plain)

            Button {
                onDelete()
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline)
                    .foregroundStyle(.red)
            }
            .buttonStyle(.plain)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !disruptions.isEmpty else { return }
            showDisruptionsSheet = true
        }
        .task {
            await loadDisruptions()
        }
        // Tap sur la notification de cette ligne : ouvre directement le
        // même détail que si on tapait la ligne dans la liste. Le contenu
        // (disruptions) se met à jour tout seul dès que loadDisruptions()
        // ci-dessus a fini, même s'il n'a pas encore fini au moment où la
        // feuille s'ouvre (ForEach observe déjà `disruptions`).
        .onAppear { openIfPending(notificationRouter.pendingLineId) }
        .onChange(of: notificationRouter.pendingLineId) { _, newValue in openIfPending(newValue) }
        .sheet(isPresented: $showDisruptionsSheet) {
            NavigationStack {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(disruptions) { disruption in
                            TrafficDisruptionCard(disruption: disruption, lineReferences: [])
                        }
                    }
                    .padding()
                }
                .navigationTitle("Ligne \(favorite.lineName)")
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

    private func openIfPending(_ lineId: String?) {
        guard let lineId, lineId == favorite.lineId else { return }
        notificationRouter.pendingLineId = nil
        showDisruptionsSheet = true
    }

    private func loadDisruptions() async {
        if TrafficViewModel.shared.isTrafficLoaded {
            disruptions = TrafficViewModel.shared.disruptions(forLineId: favorite.lineId)
            isLoading = false
            return
        }

        let cached = TrafficViewModel.shared.disruptions(forLineId: favorite.lineId)
        if !cached.isEmpty {
            disruptions = cached
            isLoading = false
            return
        }

        isLoading = true
        defer { isLoading = false }

        let fetched = ((try? await IDFMService.shared.disruptions(forLine: favorite.lineId)) ?? [])
            .filter(\.isTrafficRelevant)
        disruptions = fetched
        TrafficViewModel.shared.setDisruptions(fetched, for: favorite.lineId)
    }
}
// MARK: - Traffic Disruption Card

struct TrafficDisruptionCard: View {
    let disruption: Disruption
    let lineReferences: [Line] // Conservé pour la compatibilité d'initialisation

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.headline)
                
                Text(disruption.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.orange)
            }

            ForEach(disruption.displayMessages, id: \.self) { msg in
                Text(msg)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
        }
        .padding(14)
        .glassCard(cornerRadius: 16)
    }
}
