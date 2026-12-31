import SwiftUI

/// The four plan messages (AJ Dec 30), same words as the web and Android apps. Only people who
/// have or had a plan ever meet one: everyone else has the plain app.
enum PlanKind: String, Identifiable {
    case over, live, stream, many, device
    var id: String { rawValue }

    /// title, what to do, before the address, button
    var words: (title: String, what: String, at: String, go: String) {
        switch self {
        case .over: return ("Your subscription ended", "Subscribe to keep watching.", "Subscribe at", "Subscribe")
        case .live: return ("Live TV isn't part of your plan", "Add it any time and it shows up here.", "Manage your plan at", "Manage my plan")
        case .stream: return ("Movies and shows aren't part of your plan", "Add them any time and they show up here.", "Manage your plan at", "Manage my plan")
        case .many: return ("Too many devices", "Every device on your plan is in use. Stop one, then press play again.", "Need more? Add devices at", "Add devices")
        case .device: return ("This device was signed out", "Ask the account holder.", "", "")
        }
    }

    /// What a refused stream address means: 429 = every device in use, 403 = not in the plan (or the plan ended).
    static func gate(_ code: Int, live: Bool, ended: Bool) -> PlanKind? {
        switch code {
        case 429: return .many
        case 403: return ended ? .over : (live ? .live : .stream)
        default: return nil
        }
    }
    /// The message a stream list carries on its first row, if any.
    static func of(_ body: [String: Any]) -> PlanKind? {
        let first = (body["streams"] as? [[String: Any]])?.first
        // on = true, or any words at all (the server sends ckUpsell: "stream")
        func yes(_ v: Any?) -> Bool { (v as? Bool) == true || !((v as? String) ?? "").isEmpty }
        let on = { (k: String) in yes(body[k]) || yes(first?[k]) }
        if on("ckExpired") { return .over }
        if on("ckUpsell") { return .stream }
        if (first?["ckBlocked"] as? Bool) == true { return why(body, .many) }
        return nil
    }
    /// "Too many devices" that is really THIS device having been signed out by the account holder
    /// (`ckWhy: "device"` on the answer or its first row).
    static func why(_ body: [String: Any], _ kind: PlanKind?) -> PlanKind? {
        guard kind == .many else { return kind }
        let first = (body["streams"] as? [[String: Any]])?.first
        return (body["ckWhy"] as? String) == "device" || (first?["ckWhy"] as? String) == "device" ? .device : .many
    }
    /// The server's "Live TV isn't in your plan" answer to a channel's stream list: a row with
    /// no address to play, only a link out.
    static func liveNo(_ body: [String: Any], ended: Bool) -> PlanKind? {
        let no = (body["streams"] as? [[String: Any]])?.first {
            (($0["url"] as? String) ?? "").isEmpty && !(($0["externalUrl"] as? String) ?? "").isEmpty
                && (($0["name"] as? String) ?? "").contains("CouchKing Live")
        }
        guard let no else { return nil }
        return ended || ((no["title"] as? String) ?? "").lowercased().contains("ended") ? .over : .live
    }
    /// The message clip a stream address was sent to, if it is one of these.
    static func clip(_ chain: [String]) -> PlanKind? {
        for hop in chain.map({ $0.lowercased() }) {
            if hop.contains("ck-toomany") { return .many }
            if hop.contains("ck-expired") { return .over }
            if hop.contains("ck-noplan") { return .stream }
        }
        return nil
    }
}

/// The one look for all four: logo, what's up, couchking.app/join, and the email it has to be.
/// `onClose` = it covers something and gets a button to close it; without one it is part of a page.
/// Apple TV has no browser, so there it never has a button that opens anything.
struct PlanCardView: View {
    @EnvironmentObject var session: Session
    let kind: PlanKind
    var onClose: (() -> Void)? = nil
    #if !os(tvOS)
    @Environment(\.openURL) private var openURL
    #endif

    private static let purple = Color(hex: "#7B5BF5")
    private static let soft = Color(hex: "#B2ACCC")
    private var u: CGFloat { Platform.isTV ? 2 : 1 }
    /// The plan's email, when the plan is on this account's own email.
    private var mail: String { session.planOwn ? session.email : "" }

    var body: some View {
        let w = kind.words
        VStack(spacing: 0) {
            Image("Logo").resizable().scaledToFit().frame(height: 84 * u)
            Text(w.title).font(.system(size: 22 * u, weight: .bold)).foregroundStyle(.white).padding(.top, 8 * u)
            Text(w.what).font(.system(size: 14.5 * u)).foregroundStyle(Self.soft).padding(.top, 6 * u)
            if kind != .device {     // nothing to buy there: the account holder let this device go
                Text(w.at).font(.system(size: 14.5 * u)).foregroundStyle(Self.soft).padding(.top, 12 * u)
                Text("couchking.app/join").font(.system(size: 17 * u, weight: .bold)).foregroundStyle(Color(hex: "#F1ECFF"))
                    .padding(.horizontal, 18 * u).padding(.vertical, 6 * u)
                    .background(Self.purple, in: Capsule())
                    .padding(.top, 6 * u)
                emailLine.font(.system(size: 14.5 * u)).foregroundStyle(Self.soft).padding(.top, 10 * u)
            }
            buttons
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24 * u)
        .frame(maxWidth: 440 * u)
        .background(LinearGradient(colors: [Color(hex: "#2B2350"), Color(hex: "#171329")], startPoint: .top, endPoint: .bottom),
                    in: RoundedRectangle(cornerRadius: 22 * u))
        .overlay(RoundedRectangle(cornerRadius: 22 * u).stroke(Self.purple.opacity(0.45), lineWidth: u))
    }

    private var emailLine: Text {
        mail.isEmpty ? Text("Use the same email as before")
                     : Text("Use the same email ") + Text(mail).bold().foregroundColor(.white)
    }

    @ViewBuilder private var buttons: some View {
        #if os(tvOS)
        if let onClose { button("OK", main: true, onClose) }
        #else
        if kind == .device {
            if let onClose { button("OK", main: true, onClose) }
        } else if kind == .many, let onClose {
            button("OK", main: true, onClose)
            button(kind.words.go, main: false, open)
        } else {
            button(kind.words.go, main: true, open)
            if let onClose { button("Not now", main: false, onClose) }
        }
        #endif
    }

    private func button(_ text: String, main: Bool, _ go: @escaping () -> Void) -> some View {
        let label = Text(text).font(.system(size: 15 * u, weight: .bold)).foregroundStyle(.white)
            .frame(width: 220 * u).padding(.vertical, 11 * u)
            .background(main ? Self.purple : Color(hex: "#2F2856"), in: RoundedRectangle(cornerRadius: 14 * u))
        #if os(tvOS)
        return Button(action: go) { label }.buttonStyle(TVRingButton(radius: 14 * u)).padding(.top, 12 * u)
        #else
        return Button(action: go) { label }.buttonStyle(.plain).padding(.top, 12 * u)
        #endif
    }

    #if !os(tvOS)
    /// couchking.app/join with the member's email filled in.
    private func open() {
        let e = mail.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        if let url = URL(string: "https://couchking.app/join" + (e.isEmpty ? "" : "#e=" + e)) { openURL(url) }
    }
    #endif
}

extension View {
    /// A plan message over whatever is on screen. `onClose` runs once it is gone, however it was closed.
    func planCover(_ kind: Binding<PlanKind?>, onClose: (() -> Void)? = nil) -> some View {
        #if os(macOS)
        sheet(item: kind, onDismiss: onClose) { k in
            PlanCardView(kind: k, onClose: { kind.wrappedValue = nil })
                .padding(20).background(Color(hex: "#0C0B14"))
        }
        #else
        fullScreenCover(item: kind, onDismiss: onClose) { k in
            PlanCardView(kind: k, onClose: { kind.wrappedValue = nil })
                .padding(24 * (Platform.isTV ? 2 : 1))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .presentationBackground(Color.black.opacity(0.72))
        }
        #endif
    }
}
