import SwiftUI

enum TransportPresentation {
    static func icon(for mode: TransportMode) -> String {
        switch mode {
        case .metro:       return "m.circle.fill"
        case .rer:         return "r.circle.fill"
        case .tramway:     return "tram.fill"
        case .bus:         return "bus.fill"
        case .noctilien:   return "moon.fill"
        case .transilien:  return "train.side.front.car"
        case .orlyval:     return "airplane.arrival"
        case .cdgval:      return "airplane.departure"
        case .railShuttle: return "airplane.arrival"
        case .funicular:   return "cable.car"
        case .navette:     return "ferry.fill"
        case .train:       return "train.side.front.car"
        case .cableCar:    return "cablecar.fill"
        }
    }

    static func color(for mode: TransportMode) -> Color {
        switch mode {
        case .metro:       return .idfmBlue
        case .rer:         return .idfmPurple
        case .tramway:     return .idfmGreen
        case .bus:         return .idfmOrange
        case .noctilien:   return Color(.systemIndigo)
        case .transilien:  return Color(.systemTeal)
        case .orlyval:     return .idfmGold
        case .cdgval:      return .idfmBlue
        case .railShuttle: return .idfmGold
        case .funicular:   return .idfmRed
        case .navette:     return Color(.systemCyan)
        case .train:       return Color(.systemTeal)
        case .cableCar:    return .idfmRed
        }
    }

    static func lineBackgroundColor(for line: Line) -> Color {
        Color(hex: line.color)
    }

    /// Couleur de texte du badge d'une ligne : calculée à partir de la
    /// luminance du fond plutôt que de faire confiance à `line.textColor`
    /// tel quel. La couleur de texte fournie par les données IDFM n'est pas
    /// toujours bien contrastée selon les lignes (certains bus notamment),
    /// ce qui rendait les badges difficiles à distinguer — ce calcul
    /// garantit un contraste net, peu importe le mode ou la couleur exacte
    /// de la ligne.
    static func lineForegroundColor(for line: Line) -> Color {
        Color(hex: line.color).adaptedTextColor
    }

    static func lineLogoAssetName(for line: Line) -> String {
        lineLogoCandidateAssetNames(for: line).first ?? "\(line.mode.assetPrefix)_\(line.shortName)"
    }

    static func lineLogoCandidateAssetNames(for line: Line) -> [String] {
        candidateAssetNames(mode: line.mode, code: line.shortName)
    }

    static func lineLogoCandidateAssetNames(for info: Departure.DisplayInformations) -> [String] {
        let resolvedMode: TransportMode? = {
            if !info.physicalMode.isEmpty {
                if let mode = TransportMode(navitiaPhysicalModeID: info.physicalMode) ?? TransportMode(navitiaName: info.physicalMode) {
                    return mode
                }
            }
            if !info.commercialMode.isEmpty {
                return TransportMode(navitiaName: info.commercialMode)
            }
            return nil
        }()
        return candidateAssetNames(mode: resolvedMode, code: info.code)
    }

    private static func candidateAssetNames(mode: TransportMode?, code: String) -> [String] {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var candidates: [String] = []

        switch mode {
        case .metro:
            candidates.append("Metro \(trimmed)")
            candidates.append("Métro \(trimmed)")
            candidates.append("Me\u{0301}tro \(trimmed)")
            if trimmed.lowercased() == "3b" {
                candidates.append("Metro 3bis")
                candidates.append("Métro 3bis")
            } else if trimmed.lowercased() == "3bis" {
                candidates.append("Metro 3b")
            } else if trimmed.lowercased() == "7b" {
                candidates.append("Metro 7bis")
                candidates.append("Métro 7bis")
            } else if trimmed.lowercased() == "7bis" {
                candidates.append("Metro 7b")
            }
            candidates.append("Metro_\(trimmed)")

        case .rer:
            let upper = trimmed.uppercased()
            candidates.append("RER \(upper)")
            candidates.append("RER_\(upper)")

        case .transilien, .train:
            let upper = trimmed.uppercased()
            candidates.append("Ligne \(upper)")
            candidates.append("Transilien_\(upper)")
            candidates.append("Ligne_\(upper)")

        case .tramway:
            let clean = trimmed.replacingOccurrences(of: "^[Tt]", with: "", options: .regularExpression)
            candidates.append("T\(clean)")
            candidates.append("T\(clean.lowercased())")
            candidates.append("T\(clean.uppercased())")
            candidates.append("Tramway_\(trimmed)")

        case .cableCar:
            candidates.append("C1")
            candidates.append("CableCar_\(trimmed)")

        default:
            let upper = trimmed.uppercased()
            if ["A", "B", "C", "D", "E"].contains(upper) {
                candidates.append("RER \(upper)")
            }
            if ["H", "J", "K", "L", "N", "P", "R", "U", "V"].contains(upper) {
                candidates.append("Ligne \(upper)")
            }
            candidates.append("Metro \(trimmed)")
            candidates.append("Métro \(trimmed)")
            if trimmed.lowercased().hasPrefix("t") {
                candidates.append("T\(trimmed.dropFirst())")
            }
        }

        candidates.append(trimmed)
        return candidates
    }

    static func lineBackgroundColor(for info: Departure.DisplayInformations) -> Color {
        Color(hex: info.color)
    }

    static func lineForegroundColor(for info: Departure.DisplayInformations) -> Color {
        Color(hex: info.color).adaptedTextColor
    }
}

extension TransportMode {
    var icon: String {
        TransportPresentation.icon(for: self)
    }

    var color: Color {
        TransportPresentation.color(for: self)
    }
}
