import SwiftUI

/// Shown once on first launch. Tells the user — and any App Store
/// reviewer — exactly what the app does, where data lives, and that a
/// one-time speech-recognition model will download the first time a
/// recording is stopped.
struct WelcomeView: View {
    @Binding var hasSeen: Bool

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 32)

            Image(systemName: "waveform")
                .font(.system(size: 72, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
                .padding(.bottom, 24)

            Text("Welcome")
                .font(.largeTitle.weight(.semibold))
                .padding(.bottom, 8)

            Text("Record meetings, interviews and voice notes — and have them transcribed on this iPhone, fully offline.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.bottom, 28)

            VStack(alignment: .leading, spacing: 18) {
                bullet(icon: "lock.shield",
                       title: "Private by design",
                       body: "Audio, transcripts and briefs stay on this iPhone. Nothing is sent to any external server.")
                bullet(icon: "icloud",
                       title: "Optional iCloud Drive",
                       body: "If iCloud Drive is enabled, your meetings sync to your other Apple devices and show up in Files.")
                bullet(icon: "arrow.down.circle",
                       title: "One-time download",
                       body: "When you start your first recording, the speech-recognition model (about 630 MB) downloads in the background. Best on Wi-Fi. You can pick a smaller model in Settings.")
                bullet(icon: "sparkles",
                       title: "Smart briefs",
                       body: "On iPhones with Apple Intelligence, an on-device model writes a brief with decisions, action items and owners.")
            }
            .padding(.horizontal, 28)

            Spacer()

            Button {
                hasSeen = true
            } label: {
                Text("Get Started")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.bottom, 32)
        }
        .background(
            LinearGradient(
                colors: [Color(.systemBackground), Color.accentColor.opacity(0.06)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()
        )
    }

    @ViewBuilder
    private func bullet(icon: String, title: String, body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(body).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}
