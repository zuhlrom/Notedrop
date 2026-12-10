import SwiftUI

/// Renders the subset of Markdown the brief uses: headings, bullet and
/// numbered lists, tables and paragraphs. Inline styles (bold, italics,
/// links) go through AttributedString.
struct MarkdownView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.parse(markdown).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    enum Block {
        case heading(level: Int, text: String)
        case bullet(String)
        case numbered(marker: String, text: String)
        case table(header: [String], rows: [[String]])
        case paragraph(String)
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            inline(text)
                .font(level == 1 ? .title2.weight(.bold) : .headline)
                .padding(.top, level == 1 ? 0 : 8)
        case .bullet(let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                inline(text)
            }
        case .numbered(let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(marker).monospacedDigit().foregroundStyle(.secondary)
                inline(text)
            }
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                        inline(cell).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { index, cell in
                            inline(cell)
                                .font(index == 0 ? .callout.weight(.medium) : .callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(12)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        case .paragraph(let text):
            inline(text)
        }
    }

    private func inline(_ text: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(text)
    }

    static func parse(_ markdown: String) -> [Block] {
        var blocks: [Block] = []
        var tableLines: [[String]] = []

        func flushTable() {
            guard !tableLines.isEmpty else { return }
            let header = tableLines[0]
            let rows = tableLines.dropFirst().map { row in
                (0..<header.count).map { $0 < row.count ? row[$0] : "" }
            }
            blocks.append(.table(header: header, rows: Array(rows)))
            tableLines = []
        }

        for rawLine in markdown.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("|") {
                let cells = line
                    .trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                let isSeparator = cells.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }
                if !isSeparator { tableLines.append(cells) }
                continue
            }
            flushTable()

            if line.isEmpty { continue }
            if let heading = line.firstMatch(of: #/^(#{1,6})\s+(.*)$/#) {
                blocks.append(.heading(level: heading.1.count, text: String(heading.2)))
            } else if let bullet = line.firstMatch(of: #/^[-*•]\s+(.*)$/#) {
                blocks.append(.bullet(String(bullet.1)))
            } else if let numbered = line.firstMatch(of: #/^(\d+[.)])\s+(.*)$/#) {
                blocks.append(.numbered(marker: String(numbered.1), text: String(numbered.2)))
            } else {
                blocks.append(.paragraph(line))
            }
        }
        flushTable()
        return blocks
    }
}
