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

    private func forgetArtist(_ name: String) {
        recentArtistsRaw = recentArtists.filter { $0 != name }.joined(separator: "\n")
    }

    private func rememberArtist() {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var list = recentArtists.filter { $0.caseInsensitiveCompare(name) != .orderedSame }
        list.insert(name, at: 0)
        recentArtistsRaw = list.prefix(8).joined(separator: "\n")
    }

    var body: some View {
        NavigationStack {
            Group {
                if model.authorized {
                    mainView
                } else {
                    accessView
                }
            }
            .navigationTitle("Verticalizer")
            .toolbar {
                if model.authorized {
                    ToolbarItem(placement: .topBarTrailing) {
                        picker { Image(systemName: "plus") }
                            .disabled(model.isProcessing)
                    }
                    if !model.items.isEmpty {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Leeg") { model.clear() }
                                .disabled(model.isProcessing)
                        }
                    }
                }
            }
        }
        .sheet(item: $editing) { item in
            EditView(item: item)
        }
        .onChange(of: pickerItems) { _, newValue in
            guard !newValue.isEmpty else { return }
            model.add(identifiers: newValue.compactMap(\.itemIdentifier))
            pickerItems = []
        }
    }

    // MARK: Onderdelen

    private func picker<L: View>(@ViewBuilder label: () -> L) -> some View {
        PhotosPicker(
            selection: $pickerItems,
            selectionBehavior: .ordered,
            matching: .any(of: [.videos, .images]),
            preferredItemEncoding: .current,
            photoLibrary: .shared(),
            label: label
        )
    }

    private var mainView: some View {
        List {
            Section {
                TextField("Artiest, bijv. Lucy Bedroque", text: $artist)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($artistFocused)
                    .onSubmit { rememberArtist() }
                if !recentArtists.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(recentArtists, id: \.self) { name in
                                Button(name) {
                                    artist = name
                                    artistFocused = false
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .tint(name == artist ? .brand : .gray)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        forgetArtist(name)
                                    } label: {
                                        Label("Verwijder", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            } header: {
                Text("Album")
            } footer: {
                Text("Komt in album \"\(albumTitle)\". Houd een naam ingedrukt om hem te verwijderen.")
            }

            Section {
                Picker("Formaat", selection: $formatRaw) {
                    ForEach(OutputFormat.allCases) { f in
                        Text(f.title).tag(f.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                Toggle("Originelen verwijderen", isOn: $deleteOriginals)
            } footer: {
                Text("Bewerkte kopieën krijgen dezelfde datum als het origineel. Ongewijzigde items worden alleen aan het album toegevoegd.")
            }

            if model.items.isEmpty {
                Section {
                    picker {
                        VStack(spacing: 10) {
                            Image(systemName: "plus.rectangle.on.rectangle")
                                .font(.system(size: 34, weight: .semibold))
                                .foregroundStyle(Color.brand)
                            Text("Kies video's & foto's")
                                .font(.headline)
                                .foregroundStyle(.primary)
                            Text("Tik daarna een item aan om te trimmen")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 150)
                    }
                }
            } else {
                Section("Wachtrij") {
                    ForEach(model.items) { item in
                        Button {
                            editing = item
                        } label: {
                            ItemRow(item: item)
                        }
                        .buttonStyle(.plain)
                        .disabled(model.isProcessing || item.state.isDone)
                    }
                    .onDelete { offsets in
                        guard !model.isProcessing else { return }
                        model.items.remove(atOffsets: offsets)
                    }
                }
            }

            if let summary = model.summary {
                Section {
                    Text(summary)
                    Link(destination: URL(string: "photos-redirect://")!) {
                        Label("Open Foto's", systemImage: "photo.on.rectangle")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.items.isEmpty {
                processButton
            }
        }
    }

    private var processButton: some View {
        Button {
            artistFocused = false
            rememberArtist()
            let title = albumTitle
            Task { await model.processAll(format: format, deleteOriginals: deleteOriginals, albumTitle: title) }
        } label: {
            HStack(spacing: 10) {
                if model.isProcessing { ProgressView().tint(.white) }
                Text(model.isProcessing ? "Bezig… houd de app open" : "Verwerk & zet in \(albumTitle) (\(model.pendingCount))")
                    .font(.headline)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .controlSize(.large)
        .disabled(model.isProcessing || model.pendingCount == 0)
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.ultraThinMaterial)
    }

    private var accessView: some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52))
                .foregroundStyle(Color.brand)
            Text("Toegang tot Foto's nodig")
                .font(.title2.bold())
            Text("Om te trimmen, kopieën in een album te zetten en originelen te verwijderen. Kies \"Volledige toegang\".")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if model.authStatus == .notDetermined {
                Button("Geef toegang") { Task { await model.requestAuth() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            } else {
                Button("Open Instellingen") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .padding(32)
    }
}

// MARK: - Rij

struct ItemRow: View {
    @ObservedObject var item: QueueItem

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color.white.opacity(0.08)
                if let thumb = item.thumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .scaledToFill()
                }
                if item.isVideo {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Text(formatTime(item.duration))
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 4)
                                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                                .padding(3)
                        }
                    }
                }
            }
            .frame(width: 56, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if item.isTrimmed {
                        Tag(text: "Trim \(formatTime(item.trimStart))–\(formatTime(item.trimEnd))", color: .brand)
                    }
                    if item.verticalize {
                        Tag(text: "Verticaal", color: .blue)
                    } else if !item.isLandscape {
                        Tag(text: "Staand", color: .gray)
                    }
                    if !item.needsExport {
                        Tag(text: "Ongewijzigd", color: .gray)
                    }
                }
                status
            }

            Spacer(minLength: 0)

            if !item.state.isDone {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var status: some View {
        switch item.state {
        case .pending:
            Text(item.isVideo ? "Tik om te trimmen" : "Foto")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .working(let progress):
            ProgressView(value: progress)
                .tint(.brand)
        case .done(let text):
            Label(text, systemImage: "checkmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(.green)
        case .failed(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.red)
                .lineLimit(2)
        }
    }
}

struct Tag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.2), in: Capsule())
            .foregroundStyle(color == .gray ? Color.secondary : color)
    }
}

func formatTime(_ seconds: Double) -> String {
    let s = max(0, seconds)
    let minutes = Int(s) / 60
    let rest = s - Double(minutes * 60)
    return String(format: "%d:%04.1f", minutes, rest)
}
