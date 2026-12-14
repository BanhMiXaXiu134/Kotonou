import SwiftUI
import WidgetKit

@main
public struct KotoVNWidgetsBundle: WidgetBundle {
    public init() {}

    public var body: some Widget {
        KanjiOfTheDayWidget()
        SRSStudyPulseWidget()
    }
}
