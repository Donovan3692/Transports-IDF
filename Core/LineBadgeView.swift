import SwiftUI
import UIKit

// MARK: - LineBadgeView
// Composant universel pour afficher le badge d'une ligne IDFM.
// Gère les logos SVG officiels bundlés + fallback couleur + mode sélectionné.

struct LineBadgeView: View {
    let line: Line?
    var info: Departure.DisplayInformations? = nil
    var isSelected: Bool = false
    var size: BadgeSize = .medium
    
    enum BadgeSize {
        case small, medium, large
        
        var font: Font {
            switch self {
            case .small:  return .system(size: 9, weight: .bold)
            case .medium: return .system(size: 11, weight: .bold)
            case .large:  return .system(size: 14, weight: .bold)
            }
        }
        
        var padding: EdgeInsets {
            switch self {
            case .small:  return EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
            case .medium: return EdgeInsets(top: 4, leading: 7, bottom: 4, trailing: 7)
            case .large:  return EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
            }
        }
        
        var minWidth: CGFloat {
            switch self {
            case .small:  return 22
            case .medium: return 32
            case .large:  return 44
            }
        }
        
        var cornerRadius: CGFloat {
            switch self {
            case .small:  return 5
            case .medium: return 7
            case .large:  return 10
            }
        }
        
        var logoSize: CGFloat {
            switch self {
            case .small:  return 16
            case .medium: return 24
            case .large:  return 36
            }
        }
    }
    
    // MARK: - Computed properties depuis `line` ou `info`
    
    private var code: String {
        line?.shortName ?? info?.code ?? "?"
    }
    
    private var bgColor: Color {
        if let line = line { return TransportPresentation.lineBackgroundColor(for: line) }
        if let info = info { return TransportPresentation.lineBackgroundColor(for: info) }
        return .idfmBlue
    }
    
    private var fgColor: Color {
        if let line = line { return TransportPresentation.lineForegroundColor(for: line) }
        if let info = info { return TransportPresentation.lineForegroundColor(for: info) }
        return .white
    }
    
    private var candidateAssetNames: [String] {
        if let line = line { return TransportPresentation.lineLogoCandidateAssetNames(for: line) }
        if let info = info { return TransportPresentation.lineLogoCandidateAssetNames(for: info) }
        return []
    }

    @MainActor
    private var resolvedAssetName: String? {
        LineBadgeAssetCache.resolvedAssetName(for: candidateAssetNames)
    }
    
    var body: some View {
        Group {
            // Essaie d'abord le logo SVG/PNG bundlé
            if let assetName = resolvedAssetName {
                LogoImageBadge(assetName: assetName, size: size.logoSize, isSelected: isSelected)
            } else {
                // Fallback: badge coloré avec le numéro
                Text(code)
                    .font(size.font)
                    .padding(size.padding)
                    .frame(minWidth: size.minWidth)
                    .background(isSelected ? bgColor.opacity(0.85) : bgColor)
                    .foregroundStyle(fgColor)
                    .clipShape(RoundedRectangle(cornerRadius: size.cornerRadius))
                    .overlay(
                        RoundedRectangle(cornerRadius: size.cornerRadius)
                            .stroke(isSelected ? .white : .black.opacity(0.12), lineWidth: isSelected ? 2 : 1)
                    )
            }
        }
        .shadow(color: (resolvedAssetName != nil ? Color.black.opacity(0.12) : bgColor.opacity(0.3)), radius: isSelected ? 4 : 0)
        .animation(.easeInOut(duration: 0.15), value: isSelected)
    }
}

@MainActor
private enum LineBadgeAssetCache {
    private static var resolvedCache: [String: String?] = [:]

    static func resolvedAssetName(for candidates: [String]) -> String? {
        guard !candidates.isEmpty else { return nil }
        let key = candidates.joined(separator: "|")
        if let cached = resolvedCache[key] {
            return cached
        }

        for candidate in candidates {
            if UIImage(named: candidate) != nil {
                resolvedCache[key] = candidate
                return candidate
            }
        }

        resolvedCache[key] = nil
        return nil
    }
}

struct LogoImageBadge: View {
    let assetName: String
    let size: CGFloat
    let isSelected: Bool

    var body: some View {
        Image(assetName)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .scaleEffect(isSelected ? 1.08 : 1.0)
            .shadow(color: .black.opacity(isSelected ? 0.35 : 0.08), radius: isSelected ? 3 : 1)
    }
}

// MARK: - LineLogoGrid
// Grille de tous les logos pour avoir un aperçu

struct LineLogoGrid: View {
    let lines: [Line]
    
    private let columns = [GridItem(.adaptive(minimum: 44, maximum: 60))]
    
    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(lines) { line in
                LineBadgeView(line: line, size: .large)
                    .overlay(alignment: .bottom) {
                        Text(line.shortName)
                            .font(.system(size: 7))
                            .foregroundStyle(.secondary)
                            .offset(y: 14)
                    }
            }
        }
    }
}

// MARK: - Badge pour chaque type de transport
// Les noms d'assets SVG à importer dans Assets.xcassets :
// Metro: Metro_1, Metro_2, ..., Metro_14, Metro_14b
// RER:   RER_A, RER_B, RER_C, RER_D, RER_E
// Tramway: Tramway_T1, T2, T3a, T3b, T4, T5, T6, T7, T8, T9, T10, T11, T12, T13
// Bus: format Bus_XXX (numéro à 3 chiffres ou lettre ex: Bus_orlybus, Bus_roissybus)
// Transilien: Transilien_H, J, K, L, N, P, R, U

/*
 GUIDE INTÉGRATION DES LOGOS OFFICIELS
 ======================================
 
 1. Télécharge le référentiel officiel IDFM :
    https://data.iledefrance-mobilites.fr/explore/dataset/referentiel-des-lignes
    → Export CSV pour avoir les couleurs officielles
    → Les logos SVG sont téléchargeables via l'API en cherchant les champs picto_*
 
 2. Alternative : IDFM fournit les logos via leur CDN officiel :
    https://www.iledefrance-mobilites.fr/sites/default/files/2023-01/[NOM_LOGO].svg
 
 3. Script de téléchargement automatique (Terminal) :
    Voir: downloadLogos.sh dans Resources/LineLogos/
 
 4. Dans Xcode : Assets.xcassets → Importer tous les SVG
    Nommer selon la convention: [Mode]_[Numéro]
    Ex: Metro_1, RER_A, Tramway_T3a, Bus_91
 
 5. Pour les logos vectoriels, activer "Preserve Vector Data" dans Xcode
    pour un affichage parfait à toutes les tailles.
*/
