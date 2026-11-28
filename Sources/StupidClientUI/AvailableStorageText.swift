import StupidClientCore
import SwiftUI

public struct AvailableStorageText: View {
    let store: TorrentStore

    public init(store: TorrentStore) {
        self.store = store
    }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 10)) { _ in
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var label: String {
        let used = (try? store.usedStorageBytes()).map { "\(byteString(Double($0))) used" } ?? "Used storage unknown"
        let available = (try? store.availableStorageBytes()).map { "\(byteString(Double($0))) available" }
            ?? "Available storage unknown"
        return "\(used) · \(available)"
    }
}
