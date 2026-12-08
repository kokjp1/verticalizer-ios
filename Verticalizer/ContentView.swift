import SwiftUI
import PhotosUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var editing: QueueItem?
    @AppStorage("format") private var formatRaw = OutputFormat.story.rawValue
    @AppStorage("deleteOriginals") private var deleteOriginals = true
    @AppStorage("artist") private var artist = ""
    @AppStorage("recentArtists") private var recentArtistsRaw = ""
    @FocusState private var artistFocused: Bool

    private var format: OutputFormat { OutputFormat(rawValue: formatRaw) ?? .story }
    private var albumTitle: String { Library.albumTitle(forArtist: artist) }
    private var recentArtists: [String] {
        recentArtistsRaw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if model.authorized {
                home
            } else {
                accessView
            }
        }
        .fullScreenCover(item: $editing) { item in
            EditView(item: item)
        }
        .onChange(of: pickerItems) { _, newValue in
            guard !newValue.isEmpty else { return }
            model.add(identifiers: newValue.compactMap(\.itemIdentifier))
            pickerItems = []
        }
    }

    // MARK: - Home

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                albumCard
                formatTiles
                deleteCard
                queue
                if let summary = model.summary {
                    summaryCard(summary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) { bottomBar }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                AppGlyph()
                    .frame(width: 44, height: 44)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Verticalizer")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Trim · verticaal · post")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
                if !model.items.isEmpty && !model.isProcessing {
                    Button { model.clear() } label: { Pill(text: "Leeg") }
                        .buttonStyle(.plain)
                }
            }
            Text("Klaar om\nte posten")
                .font(.system(size: 36, weight: .bold))
                .tracking(-1)
        }
        .padding(.top, 4)
    }

    // MARK: Album

    private var albumCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("Album")
                HStack(spacing: 10) {
                    Image(systemName: "music.mic")
                        .foregroundStyle(Theme.muted)
                    TextField("", text: $artist, prompt: Text("Artiest, bijv. Lucy Bedroque").foregroundStyle(Theme.muted))
                        .font(.system(size: 18, weight: .semibold))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($artistFocused)
                        .onSubmit { rememberArtist() }
                    if !artist.isEmpty {
                        Button { artist = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 52)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                if !recentArtists.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recentArtists, id: \.self) { name in
                                artistChip(name)
                            }
                        }
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "rectangle.stack.fill")
                    Text("Opslaan in ") + Text("\"\(albumTitle)\"").foregroundColor(Theme.text)
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
            }
        }
    }

    private func artistChip(_ name: String) -> some View {
        let selected = name == artist
        return Text(name)
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .foregroundStyle(selected ? Theme.onAccent : Theme.text)
            .background(selected ? Theme.accent : Theme.surface2, in: Capsule())
            .contentShape(.contextMenuPreview, Capsule())
            .contentShape(Capsule())
            .onTapGesture {
                artist = name
                artistFocused = false
            }
            .contextMenu {
                Button(role: .destructive) {
                    forgetArtist(name)
                } label: {
                    Label("Verwijder \"\(name)\"", systemImage: "trash")
                }
            }
    }

    private func forgetArtist(_ name: String) {
        recentArtistsRaw = recentArtists.filter { $0 != name }.joined(separator: "\n")
        if artist == name { artist = "" }
    }

    private func rememberArtist() {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var list = recentArtists.filter { $0.caseInsensitiveCompare(name) != .orderedSame }
        list.insert(name, at: 0)
        recentArtistsRaw = list.prefix(8).joined(separator: "\n")
    }

    // MARK: Formaat

    private var formatTiles: some View {
        HStack(spacing: 10) {
            ForEach(OutputFormat.allCases) { f in
                formatTile(f)
            }
        }
    }

    private func formatTile(_ f: OutputFormat) -> some View {
        let selected = f == format
        return Button {
            formatRaw = f.rawValue
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? Theme.accent : Theme.surface2)
                    .frame(width: f == .story ? 22 : 30, height: f == .story ? 39 : 37)
                Spacer(minLength: 14)
                Text(f.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Text(f.ratio)
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(selected ? Theme.accent : Theme.muted)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 118, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : Theme.line, lineWidth: selected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var deleteCard: some View {
        Card {
            Toggle(isOn: $deleteOriginals) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Originelen verwijderen")
                        .font(.system(size: 16, weight: .semibold))
                    Text("Bewerkte kopie krijgt dezelfde datum")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
            }
            .tint(Theme.accent)
        }
    }

    // MARK: Wachtrij

    private var queue: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Wachtrij")
                    .font(.system(size: 22, weight: .bold))
                if !model.items.isEmpty {
                    Text("\(model.items.count)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                }
                Spacer()
            }
            .padding(.top, 6)

            if model.items.isEmpty {
                picker {
                    VStack(spacing: 10) {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Theme.onAccent)
                            .frame(width: 52, height: 52)
                            .background(Theme.accent, in: Circle())
                        Text("Kies video's & foto's")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.text)
                        Text("Tik daarna een item om te trimmen")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, minHeight: 190)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.16), style: StrokeStyle(lineWidth: 1.5, dash: [6, 6]))
                    )
                }
            } else {
                VStack(spacing: 10) {
                    ForEach(model.items) { item in
                        queueRow(item)
                    }
                }
            }
        }
    }

    private func queueRow(_ item: QueueItem) -> some View {
        ItemRow(item: item)
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                guard !model.isProcessing, !item.state.isDone else { return }
                artistFocused = false
                editing = item
            }
            .contextMenu {
                if !model.isProcessing {
                    Button(role: .destructive) {
                        model.items.removeAll { $0.id == item.id }
                    } label: {
                        Label("Uit wachtrij halen", systemImage: "xmark")
                    }
                }
            }
    }

    private func summaryCard(_ text: String) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Theme.accent)
                    Text(text)
                        .font(.system(size: 15, weight: .medium))
                }
                Link(destination: URL(string: "photos-redirect://")!) {
                    Pill(text: "Open Foto's")
                }
            }
        }
    }

    // MARK: Onderbalk

    @ViewBuilder
    private var bottomBar: some View {
        if !model.items.isEmpty {
            HStack(spacing: 10) {
                picker {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .frame(width: 58, height: 58)
                        .background(Theme.surface2, in: Circle())
                }
                .disabled(model.isProcessing)

                Button {
                    artistFocused = false
                    rememberArtist()
                    let title = albumTitle
                    Task { await model.processAll(format: format, deleteOriginals: deleteOriginals, albumTitle: title) }
                } label: {
                    processLabel
                }
                .buttonStyle(.plain)
                .disabled(model.isProcessing || model.pendingCount == 0)
                .opacity(model.pendingCount == 0 && !model.isProcessing ? 0.35 : 1)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .background(
                LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg], startPoint: .top, endPoint: .center)
                    .ignoresSafeArea()
            )
        }
    }

    private var processLabel: some View {
        HStack(spacing: 10) {
            if model.isProcessing {
                ProgressView().tint(Theme.onAccent)
                Text("Bezig… houd de app open")
            } else {
                Text("Verwerk \(model.pendingCount) item\(model.pendingCount == 1 ? "" : "s")")
                Image(systemName: "arrow.right")
            }
        }
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Theme.onAccent)
        .frame(maxWidth: .infinity)
        .frame(height: 58)
        .background(Theme.accent, in: Capsule())
    }

    private func picker<L: View>(@ViewBuilder label: () -> L) -> some View {
        PhotosPicker(
            selection: $pickerItems,
            selectionBehavior: .ordered,
            matching: .any(of: [.videos, .images]),
            preferredItemEncoding: .current,
            photoLibrary: .shared(),
            label: label
        )
        .buttonStyle(.plain)
    }

    // MARK: Toegang

    private var accessView: some View {
        VStack(spacing: 18) {
            AppGlyph()
                .frame(width: 88, height: 88)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            Text("Toegang tot Foto's")
                .font(.system(size: 26, weight: .bold))
            Text("Om te trimmen, kopieën in je album te zetten en originelen te verwijderen. Kies \"Volledige toegang\".")
                .font(.system(size: 15))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.muted)
            Button {
                if model.authStatus == .notDetermined {
                    Task { await model.requestAuth() }
                } else if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Text(model.authStatus == .notDetermined ? "Geef toegang" : "Open Instellingen")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
                    .background(Theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .padding(28)
    }
}

// MARK: - Rij

struct ItemRow: View {
    @ObservedObject var item: QueueItem

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                thumbnail
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.isVideo ? "Video" : "Foto")
                        .font(.system(size: 16, weight: .semibold))
                    tags
                    status
                }
                Spacer(minLength: 0)
                trailing
            }
            .padding(10)

            if case .working(let progress) = item.state {
                GeometryReader { geo in
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: max(6, geo.size.width * progress), height: 3)
                }
                .frame(height: 3)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line))
    }

    private var thumbnail: some View {
        ZStack(alignment: .bottomTrailing) {
            Theme.surface2
            if let thumb = item.thumbnail {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
            }
            if item.isVideo {
                Text(formatTime(item.isTrimmed ? item.trimEnd - item.trimStart : item.duration, short: true))
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(4)
            }
        }
        .frame(width: 60, height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var tags: some View {
        HStack(spacing: 6) {
            if item.isTrimmed {
                Tag(text: "\(formatTime(item.trimStart, short: true))–\(formatTime(item.trimEnd, short: true))", style: .accent)
            }
            if item.verticalize {
                Tag(text: "Verticaal", style: .light)
            } else if !item.isLandscape {
                Tag(text: "Staand", style: .dim)
            }
            if !item.needsExport {
                Tag(text: "Ongewijzigd", style: .dim)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch item.state {
        case .pending:
            Text(item.isVideo ? "Tik om te trimmen" : "Tik om te bekijken")
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
        case .working(let progress):
            Text("Bezig… \(Int(progress * 100))%")
                .font(.system(size: 13, weight: .medium).monospacedDigit())
                .foregroundStyle(Theme.accent)
        case .done(let text):
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
                .lineLimit(1)
        case .failed(let text):
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Theme.danger)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch item.state {
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Theme.onAccent)
                .frame(width: 28, height: 28)
                .background(Theme.accent, in: Circle())
        case .failed:
            Image(systemName: "exclamationmark")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Theme.danger, in: Circle())
        case .working:
            ProgressView().tint(Theme.accent)
        case .pending:
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .padding(.trailing, 6)
        }
    }
}

struct Tag: View {
    enum Style { case accent, light, dim }
    let text: String
    let style: Style

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .padding(.horizontal, 8)
            .frame(height: 22)
            .foregroundStyle(foreground)
            .background(background, in: Capsule())
    }

    private var foreground: Color {
        switch style {
        case .accent: return Theme.accent
        case .light: return Theme.text
        case .dim: return Theme.muted
        }
    }

    private var background: Color {
        switch style {
        case .accent: return Theme.accent.opacity(0.14)
        case .light: return Color.white.opacity(0.12)
        case .dim: return Color.white.opacity(0.06)
        }
    }
}

func formatTime(_ seconds: Double, short: Bool = false) -> String {
    let s = max(0, seconds)
    let minutes = Int(s) / 60
    let rest = s - Double(minutes * 60)
    if short {
        return String(format: "%d:%02d", minutes, Int(rest.rounded(.down)))
    }
    return String(format: "%d:%04.1f", minutes, rest)
}
