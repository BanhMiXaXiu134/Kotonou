import SwiftUI
import WidgetKit

@main
public struct KotonouWidgetsBundle: WidgetBundle {
    public init() {}

    public var body: some Widget {
        KanjiOfTheDayWidget()
        SRSStudyPulseWidget()
    }
}
