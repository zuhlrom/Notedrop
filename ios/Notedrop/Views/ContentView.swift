import SwiftUI

struct ContentView: View {
    @State private var store = MeetingStore.shared
    @State private var showSettings = false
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
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showSettings = true
                            } label: {
                                Image(systemName: "gearshape")
                            }
                            .accessibilityLabel("Settings")
                        }
                    }
                    .sheet(isPresented: $showSettings) {
                        SettingsView()
                    }
                }
            }
        }
        .task {
            // Runs once at launch, before any new recording can start.
            await store.recoverInterruptedRecordings(except: nil)
        }
    }
}

#Preview {
    ContentView()
}
