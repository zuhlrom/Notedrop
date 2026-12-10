import SwiftUI

struct MeetingListView: View {
    @State private var store = MeetingStore.shared
    @State private var processor = MeetingProcessor.shared

    var body: some View {
        Group {
            if visibleMeetings.isEmpty {
                ContentUnavailableView(
                    "No meetings yet",
                    systemImage: "mic.slash",
                    description: Text("Tap the record button to capture your first meeting. Transcripts and briefs will appear here.")
                )
            } else {
                List {
                    ForEach(visibleMeetings) { meeting in
                        NavigationLink {
                            MeetingDetailView(meetingID: meeting.id)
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

    /// The meeting currently being recorded has no `finishedAt` yet.
    private var visibleMeetings: [Meeting] {
        store.meetings.filter { $0.finishedAt != nil }
    }

    @ViewBuilder
    private func row(_ m: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(m.title).font(.body.weight(.semibold)).lineLimit(2)
            HStack(spacing: 6) {
                Text((m.finishedAt ?? m.createdAt).formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(formatDuration(m.durationSeconds))
                if let l = m.languageDisplay {
                    Text("·")
                    Text(l)
                }
                statusLabel(m)
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func statusLabel(_ m: Meeting) -> some View {
        if processor.activeMeetingID == m.id {
            Text("·")
            Text("Processing…").foregroundStyle(.blue)
        } else if !m.hasTranscript {
            Text("·")
            Text("Not transcribed").foregroundStyle(.orange)
        } else if !m.hasSummary {
            Text("·")
            Text("No summary").foregroundStyle(.orange)
        }
    }

    private func delete(at offsets: IndexSet) {
        // Resolve all rows first: deleting shifts the indices of later rows.
        let doomed = offsets.map { visibleMeetings[$0] }
        for meeting in doomed where processor.activeMeetingID != meeting.id {
            store.delete(meeting)
        }
    }

    private func formatDuration(_ t: TimeInterval) -> String {
        guard t > 0 else { return "—" }
        let m = Int(t) / 60
        if m < 1 { return "\(Int(t)) s" }
        if m < 60 { return "\(m) min" }
        return "\(m / 60)h \(m % 60)m"
    }
}
