import SwiftUI
import SwiftData

// MARK: - DeparturesViewModel

@MainActor
@Observable
final class DeparturesViewModel {
    
    // MARK: - State
    var searchQuery = ""
    var searchResults: [StopArea] = []
    var isSearching = false
    
    var selectedStop: StopArea?
    var departures: [Departure] = []
    var isLoadingDepartures = false
    var departureError: Error?
    
    var selectedModeFilter: TransportMode?
    var isRefreshing = false
    
    // MARK: - Services
    private let idfmService = IDFMService.shared
    private let locationService = LocationService.shared
    private let realtimeService = RealtimeService.shared
    private var hasPrepared = false
    
    

    var filteredDepartures: [Departure] {
        guard let mode = selectedModeFilter else { return departures }
        return departures.filter { departure in
            let commercialMode = departure.displayInformations.commercialMode.lowercased()
            return commercialMode.contains(mode.rawValue.lowercased())
        }
    }
    
    var nearbyStopsForPicker: [StopArea] = []

    func prepare() async {
        guard !hasPrepared else { return }
        hasPrepared = true
        await loadNearbyStops()

        guard locationService.isAuthorized, locationService.currentCoordinates == nil else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.locationService.refreshCurrentLocation()
            await self.loadNearbyStops()
        }
    }
    
    // MARK: - Init with nearby stops
    func loadNearbyStops() async {
        do {
            let coord = locationService.currentCoordinates ?? locationService.safeCoordinates
            nearbyStopsForPicker = try await idfmService.nearbyStops(
                lat: coord.lat, lon: coord.lon, radius: 500, count: 10
            )
            if selectedStop == nil, let first = nearbyStopsForPicker.first {
                await selectStop(first)
            }
        } catch { }
    }
    
    // MARK: - Stop selection
    func selectStop(_ stop: StopArea) async {
        if let prev = selectedStop {
            realtimeService.unsubscribe(stopId: prev.id)
        }
        selectedStop = stop
        await loadDepartures()
        realtimeService.subscribe(stopId: stop.id)
    }
    
    // MARK: - Departures
    func loadDepartures() async {
        guard let stop = selectedStop else { return }
        isLoadingDepartures = true
        departureError = nil
        do {
            departures = try await idfmService.departures(from: stop.id, count: 30)
        } catch {
            departureError = error
        }
        isLoadingDepartures = false
    }
    
    func refresh() async {
        isRefreshing = true
        await loadDepartures()
        isRefreshing = false
    }
    
    // MARK: - Search (Remplace l'ancienne fonction par celle-ci)[span_2](start_span)[span_2](end_span)
    func search(_ query: String) async {
        guard !Task.isCancelled else { return }

        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            searchResults = []
            return
        }
        
        isSearching = true
        departureError = nil // On réinitialise l'erreur avant de chercher[span_3](start_span)[span_3](end_span)
        
        do {
            let results = try await idfmService.searchStopAreas(
                query: query,
                near: locationService.currentCoordinates ?? locationService.safeCoordinates,
                count: 12
            )
            guard !Task.isCancelled else { return }
            searchResults = results
        } catch {
            guard !Task.isCancelled else { return }
            // En cas d'erreur de décodage ou réseau, on vide la liste pour ne pas bloquer l'UI[span_4](start_span)[span_4](end_span)
            searchResults = []
            departureError = error
            print("❌ Erreur lors de la recherche: \(error.localizedDescription)")
        }
        
        isSearching = false
    }

    // MARK: - Realtime sync
    func syncWithRealtime(stopId: String) {
        if let realtimeDepartures = realtimeService.activeDepartureSubscriptions[stopId] {
            departures = realtimeDepartures
        }
    }
}

// MARK: - DeparturesTabView

struct DeparturesTabView: View {
    @State private var viewModel = DeparturesViewModel()
    @State private var showStopPicker = false
    
    var body: some View {
        NavigationStack {
            ZStack {
                if viewModel.selectedStop == nil {
                    EmptyDeparturesView {
                        showStopPicker = true
                    }
                } else {
                    DeparturesBoardView(viewModel: viewModel)
                }
            }
            .navigationTitle("Départs")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if let stop = viewModel.selectedStop {
                        Button(stop.shortName) {
                            showStopPicker = true
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.idfmBlue)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await viewModel.refresh() }
                    } label: {
                        if viewModel.isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .tint(.idfmBlue)
                }
            }
            .sheet(isPresented: $showStopPicker) {
                StopPickerSheet(viewModel: viewModel)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.ultraThinMaterial)
            }
            .task {
                await viewModel.prepare()
            }
            .onChange(of: viewModel.selectedStop?.id) { _, stopId in
                guard let stopId else { return }
                viewModel.syncWithRealtime(stopId: stopId)
            }
            .onChange(of: LocationService.shared.currentCoordinates?.lat) { _, _ in
                Task { await viewModel.loadNearbyStops() }
            }
        }
    }
}

// MARK: - Departures Board

struct DeparturesBoardView: View {
    @Bindable var viewModel: DeparturesViewModel
    let realtimeService = RealtimeService.shared
    
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                
                // Header arrêt
                if let stop = viewModel.selectedStop {
                    DepartureBoardHeader(stop: stop, realtimeService: realtimeService)
                        .padding(.horizontal)
                        .padding(.bottom, 8)
                }
                
                // Filtres mode
                ModePillsFilterView(selectedMode: $viewModel.selectedModeFilter)
                    .padding(.horizontal)
                    .padding(.bottom, 12)
                
                // Liste départs
                if viewModel.isLoadingDepartures && viewModel.departures.isEmpty {
                    ForEach(0..<8, id: \.self) { _ in
                        DepartureRowSkeleton()
                    }
                } else if let error = viewModel.departureError {
                    ErrorView(error: error) {
                        Task { await viewModel.loadDepartures() }
                    }
                    .padding()
                } else if viewModel.filteredDepartures.isEmpty {
                    ContentUnavailableView(
                        "Aucun départ",
                        systemImage: "tram.fill",
                        description: Text("Aucun départ prévu dans l'heure")
                    )
                    .padding(.top, 40)
                } else {
                    ForEach(viewModel.filteredDepartures) { departure in
                        DepartureRowView(departure: departure)
                            .padding(.horizontal)
                        Divider().padding(.leading, 72)
                    }
                }
            }
            .padding(.top, 8)
        }
        .refreshable {
            await viewModel.refresh()
        }
    }
}

// MARK: - Departure Board Header

struct DepartureBoardHeader: View {
    let stop: StopArea
    let realtimeService: RealtimeService
    
    private var nextTwoDepartures: [Departure] {
        let all = RealtimeService.shared.activeDepartureSubscriptions[stop.id] ?? []
        return Array(all.prefix(2))
    }
    
    var lastUpdate: String {
        realtimeService.lastUpdateText(for: stop.id)
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(stop.shortName)
                        .font(.title3.weight(.bold))
                        .lineLimit(1)
                    
                    if let region = stop.administrativeRegions.first {
                        Text(region.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                
                // Indicateur temps réel
                HStack(spacing: 4) {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)
                        .overlay(
                            Circle()
                                .stroke(.green.opacity(0.4), lineWidth: 3)
                                .scaleEffect(1.5)
                        )
                    Text("Temps réel")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            
            // Lignes
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(stop.lines.prefix(10)) { line in
                        LineBadgeView(line: line)
                    }
                }
            }
            
            if !nextTwoDepartures.isEmpty {
                HStack(spacing: 8) {
                    ForEach(nextTwoDepartures) { dep in
                        QuickDepartureChip(departure: dep)
                    }
                    Spacer()
                }
            }
            
            Text("Mis à jour \(lastUpdate)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .glassCard(cornerRadius: 16)
    }
}

// MARK: - Departure Row

struct DepartureRowView: View {
    let departure: Departure
    var badgeSize: LineBadgeView.BadgeSize = .medium
    
    var minutesText: String {
        let mins = departure.stopDateTime.minutesUntilDeparture
        if mins == 0 { return departure.displayInformations.physicalMode.arrivedAtStopLabel }
        if mins == 1 { return "1 min" }
        return "\(mins) min"
    }
    
    var timeColor: Color {
        let mins = departure.stopDateTime.minutesUntilDeparture
        if departure.stopDateTime.isCancelled { return .red }
        if mins <= 1 { return .idfmOrange }
        if mins <= 3 { return .idfmOrange }
        return .primary
    }
    
    var body: some View {
        HStack(spacing: 12) {
            // Badge ligne
            LineBadgeView(line: nil, info: departure.displayInformations, size: badgeSize)
                .frame(width: badgeSize == .large ? 56 : 44)
            
            // Direction
            VStack(alignment: .leading, spacing: 2) {
                Text(departure.displayInformations.direction)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                
                // Heure théorique
                if let date = departure.stopDateTime.baseDepartureDate {
                    Text(date.formatted(.dateTime.hour().minute()))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            
            Spacer()
            
            // Temps restant
            VStack(alignment: .trailing, spacing: 2) {
                if departure.stopDateTime.isCancelled {
                    Text("Supprimé")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                } else {
                    Text(minutesText)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(timeColor)
                    
                    if departure.stopDateTime.isDelayed {
                        let delayMin = Int(departure.stopDateTime.delay / 60)
                        Text("+\(delayMin) min")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .opacity(departure.stopDateTime.isCancelled ? 0.5 : 1.0)
    }
}

// MARK: - Skeleton

struct DepartureRowSkeleton: View {
    @State private var isAnimating = false
    
    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 44, height: 44)
            
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 180, height: 14)
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.1))
                    .frame(width: 80, height: 11)
            }
            
            Spacer()
            
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 50, height: 18)
        }
        .padding(.horizontal)
        .padding(.vertical, 12)
        .opacity(isAnimating ? 0.4 : 1.0)
        .animation(.easeInOut(duration: 0.9).repeatForever(), value: isAnimating)
        .onAppear { isAnimating = true }
    }
}

// MARK: - Mode Pills Filter

struct ModePillsFilterView: View {
    @Binding var selectedMode: TransportMode?
    let modes: [TransportMode] = [.metro, .rer, .tramway, .bus, .transilien]
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ModeFilterPill(label: "Tous", color: .idfmBlue, isSelected: selectedMode == nil) {
                    selectedMode = nil
                }
                ForEach(modes, id: \.self) { mode in
                    ModeFilterPill(label: mode.rawValue, color: mode.color, isSelected: selectedMode == mode) {
                        selectedMode = selectedMode == mode ? nil : mode
                    }
                }
            }
        }
    }
}

struct ModeFilterPill: View {
    let label: String
    let color: Color
    let isSelected: Bool
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? color : color.opacity(0.12))
                .foregroundStyle(isSelected ? .white : color)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

// MARK: - Stop Picker Sheet

struct StopPickerSheet: View {
    @Bindable var viewModel: DeparturesViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    
    var body: some View {
        NavigationStack {
            List {
                // Arrêts proches
                if !viewModel.nearbyStopsForPicker.isEmpty && searchText.isEmpty {
                    Section("À proximité") {
                        ForEach(viewModel.nearbyStopsForPicker) { stop in
                            StopPickerRow(stop: stop) {
                                Task {
                                    await viewModel.selectStop(stop)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                
                // Résultats de recherche
                if !viewModel.searchResults.isEmpty {
                    Section("Résultats") {
                        ForEach(viewModel.searchResults) { stop in
                            StopPickerRow(stop: stop) {
                                Task {
                                    await viewModel.selectStop(stop)
                                    dismiss()
                                }
                            }
                        }
                    }
                }
                
                if viewModel.isSearching {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
            .navigationTitle("Choisir un arrêt")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Rechercher un arrêt...")
            .task(id: searchText) {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

                guard !query.isEmpty else {
                    viewModel.searchResults = []
                    viewModel.isSearching = false
                    return
                }

                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await viewModel.search(query)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fermer") { dismiss() }
                        .tint(.idfmBlue)
                }
            }
        }
    }
}

struct StopPickerRow: View {
    let stop: StopArea
    let action: () -> Void
    
    var body: some View {
        HStack(spacing: 12) {
            Button(action: action) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(stop.mainMode.color.opacity(0.15))
                            .frame(width: 40, height: 40)
                        Image(systemName: stop.mainMode.icon)
                            .foregroundStyle(stop.mainMode.color)
                            .font(.system(size: 16))
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(stop.name ?? "Arrêt inconnu")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)

                        Text(stop.label ?? stop.id)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        HStack(spacing: 4) {
                            ForEach(stop.lines.prefix(5)) { line in
                                LineBadgeView(line: line)
                                    .scaleEffect(0.75)
                            }
                        }
                    }

                    Spacer()

                    if let dist = LocationService.shared.formattedDistance(from: stop.coord) {
                        Text(dist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)

            FavoriteStopButton(stop: stop)
                .padding(.trailing, 4)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Empty State

struct EmptyDeparturesView: View {
    let onSelectStop: () -> Void
    
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "tram.fill")
                .font(.system(size: 60))
                .foregroundStyle(Color.idfmBlue.opacity(0.5))
            
            Text("Aucun arrêt sélectionné")
                .font(.title3.weight(.semibold))
            
            Text("Choisis un arrêt pour voir\nles prochains départs en temps réel")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            
            Button("Choisir un arrêt", action: onSelectStop)
                .glassButtonStyle(prominent: true, tint: .idfmBlue)
        }
        .padding()
    }
}

// MARK: - Disruption Banner

struct DisruptionBannerView: View {
    let lines: [Line]
    @State private var disruptions: [Disruption] = []
    
    var body: some View {
        let activeDisruptions = disruptions.filter { $0.isActive && $0.isTrafficRelevant }
        if !activeDisruptions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Perturbations en cours", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                
                ForEach(activeDisruptions) { disruption in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(disruption.displayTitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)

                        if let firstMsg = disruption.displayMessages.first {
                            Text(firstMsg)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(10)
                    .adaptiveGlass(cornerRadius: 10, tint: .orange)
                }
            }
            .padding(14)
            .adaptiveGlass(cornerRadius: 14, tint: .orange)
            .task {
                let lineIDs = Set(lines.map(\.id))
                guard !lineIDs.isEmpty else { return }

                let allDisruptions = (try? await IDFMService.shared.disruptions()) ?? []
                disruptions = allDisruptions.filter { disruption in
                    (disruption.impactedObjects ?? []).contains { impactedObject in
                        lineIDs.contains(impactedObject.id)
                    }
                }
            }
        }
    }
}

// MARK: - Error View

struct ErrorView: View {
    let error: Error
    let retry: () -> Void
    
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.slash")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text(error.localizedDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Réessayer", action: retry)
                .glassButtonStyle(tint: .idfmBlue)
        }
    }
}

// MARK: - Departure List Content

struct DepartureListContent: View {
    let departures: [Departure]
    let isLoading: Bool
    let error: Error?
    var badgeSize: LineBadgeView.BadgeSize = .medium
    
    var body: some View {
        if isLoading && departures.isEmpty {
            ForEach(0..<5, id: \.self) { _ in
                DepartureRowSkeleton()
            }
        } else if let error = error {
            ErrorView(error: error) { }
                .padding()
        } else if departures.isEmpty {
            ContentUnavailableView("Aucun départ", systemImage: "tram")
                .padding()
        } else {
            VStack(spacing: 0) {
                ForEach(departures) { departure in
                    DepartureRowView(departure: departure, badgeSize: badgeSize)
                    Divider().padding(.leading, 56)
                }
            }
        }
    }
}
