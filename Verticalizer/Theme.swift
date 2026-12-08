import SwiftUI

enum Theme {
    static let bg = Color(red: 0.039, green: 0.039, blue: 0.043)        // #0A0A0B
    static let surface = Color(red: 0.086, green: 0.086, blue: 0.094)   // #161618
    static let surface2 = Color(red: 0.133, green: 0.133, blue: 0.145)  // #222225
    static let line = Color.white.opacity(0.07)
    static let text = Color.white
    static let muted = Color.white.opacity(0.52)
    static let accent = Color(red: 0.82, green: 1.0, blue: 0.24)        // #D1FF3D
    static let accentDim = Color(red: 0.26, green: 0.32, blue: 0.11)
    static let onAccent = Color.black
    static let danger = Color(red: 1.0, green: 0.42, blue: 0.36)
}

extension Color {
    static let brand = Theme.accent
}

/// Het app-glyph: staand frame, liggende clip in het midden, gevuld vlak erachter.
struct AppGlyph: View {
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            let fw = s * 0.42, fh = s * 0.72
            let stroke = s * 0.05
            let gap = s * 0.028
            let innerW = fw - 2 * stroke - 2 * gap
            ZStack {
                RoundedRectangle(cornerRadius: s * 0.055, style: .continuous)
                    .fill(Theme.accentDim)
                    .frame(width: innerW, height: fh - 2 * stroke - 2 * gap)
                RoundedRectangle(cornerRadius: s * 0.022, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: innerW, height: innerW * 9 / 16)
                RoundedRectangle(cornerRadius: s * 0.1, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: stroke)
                    .frame(width: fw, height: fh)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line))
    }
}

struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(Theme.muted)
    }
}

struct Pill: View {
    let text: String
    var filled = false

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .padding(.horizontal, 16)
            .frame(height: 36)
            .foregroundStyle(filled ? Theme.onAccent : Theme.text)
            .background(filled ? Theme.accent : Theme.surface2, in: Capsule())
    }
}
