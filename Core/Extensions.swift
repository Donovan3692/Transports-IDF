import SwiftUI
import Foundation
import UIKit

// MARK: - Clavier

extension View {
    /// Ajoute, au-dessus du clavier, un bouton "réduire le clavier" à la
    /// place du bouton "Entrée" — celui-ci ne fait rien d'utile sur un
    /// champ de recherche à une seule ligne, et beaucoup d'utilisateurs
    /// cherchent un vrai bouton pour fermer le clavier plutôt que de devoir
    /// taper ailleurs à l'écran.
    func keyboardDismissToolbar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil, from: nil, for: nil
                    )
                } label: {
                    Image(systemName: "keyboard.chevron.compact.down")
                }
                .tint(.idfmBlue)
            }
        }
    }
}

// MARK: - Colors IDFM officielles

extension Color {
    // Couleurs du système IDFM
    static let idfmBlue   = Color(hex: "0064B0")
    static let idfmRed    = Color(hex: "CD1E25")
    static let idfmOrange = Color(hex: "E55C00")
    static let idfmGreen  = Color(hex: "007A3D")
    static let idfmPurple = Color(hex: "7D2C8D")
    static let idfmGold   = Color(hex: "C8A900")
    static let idfmNavy   = Color(hex: "003189")
    
    // Couleurs officielles des lignes de Métro
    static let metroLine1  = Color(hex: "FFBE00")
    static let metroLine2  = Color(hex: "003CA6")
    static let metroLine3  = Color(hex: "837902")
    static let metroLine3b = Color(hex: "6EC4E8")
    static let metroLine4  = Color(hex: "BE418D")
    static let metroLine5  = Color(hex: "FF7E2E")
    static let metroLine6  = Color(hex: "6ECA97")
    static let metroLine7  = Color(hex: "FA9ABA")
    static let metroLine7b = Color(hex: "6ECA97")
    static let metroLine8  = Color(hex: "E19BDF")
    static let metroLine9  = Color(hex: "B6BD00")
    static let metroLine10 = Color(hex: "C9910A")
    static let metroLine11 = Color(hex: "704B1C")
    static let metroLine12 = Color(hex: "007852")
    static let metroLine13 = Color(hex: "6EC4E8")
    static let metroLine14 = Color(hex: "62259D")
    static let metroLine14b = Color(hex: "62259D") // Extension
    
    // RER
    static let rerA = Color(hex: "E2231A")
    static let rerB = Color(hex: "4FA5CD")
    static let rerC = Color(hex: "F0B52D")
    static let rerD = Color(hex: "249652")
    static let rerE = Color(hex: "BF83BC")
    
    // Tramways
    static let tramT1  = Color(hex: "0089C1")
    static let tramT2  = Color(hex: "C04191")
    static let tramT3a = Color(hex: "F2A60D")
    static let tramT3b = Color(hex: "F2A60D")
    static let tramT4  = Color(hex: "E9501B")
    static let tramT5  = Color(hex: "C2A62C")
    static let tramT6  = Color(hex: "7DB548")
    static let tramT7  = Color(hex: "CF007E")
    static let tramT8  = Color(hex: "0065AE")
    static let tramT9  = Color(hex: "9F4F96")
    static let tramT10 = Color(hex: "C47B21")
    static let tramT11 = Color(hex: "B70F1B")
    static let tramT12 = Color(hex: "4DAE49")
    static let tramT13 = Color(hex: "009AA7")
    
    // Init depuis hex string
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let a, r, g, b: UInt64
        switch hex.count {
        case 3:
            (a, r, g, b) = (255, (int >> 8) * 17, (int >> 4 & 0xF) * 17, (int & 0xF) * 17)
        case 6:
            (a, r, g, b) = (255, int >> 16, int >> 8 & 0xFF, int & 0xFF)
        case 8:
            (a, r, g, b) = (int >> 24, int >> 16 & 0xFF, int >> 8 & 0xFF, int & 0xFF)
        default:
            (a, r, g, b) = (255, 0, 100, 176) // idfmBlue par défaut
        }
        self.init(
            .sRGB,
            red: Double(r) / 255,
            green: Double(g) / 255,
            blue: Double(b) / 255,
            opacity: Double(a) / 255
        )
    }
    
    // Luminosité perçue pour décider si le texte est blanc ou noir
    var isLight: Bool {
        guard let components = UIColor(self).cgColor.components, components.count >= 3 else { return true }
        let r = components[0]
        let g = components[1]
        let b = components[2]
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance > 0.5
    }
    
    var adaptedTextColor: Color { isLight ? .black : .white }
}

// MARK: - String Extensions

extension String {
    var capitalizedFirstLetter: String {
        guard !isEmpty else { return self }
        return prefix(1).uppercased() + dropFirst().lowercased()
    }
    
    // Nettoie les directions ex: "VERSAILLES RG" → "Versailles Rive G."
    var cleanedDirection: String {
        self.split(separator: " ")
            .map { $0.lowercased().capitalizedFirstLetter }
            .joined(separator: " ")
    }

    /// `self` est le `physicalMode` brut d'un passage (ex: "Bus",
    /// "RapidTransit"...). Résout le libellé "à l'arrêt" adapté au mode réel
    /// — voir `TransportMode.arrivedAtStopLabel`.
    var arrivedAtStopLabel: String {
        TransportMode(navitiaPhysicalModeID: self)?.arrivedAtStopLabel ?? "À l'arrêt"
    }
}

// MARK: - View Extensions

extension View {
    func shimmer() -> some View {
        self.modifier(ShimmerModifier())
    }

    /// Liquid Glass (iOS 26+) sur n'importe quelle vue, avec repli
    /// `.ultraThinMaterial` sur les versions antérieures.
    func adaptiveGlass(cornerRadius: CGFloat = 20, tint: Color? = nil) -> some View {
        self.modifier(AdaptiveGlassModifier(cornerRadius: cornerRadius, tint: tint))
    }

    /// Variante "carte" : Liquid Glass + coins arrondis, pour toutes les
    /// cartes/panneaux de contenu de l'app (remplace les anciens
    /// `.background(.background.secondary, in: RoundedRectangle(...))`).
    func glassCard(cornerRadius: CGFloat = 20, tint: Color? = nil) -> some View {
        self.adaptiveGlass(cornerRadius: cornerRadius, tint: tint)
    }

    /// Liquid Glass avec une forme arbitraire (Circle, Capsule...), pour les
    /// boutons ronds, pastilles et autres éléments non rectangulaires.
    /// Ajoute le même contour gris fin et la même ombre douce que
    /// `glassCard`, pour rester visuellement cohérent partout dans l'app.
    @ViewBuilder
    func adaptiveGlass<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                if let tint {
                    self.glassEffect(.regular.tint(tint), in: shape)
                } else {
                    self.glassEffect(.regular, in: shape)
                }
            } else {
                self.background(.ultraThinMaterial, in: shape)
            }
        }
        .overlay(shape.stroke(Color(.separator), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 2)
    }

    /// Style de bouton Liquid Glass, avec repli sur les styles bordered
    /// classiques pour les versions antérieures à iOS 26.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
                    .tint(tint)
            } else {
                self.buttonStyle(.glass)
                    .tint(tint)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
                    .tint(tint)
            } else {
                self.buttonStyle(.bordered)
                    .tint(tint)
            }
        }
    }

    /// Applique le même contour Liquid Glass que le reste de l'app à une
    /// `Section` de `List`/`Form` : fond blanc uni pour toute la vue (au
    /// lieu du gris "grouped" par défaut), et un contour translucide bien
    /// visible par-dessus pour chaque ligne, comme les cartes utilisées
    /// dans les autres onglets. Sans ce contour, une fois le fond gris
    /// retiré, les lignes se fondaient dans la page et devenaient
    /// invisibles.
    func glassListSection() -> some View {
        self
            .listRowBackground(Color.clear.adaptiveGlass(cornerRadius: 14))
            .listRowSeparator(.hidden)
    }
}

/// Regroupe plusieurs éléments Liquid Glass (ex: une rangée de chips ou de
/// boutons) pour qu'ils se fondent visuellement entre eux, comme le fait
/// nativement l'API iOS 26. Se comporte comme un simple conteneur sur les
/// versions antérieures.
struct AdaptiveGlassEffectContainer<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

struct ShimmerModifier: ViewModifier {
    @State private var phase: CGFloat = -1
    
    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    LinearGradient(
                        colors: [.clear, .white.opacity(0.4), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: geo.size.width * 0.5)
                    .offset(x: phase * geo.size.width * 1.5)
                }
            )
            .onAppear {
                withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
            .clipped()
    }
}

struct AdaptiveGlassModifier: ViewModifier {
    var cornerRadius: CGFloat = 20
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Group {
            if #available(iOS 26.0, *) {
                if let tint {
                    content.glassEffect(.regular.tint(tint), in: shape)
                } else {
                    content.glassEffect(.regular, in: shape)
                }
            } else {
                content.background(.ultraThinMaterial, in: shape)
            }
        }
        // Contour gris fin + ombrage doux, identiques sur toutes les cartes
        // Liquid Glass de l'app (Accueil, Itinéraires, Favoris, Trafic,
        // Réglages), y compris à l'intérieur des `List`/`Form`.
        .overlay(shape.stroke(Color(.separator), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 8, x: 0, y: 3)
    }
}

// MARK: - Date Extensions

extension Date {
    var isToday: Bool { Calendar.current.isDateInToday(self) }
    var isTomorrow: Bool { Calendar.current.isDateInTomorrow(self) }
    
    func relativeString() -> String {
        if isToday {
            return "Aujourd'hui \(formatted(.dateTime.hour().minute()))"
        } else if isTomorrow {
            return "Demain \(formatted(.dateTime.hour().minute()))"
        } else {
            return formatted(.dateTime.weekday(.abbreviated).day().month().hour().minute())
        }
    }
}

// MARK: - CLLocationCoordinate2D Extensions

import CoreLocation

extension CLLocationCoordinate2D: @retroactive Equatable {
    public static func == (lhs: CLLocationCoordinate2D, rhs: CLLocationCoordinate2D) -> Bool {
        lhs.latitude == rhs.latitude && lhs.longitude == rhs.longitude
    }
}

// MARK: - Network Availability Check

import Network

@Observable
final class NetworkMonitor {
    static let shared = NetworkMonitor()
    
    private(set) var isConnected = true
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "NetworkMonitor")
    
    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                self?.isConnected = path.status == .satisfied
            }
        }
        monitor.start(queue: queue)
    }
    
    deinit { monitor.cancel() }
}

// MARK: - Notification Helper

struct NotificationHelper {
    static func scheduleDepartureAlert(
        stopName: String,
        lineName: String,
        direction: String,
        departureTime: Date,
        minutesBefore: Int = 5
    ) {
        let content = UNMutableNotificationContent()
        content.title = "⏱ \(lineName) dans \(minutesBefore) min"
        content.body = "\(stopName) → \(direction)"
        content.sound = .default
        
        let alertTime = departureTime.addingTimeInterval(TimeInterval(-minutesBefore * 60))
        guard alertTime > .now else { return }
        
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: alertTime)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: trigger
        )
        
        UNUserNotificationCenter.current().add(request)
    }
}

// MARK: - Haptics

enum HapticFeedback {
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
    
    static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}
