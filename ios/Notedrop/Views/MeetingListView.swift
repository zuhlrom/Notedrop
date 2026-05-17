import SwiftUI

struct MeetingListView: View {
    @State private var store = MeetingStore.shared

    var body: some View {
        Group {
            if store.meetings.isEmpty {
                ContentUnavailableView(
                    "No meetings yet",
                    systemImage: "mic.slash",
                    description: Text("Tap the record button to capture your first meeting. Transcripts and briefs will appear here.")
                )
            } else {
                List {
                    ForEach(store.meetings) { meeting in
                        NavigationLink {
                            MeetingDetailView(meeting: meeting)
                        } label: {
                            row(meeting)
                        }
                    }
                    .onDelete(perform: delete)
                }
                .listStyle(.plain)
                .refreshable { store.reload() }
            }
        }
    }

    @ViewBuilder
    private func row(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(m.title).font(.body.weight(.semibold)).lineLimit(2)
            HStack(spacing: 6) {
                Text(formatDate(m.finishedAt ?? m.createdAt))
                Text("·")
                Text(formatDuration(m.durationSeconds))
                if let l = m.languageDisplay {
                    Text("·")
                    Text(l)
                }
                if !m.hasSummary { Text("·"); Text("No summary").foregroundStyle(.orange) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func delete(at offsets: IndexSet) {
        for i in offsets {
            store.delete(store.meetings[i])
        }
    }

    private func formatDate(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: d)
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        guard t > 0 else { return "—" }
        let m = Int(t) / 60
        if m < 60 { return "\(m) min" }
        return "\(m / 60)h \(m % 60)m"
    }
}
