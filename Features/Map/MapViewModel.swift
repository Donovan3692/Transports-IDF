import SwiftUI
import MapKit
import CoreLocation

// MARK: - MapViewModel

@MainActor
@Observable
final class MapViewModel {
    
    // MARK: - Map State
    var mapPosition: MapCameraPosition = .automatic
    var selectedStop: StopArea?
    var nearbyStops: [StopArea] = []
    var isLoadingStops = false
    var error: Error?
    
    // Filtres
    var selectedModes: Set<TransportMode> = []
    var showAllModes: Bool { selectedModes.isEmpty }
    
    // Rayon de recherche, partagé avec le réglage "Recherche d'arrêts" (onglet Réglages)
    static let searchRadiusDefaultsKey = "nearbyStopsSearchRadius"
    var searchRadius: Int = UserDefaults.standard.integer(forKey: MapViewModel.searchRadiusDefaultsKey) > 0
        ? UserDefaults.standard.integer(forKey: MapViewModel.searchRadiusDefaultsKey)
        : 900
    
    // MARK: - Dependencies
    private let locationService = LocationService.shared
    private let idfmService = IDFMService.shared
    private var pendingLoadTask: Task<Void, Never>?
    private var lastRequestedCoordinate: CLLocationCoordinate2D?
    private var detailTasks: [String: Task<Void, Never>] = [:]
    private var defaultsObserver: NSObjectProtocol?

    init() {
        // Se resynchronise si le réglage est changé depuis l'onglet Réglages
        // pendant que la carte est déjà affichée (même app, en mémoire).
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let stored = UserDefaults.standard.integer(forKey: MapViewModel.searchRadiusDefaultsKey)
                let resolved = stored > 0 ? stored : 900
                if resolved != self.searchRadius {
                    self.searchRadius = resolved
                    self.scheduleLoadNearbyStops(coordinate: self.lastRequestedCoordinate, debounceNanoseconds: 150_000_000, force: true)
                }
            }
        }
    }

    isolated deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
    }
    
    // MARK: - Fetch nearby stops
    
    func loadNearbyStops(coordinate: CLLocationCoordinate2D? = nil) async {
        let coord: CLLocationCoordinate2D
        if let coordinate = coordinate {
            coord = coordinate
        } else {
            let refreshed = await locationService.refreshCurrentLocation()
            coord = CLLocationCoordinate2D(latitude: refreshed.lat, longitude: refreshed.lon)
        }

        isLoadingStops = true
        error = nil
        lastRequestedCoordinate = coord
        mapPosition = .region(MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 0.03, longitudeDelta: 0.03)
        ))

        do {
            nearbyStops = try await idfmService.nearbyStops(
                lat: coord.latitude,
                lon: coord.longitude,
                radius: searchRadius,
                count: 16,
                modes: Array(selectedModes),
                includeLines: false
            )
        } catch {
            self.error = error
        }

        isLoadingStops = false
    }

    func scheduleLoadNearbyStops(
        coordinate: CLLocationCoordinate2D? = nil,
        debounceNanoseconds: UInt64 = 300_000_000,
        force: Bool = false
    ) {
        let targetCoordinate = coordinate ?? LocationService.shared.currentLocation?.coordinate
        if !force, let targetCoordinate, shouldSkipReload(for: targetCoordinate) {
            return
        }

        pendingLoadTask?.cancel()
        pendingLoadTask = Task { [weak self] in
            guard let self else { return }

            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }

            guard !Task.isCancelled else { return }
            await self.loadNearbyStops(coordinate: coordinate)
        }
    }
    
    func toggleMode(_ mode: TransportMode) {
        if selectedModes.contains(mode) {
            selectedModes.remove(mode)
        } else {
            selectedModes.insert(mode)
        }

        scheduleLoadNearbyStops(coordinate: lastRequestedCoordinate, debounceNanoseconds: 150_000_000, force: true)
    }

    func setSearchRadius(_ radius: Int) {
        guard radius != searchRadius else { return }
        searchRadius = radius
        UserDefaults.standard.set(radius, forKey: MapViewModel.searchRadiusDefaultsKey)
        scheduleLoadNearbyStops(coordinate: lastRequestedCoordinate, debounceNanoseconds: 150_000_000, force: true)
    }
    
    func selectStop(_ stop: StopArea) {
        selectedStop = stop
        loadDetailsIfNeeded(for: stop)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            mapPosition = .region(MKCoordinateRegion(
                center: stop.coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
            ))
        }
    }
    
    func centerOnUser() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            // MODIFICATION ICI : On force le fallback réactif
            let safeCoord = LocationService.shared.safeCoordinates
            mapPosition = .userLocation(fallback: .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: safeCoord.lat, longitude: safeCoord.lon),
                span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
            )))
        }
    }
    
    // Couleur du marqueur selon le mode principal
    func markerColor(for stop: StopArea) -> Color {
        stop.mainMode.color
    }

    private func shouldSkipReload(for coordinate: CLLocationCoordinate2D) -> Bool {
        guard let lastRequestedCoordinate else { return false }

        let previous = CLLocation(latitude: lastRequestedCoordinate.latitude, longitude: lastRequestedCoordinate.longitude)
        let current = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        return previous.distance(from: current) < 150
    }

    private func loadDetailsIfNeeded(for stop: StopArea) {
        guard stop.lines.isEmpty, detailTasks[stop.id] == nil else { return }

        detailTasks[stop.id] = Task { [weak self] in
            guard let self else { return }

            defer { self.detailTasks[stop.id] = nil }

            guard let detailedStop = try? await self.idfmService.stopArea(id: stop.id) else {
                return
            }

            if let index = self.nearbyStops.firstIndex(where: { $0.id == stop.id }) {
                self.nearbyStops[index] = detailedStop
            }

            if self.selectedStop?.id == stop.id {
                self.selectedStop = detailedStop
            }
        }
    }
}

// MARK: - StopAnnotation (pour MapKit)

struct StopAnnotation: Identifiable {
    let id: String
    let stop: StopArea
    var coordinate: CLLocationCoordinate2D { stop.coordinate }
}
