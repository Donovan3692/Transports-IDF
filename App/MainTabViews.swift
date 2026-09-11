import SwiftUI
import MapKit
import SwiftData
import UIKit
import UserNotifications

enum AppAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "Système"
        case .light: return "Clair"
        case .dark: return "Sombre"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct ExploreHubTabView: View {
    var body: some View {
        NearbyTransitOverviewView()
    }
}

@MainActor
@Observable
final class NearbyTransitViewModel {
    var nearbyStops: [StopArea] = []
    var selectedStop: StopArea?
    var isLoading = false
    var error: Error?
    var mapPosition: MapCameraPosition = .userLocation(fallback: .region(
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 48.8566, longitude: 2.3522),
            span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
        )
    ))

    // MARK: - Services
    private let locationService = LocationService.shared
    private let idfmService = IDFMService.shared
    private var hasPrepared = false
    private var lineEnrichmentTask: Task<Void, Never>?
    private var lastCoordinates: Coordinates?
    private var defaultsObserver: NSObjectProtocol?
    private var nearbyStopsRadius: Int {
        let stored = UserDefaults.standard.integer(forKey: "nearbyStopsSearchRadius")
        return stored > 0 ? stored : 900
    }
    // ⚠️ Le nombre de résultats demandés à l'API (`count`) est indépendant du
    // rayon (`distance`) : Navitia s'arrête dès qu'il a trouvé `count` arrêts,
    // même si le rayon est bien plus large. Avec une valeur fixe (l'ancien
    // "= 6"), augmenter le rayon dans Réglages n'avait donc souvent aucun
    // effet visible — les 6 arrêts les plus proches suffisaient déjà à
    // remplir la limite bien avant le bord de la zone demandée. On fait donc
    // grandir `count` avec le rayon choisi, pour que les arrêts plus
    // lointains aient une chance d'apparaître.
    private var nearbyStopsCount: Int {
        min(50, max(10, nearbyStopsRadius / 50))
    }

    init() {
        // Recharge automatiquement les arrêts proches si le rayon de recherche
        // est modifié depuis l'onglet Réglages, sans attendre un pull-to-refresh.
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let coordinates = self.lastCoordinates else { return }
                Task { @MainActor in
                    await self.loadNearbyStops(for: coordinates)
                }
            }
        }
    }

    isolated deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }

    var authorizationStatus: CLAuthorizationStatus {
        locationService.authorizationStatus
    }

    var canRequestLocation: Bool {
        authorizationStatus == .notDetermined
    }

    var shouldShowPermissionCard: Bool {
        authorizationStatus == .notDetermined ||
        authorizationStatus == .denied ||
        authorizationStatus == .restricted
    }

    var permissionTitle: String {
        switch authorizationStatus {
        case .notDetermined:
            return "Localisation"
        case .denied, .restricted:
            return "Localisation désactivée"
        default:
            return "Localisation"
        }
    }

    var permissionMessage: String {
        switch authorizationStatus {
        case .notDetermined:
            return "Autorise la localisation pour voir les lignes autour de toi, les arrêts proches et les prochains passages."
        case .denied, .restricted:
            return "L'accès à la localisation est désactivé pour l'app. Ouvre les réglages iOS pour afficher les arrêts et passages autour de toi."
        default:
            return "Active la localisation pour voir les lignes autour de toi, les arrêts proches et les prochains passages."
        }
    }

    func prepare() async {
        guard !hasPrepared else { return }
        hasPrepared = true
        await loadInitialContent()
    }

    func reload(allowPermissionPrompt: Bool = false) async {
        isLoading = true
        error = nil

        let coordinates: Coordinates
        if allowPermissionPrompt {
            let requested = await requestLocation()
            coordinates = requested ?? locationService.safeCoordinates
        } else if locationService.isAuthorized {
            coordinates = await locationService.refreshCurrentLocation()
        } else {
            coordinates = locationService.safeCoordinates
        }

        await loadNearbyStops(for: coordinates)
    }

    func requestLocation() async -> Coordinates? {
        let status = await locationService.requestPermissionIfNeeded()

        guard status == .authorizedAlways || status == .authorizedWhenInUse else {
            return nil
        }

        return await locationService.refreshCurrentLocation()
    }

    func selectStop(_ stop: StopArea) {
        selectedStop = stop
    }

    private func loadInitialContent() async {
        isLoading = true
        error = nil
        let coordinates = await locationService.refreshCurrentLocation()
        await loadNearbyStops(for: coordinates)
    }

    private func loadNearbyStops(for coordinates: Coordinates) async {
        lastCoordinates = coordinates
        let center = CLLocationCoordinate2D(latitude: coordinates.lat, longitude: coordinates.lon)
        mapPosition = .region(
            MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
            )
        )

        do {
            nearbyStops = try await idfmService.nearbyStops(
                lat: coordinates.lat,
                lon: coordinates.lon,
                radius: nearbyStopsRadius,
                count: nearbyStopsCount,
                includeLines: false
            )
            isLoading = false
            enrichLinesForVisibleStops(nearbyStops)
        } catch {
            self.error = error
            isLoading = false
        }
    }

    private func enrichLinesForVisibleStops(_ stops: [StopArea]) {
        lineEnrichmentTask?.cancel()
        lineEnrichmentTask = Task { @MainActor [weak self] in
            guard let self else { return }

            let enrichedStops = await withTaskGroup(of: StopArea.self) { group in
                for stop in stops where stop.lines.isEmpty {
                    group.addTask { [self] in
                        let lines = (try? await self.idfmService.lines(forStop: stop.id)) ?? []
                        let modes = stop.modes.isEmpty ? Array(Set(lines.map(\.mode))) : stop.modes

                        return StopArea(
                            id: stop.id,
                            name: stop.name ?? stop.id,
                            label: stop.label ?? stop.name ?? stop.id,
                            coord: stop.coord,
                            lines: lines,
                            modes: modes,
                            administrativeRegions: stop.administrativeRegions
                        )
                    }
                }

                var enrichedStops: [StopArea] = []
                for await stop in group {
                    enrichedStops.append(stop)
                }
                return enrichedStops
            }

            guard !Task.isCancelled, !enrichedStops.isEmpty else { return }

            var stopsByID = Dictionary(uniqueKeysWithValues: nearbyStops.map { ($0.id, $0) })
            for stop in enrichedStops {
                stopsByID[stop.id] = stop
            }
            nearbyStops = nearbyStops.compactMap { stopsByID[$0.id] }
        }
    }
}

struct NearbyTransitOverviewView: View {
    @State private var viewModel = NearbyTransitViewModel()
    @State private var routesViewModel = RoutesViewModel()
    @State private var showJourneyResults = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if viewModel.shouldShowPermissionCard {
                        LocationPermissionCard(
                            title: viewModel.permissionTitle,
                            message: viewModel.permissionMessage,
                            canRequest: viewModel.canRequestLocation,
                            onRequest: {
                                Task { await viewModel.reload(allowPermissionPrompt: true) }
                            },
                            onOpenSettings: openAppSettings
                        )
                        .padding(.horizontal)
                    }

                    EmbeddedNearbyMapView(
                        mapPosition: $viewModel.mapPosition,
                        stops: viewModel.nearbyStops,
                        selectedStopID: viewModel.selectedStop?.id
                    ) { stop in
                        viewModel.selectStop(stop)
                    }
                    .padding(.horizontal)

                    // Recherche d'itinéraire (fusionnée depuis l'ancien
                    // onglet Itinéraires) : De/Vers, date/heure, Chercher.
                    JourneySearchPanel(viewModel: routesViewModel) {
                        showJourneyResults = true
                    }
                    .padding(.horizontal)

                    if !viewModel.nearbyStops.isEmpty {
                        NearbyTransitSummaryRow(stops: viewModel.nearbyStops)
                            .padding(.horizontal)
                    }

                    if viewModel.isLoading {
                        ProgressView("Chargement des lignes autour de toi…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.horizontal)
                    } else if let error = viewModel.error {
                        ErrorView(error: error) {
                            Task { await viewModel.reload() }
                        }
                        .padding(.horizontal)
                    } else if viewModel.nearbyStops.isEmpty {
                        ContentUnavailableView(
                            "Aucun arrêt proche",
                            systemImage: "tram.fill",
                            description: Text("Active la localisation ou réessaie plus tard.")
                        )
                        .padding(.top, 32)
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(viewModel.nearbyStops) { stop in
                                NearbyStopDeparturesCard(stop: stop) {
                                    viewModel.selectStop(stop)
                                }
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                .padding(.vertical)
            }
            .navigationTitle("Accueil")
            .navigationDestination(isPresented: $showJourneyResults) {
                JourneyResultsPage(viewModel: routesViewModel)
            }
            .task {
                await viewModel.prepare()
                await routesViewModel.prepare()
            }
            .refreshable {
                await viewModel.reload()
            }
            .onChange(of: LocationService.shared.authorizationStatus) { _, newValue in
                if (newValue == .authorizedAlways || newValue == .authorizedWhenInUse) && viewModel.nearbyStops.isEmpty {
                    Task { await viewModel.reload() }
                }
            }
            .sheet(item: $viewModel.selectedStop) { stop in
                StopDetailSheet(stop: stop)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.ultraThinMaterial)
            }
            .keyboardDismissToolbar()
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}

struct NearbyTransitSummaryRow: View {
    let stops: [StopArea]

    private var lineCount: Int {
        Set(stops.flatMap(\.lines).map(\.id)).count
    }

    private var modeCount: Int {
        Set(stops.flatMap(\.modes).map(\.rawValue)).count
    }

    var body: some View {
        HStack(spacing: 10) {
            NearbySummaryChip(
                title: "Arrêts proches",
                value: "\(stops.count)",
                systemImage: "mappin.circle.fill"
            )
            NearbySummaryChip(
                title: "Lignes visibles",
                value: "\(lineCount)",
                systemImage: "tram.fill"
            )
            NearbySummaryChip(
                title: "Modes",
                value: "\(modeCount)",
                systemImage: "square.stack.3d.up.fill"
            )
        }
    }
}

struct NearbySummaryChip: View {
    let title: String
    let value: String
    let systemImage: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(Color.idfmBlue)
            Text(value)
                .font(.headline)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 16)
    }
}

struct LocationPermissionCard: View {
    let title: String
    let message: String
    let canRequest: Bool
    let onRequest: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: "location.circle.fill")
                .font(.headline)
                .foregroundStyle(Color.idfmBlue)

            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack {
                if canRequest {
                    Button("Autoriser") {
                        onRequest()
                    }
                    .glassButtonStyle(prominent: true, tint: .idfmBlue)
                } else {
                    Button("Ouvrir Réglages") {
                        onOpenSettings()
                    }
                    .glassButtonStyle(prominent: true, tint: .idfmBlue)
                }

                Spacer()
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 18)
    }
}

// MARK: - Embedded Map (directement sur l'accueil, sans fenêtre séparée)

struct EmbeddedNearbyMapView: View {
    @Binding var mapPosition: MapCameraPosition
    let stops: [StopArea]
    let selectedStopID: String?
    let onSelectStop: (StopArea) -> Void

    @State private var showFullScreenMap = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Carte des arrêts proches")
                .font(.headline)

            Map(position: $mapPosition) {
                UserAnnotation()

                ForEach(stops) { stop in
                    Annotation(
                        stop.shortName,
                        coordinate: stop.coordinate,
                        anchor: .bottom
                    ) {
                        StopMarkerView(stop: stop, isSelected: selectedStopID == stop.id)
                            .onTapGesture {
                                onSelectStop(stop)
                            }
                    }
                }
            }
            .frame(height: 260)
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .overlay(alignment: .topLeading) {
                Button {
                    showFullScreenMap = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.idfmBlue)
                        .frame(width: 44, height: 44)
                        .adaptiveGlass(in: Circle())
                }
                .buttonStyle(.plain)
                .padding(10)
            }
            // Bouton "me recentrer" personnalisé (plutôt que le
            // MapUserLocationButton natif, qui s'affiche par défaut en BAS
            // à droite et casse toute symétrie) : positionné en miroir
            // exact du bouton d'agrandissement, même taille, même style.
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation {
                        mapPosition = .userLocation(fallback: .automatic)
                    }
                } label: {
                    Image(systemName: "location.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.idfmBlue)
                        .frame(width: 44, height: 44)
                        .adaptiveGlass(in: Circle())
                }
                .buttonStyle(.plain)
                .padding(10)
            }
        }
        .fullScreenCover(isPresented: $showFullScreenMap) {
            FullScreenNearbyMapView(
                mapPosition: $mapPosition,
                stops: stops,
                selectedStopID: selectedStopID,
                onSelectStop: { stop in
                    onSelectStop(stop)
                }
            )
        }
    }
}

struct FullScreenNearbyMapView: View {
    @Binding var mapPosition: MapCameraPosition
    let stops: [StopArea]
    let selectedStopID: String?
    let onSelectStop: (StopArea) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var displayedStops: [StopArea] = []
    @State private var searchText: String = ""
    @State private var searchResults: [StopArea] = []
    @State private var isSearching: Bool = false
    @State private var selectedStopForDepartures: StopArea?
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Map(position: $mapPosition) {
                    UserAnnotation()

                    ForEach(displayedStops) { stop in
                        Annotation(
                            stop.shortName,
                            coordinate: stop.coordinate,
                            anchor: .bottom
                        ) {
                            StopMarkerView(
                                stop: stop,
                                isSelected: (selectedStopForDepartures?.id ?? selectedStopID) == stop.id
                            )
                            .onTapGesture {
                                selectStop(stop)
                            }
                        }
                    }
                }
                .mapControls {
                    MapUserLocationButton()
                    MapCompass()
                    MapScaleView()
                }
                .ignoresSafeArea(edges: .bottom)

                // Barre de recherche en Liquid Glass et liste des suggestions
                VStack(spacing: 8) {
                    GlassSearchBar(
                        placeholder: "Rechercher un arrêt (ex: Châtelet, Bastille…)",
                        text: $searchText,
                        isFocused: $isSearchFocused,
                        onClear: {
                            searchResults = []
                        }
                    )

                    if isSearching {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Recherche en cours…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .adaptiveGlass(in: Capsule())
                    }

                    if !searchResults.isEmpty {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(searchResults) { stop in
                                    Button {
                                        selectStop(stop)
                                    } label: {
                                        HStack(spacing: 12) {
                                            ZStack {
                                                Circle()
                                                    .fill(stop.mainMode.color.opacity(0.15))
                                                    .frame(width: 34, height: 34)
                                                Image(systemName: stop.mainMode.icon)
                                                    .font(.system(size: 15, weight: .semibold))
                                                    .foregroundStyle(stop.mainMode.color)
                                            }

                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(stop.shortName)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)

                                                if let region = stop.administrativeRegions.first {
                                                    Text(region.label)
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                }
                                            }

                                            Spacer()

                                            if !stop.lines.isEmpty {
                                                HStack(spacing: 4) {
                                                    ForEach(stop.lines.prefix(3)) { line in
                                                        LineBadgeView(line: line, size: .small)
                                                    }
                                                }
                                            }

                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.bold))
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if stop.id != searchResults.last?.id {
                                        Divider().padding(.leading, 56)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 240)
                        .glassCard(cornerRadius: 16)
                        .shadow(color: .black.opacity(0.15), radius: 10, y: 5)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .navigationTitle("Carte des arrêts proches")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .sheet(item: $selectedStopForDepartures) { stop in
                StopDetailSheet(stop: stop)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.ultraThinMaterial)
            }
            .onAppear {
                if displayedStops.isEmpty {
                    displayedStops = stops
                }
            }
            .onChange(of: stops) { _, newStops in
                for s in newStops {
                    if !displayedStops.contains(where: { $0.id == s.id }) {
                        displayedStops.append(s)
                    }
                }
            }
            .task(id: searchText) {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else {
                    searchResults = []
                    isSearching = false
                    return
                }

                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                isSearching = true
                do {
                    let origin = LocationService.shared.currentCoordinates ?? LocationService.shared.safeCoordinates
                    let results = try await IDFMService.shared.searchStopAreas(
                        query: query,
                        near: origin,
                        count: 10
                    )
                    guard !Task.isCancelled else { return }
                    searchResults = results
                    isSearching = false
                } catch {
                    guard !Task.isCancelled else { return }
                    searchResults = []
                    isSearching = false
                }
            }
        }
    }

    private func selectStop(_ stop: StopArea) {
        isSearchFocused = false
        searchResults = []
        searchText = ""
        if !displayedStops.contains(where: { $0.id == stop.id }) {
            displayedStops.append(stop)
        }
        withAnimation(.easeInOut(duration: 0.4)) {
            mapPosition = .region(MKCoordinateRegion(
                center: stop.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.008, longitudeDelta: 0.008)
            ))
        }
        selectedStopForDepartures = stop
        onSelectStop(stop)
    }
}

struct NearbyStopDeparturesCard: View {
    let stop: StopArea
    let onOpen: () -> Void

    private var modeSummary: String {
        let labels = stop.modes.prefix(3).map(\.rawValue)
        return labels.isEmpty ? "Voir les prochains départs" : labels.joined(separator: " • ")
    }

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(stop.shortName)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            Image(systemName: "location.fill")
                                .foregroundStyle(Color.idfmBlue)

                            if let distance = LocationService.shared.formattedDistance(from: stop.coord) {
                                Text(distance)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(stop.lines.prefix(8)) { line in
                            LineBadgeView(line: line)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .foregroundStyle(Color.idfmBlue)
                    Text(modeSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text("Voir")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.idfmBlue)
                }
            }
            .padding(16)
            .glassCard(cornerRadius: 18)
        }
        .buttonStyle(.plain)
    }
}

struct SettingsTabView: View {
    @AppStorage("appearanceMode") private var appearanceMode = AppAppearanceMode.system.rawValue
    @AppStorage("prefersLargerText") private var prefersLargerText = false
    @AppStorage("reduceMotionEnabled") private var reduceMotionEnabled = false
    @AppStorage("highContrastEnabled") private var highContrastEnabled = false
    @AppStorage("nearbyStopsSearchRadius") private var nearbyStopsSearchRadius = 900

    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL

    @Query private var favoriteStops: [FavoriteStop]
    @Query private var favoriteLines: [FavoriteLine]
    @Query private var cachedDepartures: [CachedDeparture]
    @Query private var recentSearches: [RecentSearch]

    @State private var showClearCacheConfirmation = false
    @State private var notificationAuthorizationStatus: UNAuthorizationStatus = .notDetermined
    @State private var apnsDeviceTokenAvailable = false
    @State private var isRegisteringDevice = false
    @State private var lastRegistrationResult: String?
    @State private var showResetFavoritesConfirmation = false
    @State private var didClearCache = false

    private var versionString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
    }

    private var buildString: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SettingsCard(title: "Apparence") {
                        Picker("Thème", selection: $appearanceMode) {
                            ForEach(AppAppearanceMode.allCases) { mode in
                                Text(mode.title).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    SettingsCard(title: "Accessibilité") {
                        Toggle("Texte agrandi", isOn: $prefersLargerText)
                        Divider()
                        Toggle("Réduire les animations", isOn: $reduceMotionEnabled)
                        Divider()
                        Toggle("Contraste renforcé", isOn: $highContrastEnabled)

                        Text("Ces réglages s'appliquent à l'interface de l'app sans modifier les préférences système.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    SettingsCard(title: "Recherche d'arrêts") {
                        Picker("Zone de recherche", selection: $nearbyStopsSearchRadius) {
                            Text("250 m").tag(250)
                            Text("500 m").tag(500)
                            Text("900 m").tag(900)
                            Text("1,5 km").tag(1500)
                            Text("2,5 km").tag(2500)
                        }
                        .pickerStyle(.menu)
                        .tint(.idfmBlue)

                        Text("Rayon utilisé pour trouver les arrêts proches sur la carte de l'accueil.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    SettingsCard(title: "Autorisations") {
                        Button {
                            openAppSettings()
                        } label: {
                            Label("Position et notifications", systemImage: "gear")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.idfmBlue)

                        Divider()

                        LabeledContent("Notifications") {
                            Text(notificationStatusLabel)
                                .foregroundStyle(notificationStatusColor)
                        }

                        LabeledContent("Token push") {
                            Text(apnsDeviceTokenAvailable ? "Obtenu" : "Aucun")
                                .foregroundStyle(apnsDeviceTokenAvailable ? .green : .secondary)
                        }

                        if notificationAuthorizationStatus == .denied {
                            Text("Les notifications sont refusées au niveau iOS. Ouvre Réglages ci-dessus pour les réactiver — l'app ne peut pas les redemander elle-même une fois refusées.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if notificationAuthorizationStatus == .authorized && !apnsDeviceTokenAvailable {
                            Text("Notifications autorisées mais aucun token push obtenu pour l'instant : vérifie ta connexion internet, ou que l'app tourne bien sur un appareil réel (pas le simulateur).")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else if apnsDeviceTokenAvailable {
                            Divider()

                            Button {
                                Task {
                                    isRegisteringDevice = true
                                    await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
                                    lastRegistrationResult = "Enregistré le \(Date().formatted(date: .omitted, time: .shortened))"
                                    isRegisteringDevice = false
                                }
                            } label: {
                                if isRegisteringDevice {
                                    ProgressView()
                                } else {
                                    Label("Enregistrer auprès du serveur maintenant", systemImage: "arrow.triangle.2.circlepath")
                                }
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.idfmBlue)
                            .disabled(isRegisteringDevice)

                            if let lastRegistrationResult {
                                Text(lastRegistrationResult)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Text("C'est ce qui permet au serveur de savoir quelles lignes et arrêts favoris surveiller pour cet appareil. Se fait automatiquement au lancement et à chaque changement de favori — ce bouton sert juste à vérifier/forcer.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Text("La position sert à trouver les arrêts proches et calculer des itinéraires. Les notifications préviennent des perturbations sur tes arrêts favoris (icône cloche).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .task {
                        await refreshNotificationStatus()
                    }

                    SettingsCard(title: "Données") {
                        LabeledContent("Favoris (arrêts)", value: "\(favoriteStops.count)")
                        LabeledContent("Favoris (lignes)", value: "\(favoriteLines.count)")
                        LabeledContent("Recherches récentes", value: "\(recentSearches.count)")

                        Divider()

                        Button(role: .destructive) {
                            showClearCacheConfirmation = true
                        } label: {
                            Label("Effacer le cache et l'historique", systemImage: "trash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                        .confirmationDialog(
                            "Effacer le cache et l'historique de recherche ?",
                            isPresented: $showClearCacheConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button("Effacer", role: .destructive) {
                                clearCacheAndHistory()
                            }
                            Button("Annuler", role: .cancel) {}
                        } message: {
                            Text("Les favoris ne sont pas concernés.")
                        }

                        Button(role: .destructive) {
                            showResetFavoritesConfirmation = true
                        } label: {
                            Label("Supprimer tous les favoris", systemImage: "star.slash")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.red)
                        .disabled(favoriteStops.isEmpty && favoriteLines.isEmpty)
                        .confirmationDialog(
                            "Supprimer tous les favoris ?",
                            isPresented: $showResetFavoritesConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button("Supprimer", role: .destructive) {
                                resetFavorites()
                            }
                            Button("Annuler", role: .cancel) {}
                        } message: {
                            Text("Cette action est irréversible.")
                        }

                        if didClearCache {
                            Label("Cache effacé", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }

                    SettingsCard(title: "À propos") {
                        LabeledContent("Version", value: versionString)
                        LabeledContent("Build", value: buildString)
                        Text("Données : Île-de-France Mobilités, via l'API PRIM (Plateforme Réutilisation des Informations Multimodales).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    SettingsCard(title: "Support") {
                        // ⚠️ Remplace par ta vraie adresse de contact
                        Button {
                            if let url = URL(string: "mailto:donovan.herbe@gmail.com") {
                                openURL(url)
                            }
                        } label: {
                            Label("Signaler un problème", systemImage: "envelope")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.idfmBlue)

                        Divider()

                        Button {
                            if let url = URL(string: "https://discord.com/invite/n3z9d5SjgS") {
                                openURL(url)
                            }
                        } label: {
                            Label("Rejoindre le Discord", systemImage: "bubble.left.and.bubble.right.fill")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.idfmBlue)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical)
            }
            .background(Color(.systemBackground))
            .navigationTitle("Réglages")
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationAuthorizationStatus = settings.authorizationStatus
        apnsDeviceTokenAvailable = AppDelegate.apnsDeviceToken != nil
    }

    private var notificationStatusLabel: String {
        switch notificationAuthorizationStatus {
        case .authorized, .provisional, .ephemeral: return "Autorisées"
        case .denied: return "Refusées"
        case .notDetermined: return "Non demandées"
        @unknown default: return "Inconnu"
        }
    }

    private var notificationStatusColor: Color {
        switch notificationAuthorizationStatus {
        case .authorized, .provisional, .ephemeral: return .green
        case .denied: return .red
        default: return .secondary
        }
    }

    private func clearCacheAndHistory() {
        for departure in cachedDepartures {
            modelContext.delete(departure)
        }
        for search in recentSearches {
            modelContext.delete(search)
        }
        try? modelContext.save()
        didClearCache = true
    }

    private func resetFavorites() {
        for stop in favoriteStops {
            modelContext.delete(stop)
        }
        for line in favoriteLines {
            modelContext.delete(line)
        }
        try? modelContext.save()
    }
}

/// Carte Liquid Glass pour une section de Réglages : même contour gris fin
/// et même ombre que les cartes d'Accueil/Itinéraires (portés directement
/// par le contenu, pas par un `listRowBackground` qui les aurait rognés).
struct SettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title.uppercased())
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .glassCard(cornerRadius: 16)
    }
}
