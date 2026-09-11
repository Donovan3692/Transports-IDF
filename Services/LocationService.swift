import CoreLocation
import Combine
import SwiftUI

// MARK: - LocationService

@MainActor
@Observable
final class LocationService: NSObject, CLLocationManagerDelegate {
    
    static let shared = LocationService()
    
    // MARK: - Published State
    var currentLocation: CLLocation?
    var currentCoordinates: Coordinates?
    var authorizationStatus: CLAuthorizationStatus = .notDetermined
    var isAuthorized: Bool { authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways }
    var locationError: Error?
    var isUpdating = false
    
    // Paris par défaut si pas de localisation
    var safeCoordinates: Coordinates {
        currentCoordinates ?? Coordinates(lat: 48.8566, lon: 2.3522)
    }
    
    var safeLocation: CLLocation {
        currentLocation ?? CLLocation(latitude: 48.8566, longitude: 2.3522)
    }
    
    // MARK: - Private
    private let manager = CLLocationManager()
    private var continuations: [CheckedContinuation<CLLocation, Error>] = []
    private var authorizationContinuations: [CheckedContinuation<CLAuthorizationStatus, Never>] = []
    
    // MARK: - Init
    private override init() {
        super.init()
        manager.delegate = self
        // ATTENTION : kCLLocationAccuracyHundredMeters + distanceFilter = 100
        // signifie que l'appareil doit bouger de 100 mètres avant de re-déclencher une mise à jour.
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 100
        manager.activityType = .otherNavigation
        manager.pausesLocationUpdatesAutomatically = true
        
        authorizationStatus = manager.authorizationStatus
        
        // FIX : Au lieu de forcer un requestLocation() à l'aveugle,
        // on lance les mises à jour en continu UNIQUEMENT si l'utilisateur a déjà donné son accord.
        if authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
            isUpdating = true
        }
    }


    
    // MARK: - Public API
    
    /// Demande les permissions et commence la localisation
    func requestPermission() {
        authorizationStatus = manager.authorizationStatus

        switch manager.authorizationStatus {
        case .notDetermined:
            locationError = nil
            DispatchQueue.main.async { [weak self] in
                self?.manager.requestWhenInUseAuthorization()
            }
        case .denied, .restricted:
            locationError = LocationError.denied
        case .authorizedWhenInUse, .authorizedAlways:
            manager.requestLocation()
            startUpdating()
        @unknown default:
            break
        }
    }

    @discardableResult
    func requestPermissionIfNeeded() async -> CLAuthorizationStatus {
        authorizationStatus = manager.authorizationStatus

        switch manager.authorizationStatus {
        case .notDetermined:
            locationError = nil
            manager.requestWhenInUseAuthorization()
            return await waitForAuthorizationChange()
        case .denied, .restricted:
            locationError = LocationError.denied
            return manager.authorizationStatus
        case .authorizedWhenInUse, .authorizedAlways:
            locationError = nil
            startUpdating()
            return manager.authorizationStatus
        @unknown default:
            return manager.authorizationStatus
        }
    }
    
    func startUpdating() {
        guard isAuthorized, !isUpdating else { return }
        isUpdating = true
        manager.requestLocation()
        manager.startUpdatingLocation()
    }
    
    func stopUpdating() {
        isUpdating = false
        manager.stopUpdatingLocation()
    }
    
    /// One-shot: récupère la position actuelle (async/await)
    func currentLocation() async throws -> CLLocation {
        if let loc = currentLocation, loc.timestamp.timeIntervalSinceNow > -30 {
            return loc // Réutilise si récente (< 30s)
        }
        
        return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
            manager.requestLocation()
        }
    }

    @discardableResult
    func refreshCurrentLocation() async -> Coordinates {
        await requestPermissionIfNeeded()

        guard isAuthorized else {
            return safeCoordinates
        }

        if let location = try? await currentLocation() {
            return Coordinates(
                lat: location.coordinate.latitude,
                lon: location.coordinate.longitude
            )
        }

        return safeCoordinates
    }
    
    /// Distance depuis la position actuelle
    func distance(from coord: Coordinates) -> CLLocationDistance? {
        guard let loc = currentLocation else { return nil }
        return loc.distance(from: coord.clLocation)
    }
    
    /// Formatage distance humaine
    func formattedDistance(from coord: Coordinates) -> String? {
        guard let d = distance(from: coord) else { return nil }
        if d < 1000 {
            return "\(Int(d)) m"
        } else {
            return String(format: "%.1f km", d / 1000)
        }
    }
    
    // MARK: - CLLocationManagerDelegate
    
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        
        currentLocation = location
        currentCoordinates = Coordinates(lat: location.coordinate.latitude, lon: location.coordinate.longitude)
        locationError = nil
        
        // Résoudre les continuations en attente
        for continuation in continuations {
            continuation.resume(returning: location)
        }
        continuations.removeAll()
        
        isUpdating = true
    }
    
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        isUpdating = false
        locationError = error
        for continuation in continuations {
            continuation.resume(throwing: error)
        }
        continuations.removeAll()
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus

        let continuations = authorizationContinuations
        authorizationContinuations.removeAll()
        continuations.forEach { $0.resume(returning: manager.authorizationStatus) }

        if isAuthorized {
            locationError = nil
            startUpdating()
        } else if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            locationError = LocationError.denied
            stopUpdating()
        } else {
            stopUpdating()
        }
    }

    private func waitForAuthorizationChange() async -> CLAuthorizationStatus {
        await withCheckedContinuation { continuation in
            authorizationContinuations.append(continuation)
        }
    }
    
    // MARK: - Errors
    
    enum LocationError: LocalizedError {
        case denied
        case unavailable
        
        var errorDescription: String? {
            switch self {
            case .denied:
                return "L'accès à la localisation a été refusé. Active-le dans Réglages."
            case .unavailable:
                return "La localisation n'est pas disponible."
            }
        }
    }
}
