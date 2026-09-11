import WidgetKit
import SwiftUI

// Point d'entrée de l'extension Widget (target "TransportsIDFWidgetExtension").
@main
struct TransportsIDFWidgetBundle: WidgetBundle {
    var body: some Widget {
        JourneyLiveActivityWidget()
    }
}
