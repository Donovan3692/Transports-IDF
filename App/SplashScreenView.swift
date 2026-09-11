import SwiftUI

/// Écran de lancement affiché brièvement à chaque ouverture de l'app :
/// logo en haut, un train/bus/tram différent (et maintenant bien plus long)
/// qui roule à chaque lancement au milieu, et un indicateur de chargement en
/// bas. Transition en flou vers l'accueil une fois le chargement terminé.
struct SplashScreenView: View {
    let onFinished: () -> Void

    @State private var vehicleOffset: CGFloat = -260
    @State private var logoOpacity: Double = 0
    @State private var logoScale: CGFloat = 0.9

    private let vehicleKind: VehicleKind = SplashScreenView.randomVehicleKind()

    var body: some View {
        ZStack {
            // Fond qui suit le mode de l'app (clair/sombre/système) au lieu
            // d'un bleu fixe : couleur système adaptative, entièrement
            // opaque dans les deux cas.
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                // Logo de l'app
                Image("SplashLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 16, y: 8)
                    .opacity(logoOpacity)
                    .scaleEffect(logoScale)

                Spacer()

                // Véhicule qui roule (différent à chaque ouverture de l'app)
                GeometryReader { geo in
                    RollingVehicleView(kind: vehicleKind)
                        .offset(x: vehicleOffset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onAppear {
                            vehicleOffset = -260
                            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: false)) {
                                vehicleOffset = geo.size.width + 260
                            }
                        }
                }
                .frame(height: 50)
                .padding(.bottom, 28)

                // Chargement
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.idfmBlue)
                        .controlSize(.regular)

                    Text("Chargement en cours…")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .padding(.horizontal, 32)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.5)) {
                logoOpacity = 1
                logoScale = 1
            }
        }
        .task {
            // Durée minimale simple, juste le temps de voir le véhicule
            // rouler avant de passer à l'accueil.
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            onFinished()
        }
    }

    enum VehicleKind {
        case train, tram, bus
    }

    /// Un mode de transport différent à chaque ouverture de l'app.
    private static func randomVehicleKind() -> VehicleKind {
        [.train, .tram, .bus].randomElement() ?? .train
    }
}

/// Véhicule qui roule, dessiné entièrement en formes SwiftUI (aucune icône
/// système) pour éviter tout décalage dû aux marges internes variables des
/// SF Symbols, qui cassaient l'illusion de wagons connectés.
struct RollingVehicleView: View {
    let kind: SplashScreenView.VehicleKind

    var body: some View {
        switch kind {
        case .train:
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { index in
                    TrainCarView(isFront: index == 0, width: 40, height: 26)
                }
            }
        case .tram:
            HStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    TrainCarView(isFront: index == 0, width: 46, height: 28)
                }
            }
        case .bus:
            BusBodyView()
        }
    }
}

/// Un wagon (utilisé pour train et tram) : rectangle plein avec 1 ou 2
/// fenêtres selon qu'il s'agit du wagon de tête ou d'un wagon "normal".
private struct TrainCarView: View {
    var isFront: Bool
    var width: CGFloat
    var height: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.idfmBlue)
            .frame(width: width, height: height)
            .overlay(
                HStack(spacing: 4) {
                    ForEach(0..<(isFront ? 1 : 2), id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.white)
                            .frame(width: isFront ? 16 : 10, height: 12)
                    }
                }
            )
    }
}

/// Un bus : un seul long véhicule (contrairement au train/tram, un bus n'a
/// pas de wagons détachables), avec plusieurs fenêtres pour qu'il paraisse
/// tout aussi long que le train.
private struct BusBodyView: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.idfmBlue)
            .frame(width: 150, height: 32)
            .overlay(
                HStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 18, height: 15)
                    }
                }
                .padding(.horizontal, 14)
            )
    }
}

/// Vue racine : affiche le splash screen puis bascule vers le contenu
/// principal de l'app avec une transition en flou.
struct RootView: View {
    @State private var showSplash = true

    var body: some View {
        ZStack {
            ContentView()

            if showSplash {
                SplashScreenView {
                    withAnimation(.smooth(duration: 0.75, extraBounce: 0.02)) {
                        showSplash = false
                    }
                }
                .transition(.blurReplace.combined(with: .scale(1.04)))
                .zIndex(1)
            }
        }
    }
}

