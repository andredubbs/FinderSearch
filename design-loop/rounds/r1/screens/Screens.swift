import SwiftUI
import Foundation

enum Screens {
    static var all: [(String, AnyView)] {
        _ = Fixture.deepened
        let set = ProcessInfo.processInfo.environment["SHOT_SET"] ?? "wide"
        let wide: [(String, AnyView)] = [
            ("A1-fathom-map", AnyView(FathomMain())),
            ("A2-fathom-removable", AnyView(FathomRemovable())),
            ("A3-fathom-basket", AnyView(FathomBasket())),
            ("A4-fathom-worst-case", AnyView(FathomWorst())),
            ("B1-strata-core", AnyView(StrataMain())),
            ("B2-strata-levo", AnyView(StrataLevo())),
            ("B3-strata-scanning", AnyView(StrataScanning())),
            ("C1-ballast-map", AnyView(BallastMain())),
            ("C2-ballast-sort", AnyView(BallastSort())),
            ("C3-ballast-basket", AnyView(BallastBasket())),
        ]
        let compact: [(String, AnyView)] = [
            ("A1-fathom-map-1024", AnyView(FathomMain(compact: true))),
            ("B1-strata-core-1024", AnyView(StrataMain(compact: true))),
            ("C1-ballast-map-1024", AnyView(BallastMain(compact: true))),
        ]
        if set == "calibration" { return [("calibration-daisydisk-rebuild", AnyView(CalDaisy()))] }
        if set == "icons" { return [("icons-contact-sheet", AnyView(IconSheet()))] }
        return set == "compact" ? compact : wide
    }
}
