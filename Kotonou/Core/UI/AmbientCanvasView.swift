import SwiftUI

/// Clean solid Nintendo Ceramic Paper (Light) & Switch Matte Graphite (Dark) backdrop (zero AI gradients).
public struct AmbientCanvasView: View {
    public init() {}

    public var body: some View {
        KotoTheme.editorialCanvas
            .ignoresSafeArea()
    }
}
