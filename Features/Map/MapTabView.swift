import SwiftUI
import MapKit
import SwiftData

// MARK: - MapTabView

struct MapTabView: View {
    @State private var viewModel = MapViewModel()
    @State private var showStopSheet = false
    @State private var showFilters = false
    @State private var mapStyle: MapStyle = .standard
    
    var body: some View {
        ZStack(alignment: .bottom) {
            // MARK: - Carte principale
            Map(position: $viewModel.mapPosition) {
                
                // Marqueur position utilisateur
                UserAnnotation()
                
                // Arrêts à proximité
                ForEach(viewModel.nearbyStops) { stop in
                    Annotation(
                        stop.shortName,
                        coordinate: stop.coordinate,
                        anchor: .bottom
                    ) {
                        StopMarkerView(stop: stop, isSelected: viewModel.selectedStop?.id == stop.id)
                            .onTapGesture {
                                viewModel.selectStop(stop)
                                showStopSheet = true
                            }
                    }
                }
            }
            .mapStyle(mapStyle)
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                viewModel.scheduleLoadNearbyStops(coordinate: context.region.center)
            }
            .task {
                await viewModel.loadNearbyStops()
            }
            .ignoresSafeArea()
            // Top-left close button overlay (independent of bottom overlays)
            VStack {
                HStack {
                    Button {
                        // If the sheet is open, close it first
                        if showStopSheet {
                            showStopSheet = false
                        }
                        // Clear the selection as well
                        viewModel.selectedStop = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .padding(10)
                            .adaptiveGlass(in: Circle())
                    }
                    .accessibilityLabel("Fermer")
                    .padding(.leading, 16)
                    .padding(.top, 16)

                    Spacer()
                }
                Spacer()
            }
            .ignoresSafeArea(edges: [.top])
            // MARK: - Overlays Liquid Glass
            VStack(spacing: 0) {
                // Barre de filtres (modes de transport)
                FilterBarView(viewModel: viewModel, showFilters: $showFilters)
                    .padding(.horizontal)
                    .padding(.top, 60)
                
                Spacer()
                
                // Mini-fiche arrêt sélectionné (si pas de sheet)
                if let selected = viewModel.selectedStop, !showStopSheet {
                    SelectedStopMiniCard(stop: selected) {
                        showStopSheet = true
                    } onDismiss: {
                        viewModel.selectedStop = nil
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 100)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .sheet(isPresented: $showStopSheet) {
            if let stop = viewModel.selectedStop {
                StopDetailSheet(stop: stop)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.ultraThinMaterial)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: viewModel.selectedStop?.id)
    }
}

// MARK: - Stop Marker

struct StopMarkerView: View {
    let stop: StopArea
    let isSelected: Bool
    
    var body: some View {
        ZStack {
            Circle()
                .fill(stop.mainMode.color)
                .frame(width: isSelected ? 44 : 32, height: isSelected ? 44 : 32)
                .shadow(color: stop.mainMode.color.opacity(0.4), radius: isSelected ? 8 : 4)
            
            Image(systemName: stop.mainMode.icon)
                .font(.system(size: isSelected ? 18 : 13, weight: .semibold))
                .foregroundStyle(.white)
        }
        .overlay(
            Circle()
                .stroke(.white, lineWidth: isSelected ? 3 : 1.5)
        )
        .scaleEffect(isSelected ? 1.15 : 1.0)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isSelected)
    }
}

// MARK: - Filter Bar

struct FilterBarView: View {
    @Bindable var viewModel: MapViewModel
    @Binding var showFilters: Bool
    
    private let allModes: [TransportMode] = [.metro, .rer, .tramway, .bus, .transilien, .noctilien]
    private let radiusOptions: [Int] = [250, 500, 900, 1500, 2500]
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Sélecteur de rayon de recherche
                Menu {
                    Picker("Rayon de recherche", selection: Binding(
                        get: { viewModel.searchRadius },
                        set: { viewModel.setSearchRadius($0) }
                    )) {
                        ForEach(radiusOptions, id: \.self) { radius in
                            Text(radiusLabel(radius)).tag(radius)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                        Text(radiusLabel(viewModel.searchRadius))
                            .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.idfmBlue.opacity(0.12))
                    .foregroundStyle(Color.idfmBlue)
                    .clipShape(Capsule())
                }

                Divider()
                    .frame(height: 18)

                // Bouton "Tous"
                FilterChip(
                    label: "Tous",
                    icon: "tram.circle.fill",
                    isSelected: viewModel.showAllModes,
                    color: .idfmBlue
                ) {
                    viewModel.selectedModes.removeAll()
                }
                
                ForEach(allModes, id: \.self) { mode in
                    FilterChip(
                        label: mode.rawValue,
                        icon: mode.icon,
                        isSelected: viewModel.selectedModes.contains(mode),
                        color: mode.color
                    ) {
                        viewModel.toggleMode(mode)
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .adaptiveGlass(in: Capsule())
    }

    private func radiusLabel(_ radius: Int) -> String {
        guard radius >= 1000 else { return "\(radius) m" }
        let km = Double(radius) / 1000
        let formatted = km.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", km)
            : String(format: "%.1f", km).replacingOccurrences(of: ".", with: ",")
        return "\(formatted) km"
    }
}

struct FilterChip: View {
    let label: String
    let icon: String
    let isSelected: Bool
    let color: Color
    let action: () -> Void
    
    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                Text(label)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? color : Color.clear)
            .foregroundStyle(isSelected ? .white : .primary)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.2), value: isSelected)
    }
}

// MARK: - Selected Stop Mini Card

struct SelectedStopMiniCard: View {
    let stop: StopArea
    let onTap: () -> Void
    let onDismiss: () -> Void
    
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(stop.shortName)
                    .font(.headline)
                    .lineLimit(1)
                
                // Badges des lignes
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(stop.lines.prefix(8)) { line in
                            LineBadgeView(line: line)
                        }
                    }
                }
            }
            
            Spacer()
            
            VStack(spacing: 8) {
                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                
                Button("Départs", action: onTap)
                    .font(.caption.weight(.semibold))
                    .glassButtonStyle(prominent: true, tint: .idfmBlue)
                    .controlSize(.small)
            }
        }
        .padding(16)
        .glassCard(cornerRadius: 20)
        .onTapGesture(perform: onTap)
    }
}

// MARK: - Stop Detail Sheet

struct StopDetailSheet: View {
    let stop: StopArea
    @State private var departures: [Departure] = []
    @State private var isLoading = true
    @State private var error: Error?
    @State private var selectedLine: Line?
    @State private var journeyRoutesViewModel: RoutesViewModel? = nil
    
    private let realtimeService = RealtimeService.shared
    
    var displayedDepartures: [Departure] {
        if let line = selectedLine {
            return departures.filter { $0.displayInformations.lineId == line.id }
        }
        return departures
    }
    
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    
                    // En-tête arrêt
                    StopHeaderView(stop: stop)

                    // Action Itinéraire direct depuis ma position
                    Button {
                        planRouteToStop()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                                .font(.body.weight(.bold))
                            Text("Itinéraire depuis ma position")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.idfmBlue)
                        .foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    
                    // Sélecteur de ligne
                    if !stop.lines.isEmpty {
                        LinePickerView(
                            lines: stop.lines,
                            selectedLine: $selectedLine
                        )
                    }
                    
                    // Départs
                    DepartureListContent(
                        departures: displayedDepartures,
                        isLoading: isLoading,
                        error: error,
                        badgeSize: .large
                    )
                    
                    // Infos perturbations
                    DisruptionBannerView(lines: stop.lines)
                }
                .padding()
            }
            .navigationTitle(stop.shortName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await loadDepartures() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .tint(.idfmBlue)
                }
            }
        }
        .sheet(item: $journeyRoutesViewModel) { vm in
            JourneyResultsSheet(viewModel: vm)
        }
        .task {
            await loadDepartures()
            realtimeService.subscribe(stopId: stop.id)
        }
        .onDisappear {
            realtimeService.unsubscribe(stopId: stop.id)
        }
        // Sync avec les départs temps réel
        .onChange(of: realtimeService.activeDepartureSubscriptions[stop.id]?.map(\.id) ?? []) { _, _ in
            if let updatedDepartures = realtimeService.activeDepartureSubscriptions[stop.id] {
                departures = updatedDepartures
            }
        }
    }
    
    private func planRouteToStop() {
        let vm = RoutesViewModel()
        let toPlace = Journey.Place(
            name: stop.shortName,
            id: stop.id,
            embeddedType: "stop_area",
            stopArea: stop,
            stopPoint: nil,
            address: nil,
            poi: nil,
            coord: stop.coord
        )
        Task {
            await vm.planRoute(to: toPlace)
        }
        journeyRoutesViewModel = vm
    }
    
    private func loadDepartures() async {
        isLoading = true
        error = nil
        do {
            departures = try await IDFMService.shared.departures(from: stop.id)
        } catch {
            self.error = error
        }
        isLoading = false
    }
}

// MARK: - Stop Header

struct StopHeaderView: View {
    let stop: StopArea
    @Environment(\.modelContext) private var modelContext
    
    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text(stop.shortName)
                    .font(.title2.weight(.bold))
                
                if let region = stop.administrativeRegions.first {
                    Label(region.label, systemImage: "mappin")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                
                // Distance
                if let dist = LocationService.shared.formattedDistance(from: stop.coord) {
                    Label(dist, systemImage: "location.fill")
                        .font(.caption)
                        .foregroundStyle(Color.idfmBlue)
                }
            }
            
            Spacer()
            
            // Mode badge
            ZStack {
                Circle()
                    .fill(stop.mainMode.color.opacity(0.15))
                    .frame(width: 52, height: 52)
                Image(systemName: stop.mainMode.icon)
                    .font(.title2)
                    .foregroundStyle(stop.mainMode.color)
            }
        }
    }
}

// MARK: - Line Picker

struct LinePickerView: View {
    let lines: [Line]
    @Binding var selectedLine: Line?
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lignes")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // "Toutes"
                    Button {
                        selectedLine = nil
                    } label: {
                        Text("Toutes")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(selectedLine == nil ? Color.idfmBlue : Color.secondary.opacity(0.15))
                            .foregroundStyle(selectedLine == nil ? .white : .primary)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    
                    ForEach(lines) { line in
                        HStack(spacing: 4) {
                            Button {
                                selectedLine = line
                            } label: {
                                LineBadgeView(line: line, isSelected: selectedLine?.id == line.id, size: .large)
                            }
                            .buttonStyle(.plain)

                            FavoriteLineButton(line: line)
                        }
                    }
                }
            }
        }
    }
}
