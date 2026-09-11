import SwiftUI
import SwiftData

@main
struct TransportIDFApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    @AppStorage("appearanceMode") private var appearanceMode = AppAppearanceMode.system.rawValue
    @AppStorage("prefersLargerText") private var prefersLargerText = false
    @AppStorage("reduceMotionEnabled") private var reduceMotionEnabled = false
    @AppStorage("highContrastEnabled") private var highContrastEnabled = false

    // MARK: - Configuration
    // (Plus de clé API ici — voir Core/AppServerConfig.swift : toutes les
    // requêtes PRIM passent maintenant par ton propre serveur.)

    private static let sharedModelContainer: ModelContainer = {
        let schema = Schema([
            FavoriteStop.self,
            FavoriteLine.self,
            CachedDeparture.self,
            RecentSearch.self,
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)

        do {
            return try ModelContainer(for: schema, configurations: [config])
        } catch {
            // Une migration qui échoue (ex: nouvel attribut obligatoire sans
            // valeur par défaut inline sur une version précédente) ne doit
            // plus jamais planter l'app entièrement : on supprime le fichier
            // de données local corrompu et on repart d'un magasin vide.
            // Ça perd les favoris/l'historique locaux, mais c'est largement
            // préférable à une app qui ne s'ouvre plus du tout.
            print("⚠️ ModelContainer: échec de création (\(error)), tentative de réinitialisation du stockage local...")

            let storeURL = config.url
            if FileManager.default.fileExists(atPath: storeURL.path) {
                try? FileManager.default.removeItem(at: storeURL)
                // SwiftData peut aussi créer des fichiers -wal/-shm associés.
                for suffix in ["-wal", "-shm"] {
                    let sideFile = URL(fileURLWithPath: storeURL.path + suffix)
                    try? FileManager.default.removeItem(at: sideFile)
                }
            }

            if let container = try? ModelContainer(for: schema, configurations: [config]) {
                return container
            }

            // Dernier repli : stockage en mémoire uniquement, pour que l'app
            // reste au moins utilisable le temps de cette session.
            let fallbackConfig = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
            guard let fallbackContainer = try? ModelContainer(for: schema, configurations: [fallbackConfig]) else {
                fatalError("Impossible de créer le ModelContainer, même en mémoire.")
            }
            return fallbackContainer
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .modelContainer(Self.sharedModelContainer)
                .preferredColorScheme(AppAppearanceMode(rawValue: appearanceMode)?.colorScheme)
                .modifier(AppAccessibilityPreferencesModifier(
                    prefersLargerText: prefersLargerText,
                    reduceMotionEnabled: reduceMotionEnabled,
                    highContrastEnabled: highContrastEnabled
                ))
                .onAppear {
                    BackgroundTaskScheduler.scheduleNextRefresh()
                }
        }
        .backgroundTask(.appRefresh(BackgroundTaskScheduler.taskIdentifier)) {
            let context = ModelContext(Self.sharedModelContainer)
            await TrafficNotificationService.shared.checkFavoritesForDisruptions(modelContext: context)
            BackgroundTaskScheduler.scheduleNextRefresh()
        }
    }
}

private struct AppAccessibilityPreferencesModifier: ViewModifier {
    let prefersLargerText: Bool
    let reduceMotionEnabled: Bool
    let highContrastEnabled: Bool

    func body(content: Content) -> some View {
        configuredContent(content)
            .contrast(highContrastEnabled ? 1.25 : 1.0)
            .transaction { transaction in
                if reduceMotionEnabled {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
    }

    @ViewBuilder
    private func configuredContent(_ content: Content) -> some View {
        if prefersLargerText {
            content.dynamicTypeSize(.accessibility2 ... .accessibility5)
        } else {
            content
        }
    }
}
