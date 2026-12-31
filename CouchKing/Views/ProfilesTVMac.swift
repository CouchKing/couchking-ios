#if os(tvOS) || os(macOS)
import SwiftUI

// Profiles on Apple TV + Mac.
// • Apple TV = the Firestick picker (MainActivity showProfilePicker ~805 / avatarView ~795 /
//   showProfileCreate / showProfileEdit): "Who's watching?" 28sp, one centered row of 92dp
//   faces (the profile's picture, else its first letter on its colour) with the name under
//   them, a "＋ Add profile" circle (#241F3D, #4A4470 ring) while < 5, the cursor lands on the
//   first face, hold OK on a face = edit / remove.
// • Mac = the desktop profile manager (app.js profileManager ~2100, style.css .prof-card):
//   a 16px-radius card over a #000A scrim — "Profiles", one row per person (current = primary
//   button, others ghost) with ✎ and 🗑, "+ Add profile"; the edit view has the name, the
//   picture, the Kids switch, Save and ‹ Back.
// Same rules as iPhone (ProfileEditView): no emoji or colour pickers — a new profile shows its
// first letter on an automatic colour until a picture is chosen (ProfilesKidsTVMac.swift has
// the chooser); a Kids profile can carry an optional 4-number PIN, asked when leaving it.

/// What the create / edit forms share with iPhone's ProfileEditView.save.
enum ProfileFormRules {
    /// "" = fine; otherwise the line to show under the PIN field.
    static func pinProblem(kid: Bool, pin: String) -> String {
        let code = kid ? pin.trimmingCharacters(in: .whitespaces) : ""
        if !code.isEmpty && !(code.count == 4 && code.allSatisfy { $0.isNumber }) {
            return "The PIN needs 4 numbers — or leave it empty for no PIN"
        }
        return ""
    }
    /// Save a new or existing profile; returns the new profile's id when one was made.
    @MainActor @discardableResult
    static func save(_ session: Session, profile: Profile?, name n: String, avatar: String, color: String,
                     pic: String, kid: Bool, pin: String) -> String? {
        let code = kid ? pin.trimmingCharacters(in: .whitespaces) : ""
        // a letter avatar follows the name; a chosen emoji (older profiles) is kept
        let face = Profile.isLetterAvatar(avatar) ? Profile.letter(for: n) : avatar
        if let p = profile {
            session.renameProfile(p.id, name: n, avatar: face, color: color, pic: pic)
            if kid != p.kid || code != p.pin { session.setKid(p.id, kid: kid, pin: code) }
            return nil
        }
        let id = session.addProfile(name: n, avatar: face, color: color, pic: pic)
        if let id, kid { session.setKid(id, kid: true, pin: code) }
        return id
    }
    static let kidNote = "Only G and PG movies and kids' shows. Add a PIN if you want one to be needed to leave this profile or change its settings; leave it empty for no PIN."
}

#if os(tvOS)
enum ProfileRoute: Hashable { case create, edit(String) }

/// "Who's watching?" — the launch gate, and (with `onDone`) the rail's profile switcher.
struct TVWhoIsWatching: View {
    @EnvironmentObject var session: Session
    var onDone: (() -> Void)? = nil
    @Namespace private var ns
    @State private var path: [ProfileRoute] = []
    @State private var pinAsk: KidPinRequest?
    @State private var toDelete: Profile?
    /// Run `go` — after the PIN when this Apple TV is locked into a Kids profile and `go` leaves it.
    private func kidGate(_ target: String?, _ go: @escaping () -> Void) {
        if let kp = session.kidLock, target != kp.id { pinAsk = KidPinRequest(profile: kp, go: go) } else { go() }
    }

    /// Behind a PIN the question waits until the PIN page is gone, or it would not show.
    private func askDelete(_ p: Profile) {
        let locked = session.kidLock != nil
        kidGate(nil) { DispatchQueue.main.asyncAfter(deadline: .now() + (locked ? 0.7 : 0)) { toDelete = p } }
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                // brand header over the picker (Android showProfilePicker: 112dp logo + "CouchKing TV" 22sp bold)
                Image("Logo").resizable().scaledToFit().frame(width: TV.dp(112), height: TV.dp(112))
                TVWordmark(size: TV.sp(22)).fixedSize().padding(.top, TV.dp(6)).padding(.bottom, TV.dp(2))
                Text("Who's watching?").font(.system(size: TV.sp(28), weight: .bold)).foregroundStyle(.white)
                    .padding(.top, TV.dp(8)).padding(.bottom, TV.dp(6))
                Spacer().frame(height: TV.dp(26))
                HStack(spacing: 0) {
                    ForEach(Array(session.profiles.enumerated()), id: \.element.id) { i, p in
                        Button {
                            kidGate(p.id) {
                                session.switchProfile(p.id)
                                session.push()
                                onDone?()
                            }
                        } label: {
                            face(FaceCircle(profile: p, size: TV.dp(92)), p.name, dim: false,
                                 tag: p.kid ? (p.pin.isEmpty ? "KIDS" : "KIDS 🔒") : "")
                        }
                        .buttonStyle(TVRingButton(radius: TV.dp(18)))
                        .prefersDefaultFocus(i == 0, in: ns)
                        .ckMenu {
                            Button("Edit profile") { kidGate(nil) { path.append(.edit(p.id)) } }
                            if session.profiles.count > 1 {
                                Button("Delete profile", role: .destructive) { askDelete(p) }
                            }
                        }
                    }
                    if session.profiles.count < 5 {
                        Button { kidGate(nil) { path.append(.create) } } label: {
                            face(Text("＋").font(.system(size: TV.sp(38))).foregroundStyle(TV.dim)
                                    .frame(width: TV.dp(92), height: TV.dp(92))
                                    .background(TV.card2, in: Circle())
                                    .overlay(Circle().stroke(TV.rgb(0x4A4470), lineWidth: TV.dp(2))),
                                 "Add profile", dim: true)
                        }
                        .buttonStyle(TVRingButton(radius: TV.dp(18)))
                    }
                }
                .focusSection()
                Text("Hold OK on a profile to edit or remove it.")
                    .font(.system(size: TV.sp(13))).foregroundStyle(TV.dim)
                    .padding(.top, TV.dp(10))
                Spacer()
            }
            .padding(.top, TV.dp(24)).padding(.horizontal, TV.dp(28))   // 24dp on TV (Android), the brand sits above the question
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TV.bg.ignoresSafeArea())
            .focusScope(ns)
            .navigationDestination(for: ProfileRoute.self) { r in
                switch r {
                case .create: ProfileFormHub(profile: nil)
                case .edit(let id): ProfileFormHub(profile: session.profiles.first { $0.id == id })
                }
            }
        }
        // from the rail: Menu closes the switcher (a pushed create/edit page pops first)
        .onExitCommand(perform: path.isEmpty ? onDone : nil)
        .fullScreenCover(item: $pinAsk) { r in
            HubKidPin(request: r, onClose: { pinAsk = nil }).environmentObject(session)
        }
        .confirmDeleteProfile($toDelete) { session.deleteProfile($0.id) }
    }

    private func face<A: View>(_ avatar: A, _ name: String, dim: Bool, tag: String = "") -> some View {
        VStack(spacing: 0) {
            avatar
            Text(name).font(.system(size: TV.sp(15))).foregroundStyle(dim ? TV.dim : .white)
                .lineLimit(1).padding(.top, TV.dp(8))
            // every face keeps the same height, tagged or not, so the row stays level
            Text(tag.isEmpty ? " " : tag).font(.system(size: TV.sp(11), weight: .bold)).foregroundStyle(TV.dim)
                .padding(.top, TV.dp(3))
        }
        .padding(.horizontal, TV.dp(14)).padding(.top, TV.dp(14)).padding(.bottom, TV.dp(12))
    }
}
#endif

/// Create / edit (showProfileCreate / showProfileEdit on TV; the Mac's first-run page): the
/// face as it will look, name, Choose picture, the Kids switch with its optional PIN,
/// Save / Create, Delete.
struct ProfileFormHub: View {
    @EnvironmentObject var session: Session
    @Environment(\.dismiss) private var dismiss
    let profile: Profile?
    /// First run (Android showProfileCreate(first = true)): the new profile becomes active and
    /// `onDone` continues to the shelves picker.
    var first = false
    var onDone: (() -> Void)? = nil
    @State private var name = ""
    @State private var avatar = ""
    @State private var color = ""
    @State private var pic = ""
    @State private var kid = false
    @State private var pin = ""
    @State private var pinError = ""
    @State private var loaded = false
    @State private var toDelete: Profile?

    #if os(tvOS)
    private static let faceSize = TV.dp(84)
    #else
    private static let faceSize: CGFloat = 84
    #endif

    var body: some View {
        HubPage(title: first ? "Create your profile" : (profile == nil ? "Add a profile" : "Edit profile"), root: first) {
            HubDim(text: profile == nil ? "Your watchlist, progress, and picks stay yours."
                                        : "Change the name or picture — or remove this profile.")
            FaceCircle(profile: nil, size: Self.faceSize,
                       glyph: Profile.isLetterAvatar(avatar) ? Profile.letter(for: name) : avatar,
                       tint: color, pic: pic)
                .padding(.vertical, HubRowGap.v)
            HubField(hint: "Name", text: $name)
            NavigationLink { HubPicChooser(pic: $pic) } label: {
                HubRowLabel(label: pic.isEmpty ? "Choose picture" : "Change picture",
                            value: pic.isEmpty ? "Characters, shows, movies, faces" : "")
            }
            .buttonStyle(HubRowStyle())
            .padding(.vertical, HubRowGap.v)
            if !pic.isEmpty {
                HubRow(label: "Remove picture", value: "Back to the letter") { pic = "" }
            }
            if !first {
                // 🧒 Kids profile + optional PIN (iPhone / Android / web parity)
                HubRow(label: "Kids profile", value: kid ? "On" : "Off") { kid.toggle(); pinError = "" }
                if kid {
                    HubField(hint: "PIN — 4 numbers (optional)", text: $pin).ckNumberField()
                    if !pinError.isEmpty { HubErrorText(text: pinError) }
                    HubDim(text: ProfileFormRules.kidNote)
                }
            }
            HubPill(text: first ? "Start watching" : (profile == nil ? "Create" : "Save")) { save() }
            if let p = profile, session.profiles.count > 1 {
                HubRow(label: "Delete profile") { toDelete = p }
            }
        }
        .confirmDeleteProfile($toDelete) { session.deleteProfile($0.id); dismiss() }
        .onAppear {
            guard !loaded else { return }   // coming back from the picture chooser must not reset the form
            loaded = true
            if let p = profile { name = p.name; avatar = p.avatar; color = p.color; pic = p.pic; kid = p.kid; pin = p.pin }
            else { color = ProfileChoices.colors[session.profiles.count % ProfileChoices.colors.count] }
        }
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        pinError = ProfileFormRules.pinProblem(kid: kid, pin: pin)
        guard pinError.isEmpty else { return }
        let id = ProfileFormRules.save(session, profile: profile, name: n, avatar: avatar, color: color,
                                       pic: pic, kid: kid, pin: pin)
        if first, let id { session.switchProfile(id) }
        if first { onDone?() } else { dismiss() }
    }
}

#if os(macOS)
/// The desktop profile manager card. `gate` = launch "who's watching" (no scrim dismiss);
/// otherwise it's the rail's overlay and `onClose` removes it.
struct MacProfileManager: View {
    @EnvironmentObject var session: Session
    var gate = false
    var onClose: (() -> Void)? = nil
    @State private var editing: Profile?
    @State private var creating = false
    @State private var choosing = false     // the picture chooser, inside the card
    @State private var name = ""
    @State private var avatar = ""
    @State private var color = ""
    @State private var pic = ""
    @State private var kid = false
    @State private var pin = ""
    @State private var pinError = ""
    @State private var confirmDelete: Profile?
    @State private var pinAsk: KidPinRequest?

    /// Run `go` — after the PIN when this Mac is locked into a Kids profile and `go` leaves it.
    private func kidGate(_ target: String?, _ go: @escaping () -> Void) {
        if let kp = session.kidLock, target != kp.id { pinAsk = KidPinRequest(profile: kp, go: go) } else { go() }
    }

    var body: some View {
        ZStack {
            (gate ? Desk.bg : Color.black.opacity(0.67)).ignoresSafeArea()
                .onTapGesture { if !gate { onClose?() } }
            VStack(spacing: 20) {
                if gate {   // the launch "who's watching": logo + "CouchKing TV" over the card (Android picker header)
                    VStack(spacing: 8) {
                        Image("Logo").resizable().scaledToFit().frame(width: 72, height: 72)
                        DeskWordmark(size: 22).fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 12.8) {
                    if choosing { chooseView }
                    else if editing != nil || creating { editView }
                    else { listView }
                }
                .padding(22.4)
                .frame(minWidth: 340, alignment: .leading)
                .fixedSize()
                .background(Desk.card, in: RoundedRectangle(cornerRadius: 16))
            }
            if let p = confirmDelete {
                ConfirmCard(title: "Delete profile \"\(p.name)\"?", text: "Its library, progress and watched marks go with it.", confirm: "Delete") {
                    let wasCurrent = p.id == session.currentProfile
                    session.deleteProfile(p.id)
                    if wasCurrent, let first = session.profiles.first { session.switchProfile(first.id) }
                    confirmDelete = nil
                } cancel: { confirmDelete = nil }
            }
            if let r = pinAsk {
                HubKidPin(request: r, onClose: { pinAsk = nil })
            }
        }
    }

    private var listView: some View {
        Group {
            Text("Profiles").font(.system(size: 18.7, weight: .bold)).foregroundStyle(Desk.fg)
            ForEach(session.profiles) { p in
                HStack(spacing: 9.6) {
                    Button { kidGate(p.id) { session.switchProfile(p.id); session.push(); onClose?() } } label: {
                        HStack(spacing: 10) {
                            FaceCircle(profile: p, size: 28)
                            Text(p.name).lineLimit(1)
                            if p.kid {
                                Text(p.pin.isEmpty ? "KIDS" : "KIDS 🔒").font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(Desk.muted)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(DeskButton(kind: p.id == session.currentProfile ? .primary : .ghost))
                    Button { kidGate(nil) { open(p) } } label: { Image(systemName: "pencil") }.buttonStyle(DeskButton(kind: .ghost, small: true)).help("Edit")
                    if session.profiles.count > 1 {
                        Button { kidGate(nil) { confirmDelete = p } } label: { Image(systemName: "trash") }.buttonStyle(DeskButton(kind: .ghost, small: true)).help("Delete profile")
                    }
                }
            }
            if session.profiles.count < 5 {
                Button("+ Add profile") { kidGate(nil) { open(nil) } }.buttonStyle(DeskButton(kind: .ghost))
            }
        }
    }

    private var editView: some View {
        Group {
            Text(editing != nil ? "Edit profile" : "New profile").font(.system(size: 18.7, weight: .bold)).foregroundStyle(Desk.fg)
            HStack(spacing: 14) {
                FaceCircle(profile: nil, size: 72,
                           glyph: Profile.isLetterAvatar(avatar) ? Profile.letter(for: name) : avatar,
                           tint: color, pic: pic)
                VStack(alignment: .leading, spacing: 8) {
                    Button(pic.isEmpty ? "Choose picture" : "Change picture") { choosing = true }
                        .buttonStyle(DeskButton(kind: .ghost, small: true))
                    if !pic.isEmpty {
                        Button("Remove picture") { pic = "" }.buttonStyle(DeskButton(kind: .ghost, small: true))
                    }
                }
            }
            DeskField(placeholder: "Name", text: $name).frame(width: 340)
            // 🧒 Kids profile + optional PIN (iPhone / Android / web parity)
            Toggle("Kids profile", isOn: $kid)
                .toggleStyle(.switch)
                .font(.system(size: 15, weight: .bold)).foregroundStyle(Desk.fg)
            if kid {
                DeskField(placeholder: "PIN — 4 numbers (optional)", text: $pin).frame(width: 340)
                if !pinError.isEmpty {
                    Text(pinError).font(.system(size: 13)).foregroundStyle(Desk.danger).frame(width: 340, alignment: .leading)
                }
                Text(ProfileFormRules.kidNote).font(.system(size: 13)).foregroundStyle(Desk.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 340, alignment: .leading)
            }
            Button("Save") { save() }.buttonStyle(DeskButton(kind: .primary))
            Button("‹ Back") { editing = nil; creating = false }.buttonStyle(DeskButton(kind: .ghost))
        }
    }

    private var chooseView: some View {
        Group {
            Text("Choose picture").font(.system(size: 18.7, weight: .bold)).foregroundStyle(Desk.fg)
            ScrollView {
                PicChooserBody(pic: $pic) { choosing = false }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 600, height: 460)
            Button("‹ Back") { choosing = false }.buttonStyle(DeskButton(kind: .ghost))
        }
    }

    private func open(_ p: Profile?) {
        editing = p; creating = p == nil
        choosing = false; pinError = ""
        name = p?.name ?? ""; avatar = p?.avatar ?? ""; pic = p?.pic ?? ""
        kid = p?.kid ?? false; pin = p?.pin ?? ""
        color = p?.color ?? ProfileChoices.colors[session.profiles.count % ProfileChoices.colors.count]
    }

    private func save() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        pinError = ProfileFormRules.pinProblem(kid: kid, pin: pin)
        guard pinError.isEmpty else { return }
        ProfileFormRules.save(session, profile: editing, name: n, avatar: avatar, color: color,
                              pic: pic, kid: kid, pin: pin)
        editing = nil; creating = false
    }
}
#endif
#endif
