import SwiftUI
import SwiftData
import CoreLocation
import UIKit
import UserNotifications

struct ContentView: View {
    @State private var selectedTab: Tab = .explore
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var notificationRouter = NotificationRouter.shared
    
    enum Tab: String, CaseIterable {
        case explore  = "location.circle"
        case favorites = "star"
        case traffic = "exclamationmark.triangle"
        case settings = "gearshape"
        
        var label: String {
            switch self {
            case .explore:   return "Accueil"
            case .favorites: return "Favoris"
            case .settings:  return "Réglages"
            case .traffic:   return "Trafic"
            }
        }
    }
    
    var body: some View {
        configuredTabView
    }

    @ViewBuilder
    private var configuredTabView: some View {
        let tabView = TabView(selection: $selectedTab) {
            LazyTabContent(isActive: selectedTab == .explore) {
                ExploreHubTabView()
            }
                .tabItem {
                    Label("Accueil", systemImage: "location.circle.fill")
                }
                .tag(Tab.explore)
            LazyTabContent(isActive: selectedTab == .favorites) {
                FavoritesTabView()
            }
                .tabItem {
                    Label("Favoris", systemImage: "star.fill")
                }
                .tag(Tab.favorites)
            LazyTabContent(isActive: selectedTab == .traffic) {
                TrafficTabView()
            }
                .tabItem {
                    Label("Trafic", systemImage: "exclamationmark.triangle.fill")
                }
                .tag(Tab.traffic)
            LazyTabContent(isActive: selectedTab == .settings) {
                SettingsTabView()
            }
                .tabItem {
                    Label("Réglages", systemImage: "gearshape.fill")
                }
                .tag(Tab.settings)
        }
        // Enregistre l'appareil dès la réception asynchrone du token APNs
        .onReceive(NotificationCenter.default.publisher(for: .apnsTokenReceived)) { _ in
            Task {
                await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
            }
        }
        .task {
            let locationService = LocationService.shared

            // Demande la permission si nécessaire et rafraîchit la position
            await locationService.requestPermissionIfNeeded()
            await locationService.refreshCurrentLocation()

            // Si l'autorisation est accordée, centre immédiatement sur l'utilisateur
            if locationService.isAuthorized {
                NotificationCenter.default.post(name: .centerMapOnUserRequested, object: nil)
            }

            // Enregistre l'appareil auprès du serveur de push si le token est déjà disponible
            if AppDelegate.apnsDeviceToken != nil {
                await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
            }

            // Précharge le trafic et vérifie les favoris de façon non bloquante
            Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                await TrafficViewModel.shared.loadData()
                await TrafficNotificationService.shared.checkFavoritesForDisruptions(modelContext: modelContext)
            }
        }
        // Retente l'enregistrement à chaque retour au premier plan
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task {
                await TrafficNotificationService.shared.registerDeviceWithServer(modelContext: modelContext)
            }
        }
        // Tap sur une notification de perturbation : bascule sur les favoris
        .onChange(of: notificationRouter.pendingLineId) { _, newValue in
            guard newValue != nil else { return }
            selectedTab = .favorites
        }
        .onChange(of: notificationRouter.pendingStopId) { _, newValue in
            guard newValue != nil else { return }
            selectedTab = .favorites
        }

        if #available(iOS 26.0, *) {
            tabView
                .tabViewStyle(.sidebarAdaptable)
                .tint(.idfmBlue)
        } else {
            tabView
                .tint(.idfmBlue)
        }
    }
}

private struct LazyTabContent<Content: View>: View {
    let isActive: Bool
    @ViewBuilder let content: () -> Content
    @State private var hasLoaded = false

    var body: some View {
        Group {
            if isActive || hasLoaded {
                content()
                    .opacity(isActive ? 1 : 0)
                    .allowsHitTesting(isActive)
            } else {
                Color.clear
            }
        }
        .onChange(of: isActive) { _, active in
            if active { hasLoaded = true }
        }
        .onAppear {
            if isActive { hasLoaded = true }
        }
    }
}

private extension Notification.Name {
    static let centerMapOnUserRequested = Notification.Name("centerMapOnUserRequested")
}

#Preview {
    ContentView()
        .modelContainer(for: [FavoriteStop.self, FavoriteLine.self], inMemory: true)
}
