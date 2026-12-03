import FloppifyCore
import SwiftUI

/// Placeholder window: proves the app builds and links Core.
struct ContentView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Supported formats")
                .font(.headline)
            ForEach(FloppyFormat.allCases, id: \.self) { format in
                Text(verbatim: "\(format.displayName): \(format.byteCount) bytes")
            }
        }
        .padding()
        .frame(minWidth: 360, minHeight: 200)
    }
}
