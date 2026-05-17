import SwiftUI

struct ContentView: View {
    @State private var store = MeetingStore.shared
    @AppStorage("mr.hasSeenWelcome") private var hasSeenWelcome = false

    var body: some View {
        Group {
            if !hasSeenWelcome {
                WelcomeView(hasSeen: $hasSeenWelcome)
            } else {
                NavigationStack {
                    VStack(spacing: 0) {
                        RecordingView()
                        Divider().padding(.top, 4)
                        MeetingListView()
                    }
                    .navigationTitle("Notedrop")
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
    }
}

#Preview {
    ContentView()
}
