import Foundation
import SwiftUI
import Combine

// Account + profile session, mirroring Android's Store.kt semantics:
// - per-profile content state (watchlist/watched/continue/positions/ratings/prefs)
// - state sync via POST /tvapp/state (server merges: tombstones, newest-ts ratings)
// - profiles carry "#tag" (id last-4) so the server attributes plays per person
@MainActor
final class Session: ObservableObject {
    static let shared = Session()

    /// goes up when this profile's Live TV favorites changed on another device
    @Published var liveFavsMoved = 0
    @Published var email: String = UserDefaults.standard.string(forKey: "email") ?? ""
    @Published var token: String = UserDefaults.standard.string(forKey: "token") ?? ""
    @Published var profiles: [Profile] = []
    @Published var currentProfile: String = UserDefaults.standard.string(forKey: "curProfile") ?? "" {
        didSet { libIds = nil; seenIds = nil }
    }
    @Published var addons: [Addon] = []
    @Published var liveTvOn = false
    @Published var catalogs: [AddonCatalog] = []   // the addon manifest's catalog list
    /// Bumped by the player on exit (Android `homeStale`) so Home re-pulls + repaints CW.
    @Published var homeStale = 0
    /// Bumped whenever the active accent changes (per-profile load / switch / pick). RootView
    /// keys its body on this so the whole tree repaints onto the new hue (Android recreate()).
    @Published var themeTick = 0   // the colour changed: open pages repaint where they are
    @Published var treeTick = 0    // someone else is watching: the whole app starts over
    /// The last accent hex pushed to Theme — lets the 60s pull skip a tree rebuild when the
    /// synced accent is unchanged (only load / switch / pick / a real cross-device change repaint).
    private var lastAccentHex = ""
    /// Mandatory store update gate (Android showStoreMandatoryUpdate): set → blocking screen.
    @Published var updateRequired: StoreVersion?
    @Published var state: [String: Any] = [:] {  // full account blob; states[pid] = per-profile
        didSet { libIds = nil; seenIds = nil }
    }
    // every poster on screen asks "in the library? watched?" on every repaint: answered from these two
    // sets (rebuilt after a change) instead of walking the whole lists per poster (Dec 28)
    private var libIds: Set<String>?
    private var seenIds: Set<String>?
    /// Fires once things have gone quiet after a burst of changes (one sync = several). Home's Continue
    /// row listens to this instead of recomputing on every single one.
    let settled = PassthroughSubject<Void, Never>()
    private var settledFeed: AnyCancellable?
    // cached access status (Android Store.accessExpiry/accessDaysLeft): drives the Settings
    // account card + the play-time expiry banner. Browsing never blocks on it.
    @Published var accessExpiry: String = UserDefaults.standard.string(forKey: "accessExpiry") ?? ""
    @Published var accessDaysLeft: Int = UserDefaults.standard.object(forKey: "accessDaysLeft") as? Int ?? -1
    /// paid device count (one number, live + streaming) — shown on the Settings account card
    @Published var accessDevices: Int = UserDefaults.standard.object(forKey: "accessDevices") as? Int ?? 0
    /// The plan is on this account's own email (/tvapp/access `own`); false = the plan cards say "the same email as before".
    @Published var planOwn: Bool = UserDefaults.standard.object(forKey: "accessOwn") as? Bool ?? true
    /// The /tvapp/access verdict (`allowed`), cached across launches. Streams and Live TV exist
    /// only while this is true — an expired or revoked key silently degrades the app to the
    /// tracker shell (no tab, no rows, no "no streams" message; nothing that opens onto an error).
    @Published var accessAllowed: Bool = UserDefaults.standard.bool(forKey: "accessAllowed")
    /// Android Sync.pulledOk: one successful /tvapp/state pull this process — until then an
    /// empty profile list means "couldn't ask", never "brand-new account".
    @Published var pulledOk = false
    /// Android profilePicked: "Who's watching?" is answered once per SITTING (cold open always
    /// asks, even with a single profile; leaving the app ends the sitting — see wentBackground).
    @Published var profilePicked = false
    /// Android Ck.wentBackground (2.0.257 Netflix-style sessions): set when the app leaves the
    /// foreground; the next return re-asks "Who's watching?" — unless a player is still open
    /// (returning from playback / PiP / background audio never re-asks). Not @Published: it's
    /// only read at the foreground transition.
    var wentBackground = false
    /// Onboarding done (signed in once, or chose "Continue as guest") — the login screen is the
    /// front door until then, and again after sign-out.
    @Published var onboarded = UserDefaults.standard.bool(forKey: "onboarded")

    static let appVer = "ios-" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")

    /// The account blob lives on disk like Android's prefs (Store.kt): profiles, addons and every
    /// profile's library are there on a cold open — offline, before the first pull, instantly.
    init() {
        if let d = UserDefaults.standard.data(forKey: "acctstate"),
           let st = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            state = st
            profiles = (st["profiles"] as? [[String: Any]] ?? []).compactMap(Profile.init)
            var list = st["addons"] as? [[String: Any]] ?? []
            if list.isEmpty, let states = st["states"] as? [String: Any] {
                for (_, v) in states {
                    if let a = (v as? [String: Any])?["addons"] as? [[String: Any]], !a.isEmpty { list = a; break }
                }
            }
            addons = list.compactMap {
                guard let u = $0["url"] as? String, !u.isEmpty else { return nil }
                return Addon(url: u, name: $0["name"] as? String ?? "Addon")
            }
        }
        // cold start: paint the already-picked profile's accent before the first frame
        if !currentProfile.isEmpty {
            lastAccentHex = pref("accentColor", "")
            Theme.applyAccent(lastAccentHex)
        }
        let out = settled
        settledFeed = objectWillChange.debounce(for: .milliseconds(400), scheduler: RunLoop.main).sink { _ in out.send() }
    }

    /// Saving the account to the device: the blob is turned into bytes on its own queue (on the main
    /// thread it was a hitch on every save, every 30 s during a video). Order is kept, an older save never
    /// lands after a newer one, and a wipe (sign-out) cancels whatever was still waiting.
    private nonisolated static let saveQ = DispatchQueue(label: "app.couchking.save", qos: .userInitiated)
    private nonisolated static let saves = SaveTickets()
    private func persist() {
        let snap = state, n = Self.saves.next()
        Self.saveQ.async {
            guard Self.saves.isNewest(n), JSONSerialization.isValidJSONObject(snap),
                  let d = try? JSONSerialization.data(withJSONObject: snap) else { return }
            Self.saves.ifNewest(n) { UserDefaults.standard.set(d, forKey: "acctstate") }
        }
    }
    /// Leaving the app: wait for the last save to be on the device.
    func finishSaving() { Self.saveQ.sync {} }

    var signedIn: Bool { !email.isEmpty && !token.isEmpty }
    /// The account's synced state carries a user-added addon (any device).
    var hasAddon: Bool { !addons.isEmpty }
    /// A service account: signed in with an addon attached (on any device — it rides the synced
    /// state). Stream rows, Continue Watching and Live TV exist for these accounts, exactly like
    /// Android; an expired key shows the expiry banner where streams would be, Live TV outside
    /// the plan shows the locked panel. Everyone else is the pure tracker shell.
    var canStream: Bool { signedIn && hasAddon }
    /// Android profileGate: signed in, profiles known, nobody picked yet this process.
    var needsProfilePick: Bool { signedIn && !profiles.isEmpty && !profilePicked }
    /// Android profileGate → showProfileCreate(first): an account whose synced state has NO
    /// profiles (only once a pull actually succeeded) names its first profile.
    var needsProfileCreate: Bool { signedIn && profiles.isEmpty && pulledOk && !profilePicked }

    func setOnboarded(_ on: Bool) {
        onboarded = on
        UserDefaults.standard.set(on, forKey: "onboarded")
    }

    /// Which account the on-device library belongs to. Survives sign-out (unlike email/token)
    /// so a later sign-in by a DIFFERENT email still knows the local state isn't theirs.
    var contentOwner: String {
        get { UserDefaults.standard.string(forKey: "contentOwner") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "contentOwner") }
    }

    /// ≤0 days with a real expiry date = expired/revoked (Android isExpired). Browse stays
    /// open — only the stream list shows the banner, at play time.
    var isExpired: Bool {
        signedIn && !accessExpiry.isEmpty && accessDaysLeft <= 0 && accessDaysLeft > -3650
    }

    /// "AJ #b9e1" — the per-person label every play/click carries (Android parity).
    var profileSeg: String {
        guard let p = profiles.first(where: { $0.id == currentProfile }) else { return "" }
        return "\(p.name) #\(String(p.id.suffix(4)))"
    }

    func boot() async {
        await checkStoreVersion()
        guard signedIn else { return }
        // Oct 27 cold-start: warm TLS/connection to the heavy hosts the first Home load hits so
        // connection setup overlaps boot instead of blocking the first TMDB fetch.
        Task.detached {
            for h in ["https://api.themoviedb.org", "https://image.tmdb.org"] {
                if let u = URL(string: h) { _ = try? await URLSession.shared.data(from: u) }
            }
        }
        await pull()
        await detectLiveTv()
        // every 15 s a tiny "did another device change anything?"; the full pull only when the
        // answer moved, or once a minute if the server doesn't know the question (Android liveSyncTick)
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(15))
                await self?.quickSync()
            }
        }
    }

    private var syncVer = ""
    private var syncFullAt = Date()
    private var syncFavs: (String, Set<String>)? = nil
    func quickSync() async {
        guard signedIn else { return }
        func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
        let prof = currentProfile
        var ver = ""
        if let r = try? await API.jsonStatus("/tvapp/ver?e=\(q(email))&t=\(q(token))&p=\(q(prof))&k=\(q(subKey))", fresh: true), r.1 == 200 {
            ver = r.0["v"] as? String ?? ""
            if let f = r.0["favs"] as? [String], prof == currentProfile {
                let now = Set(f)
                if let old = syncFavs, old.0 == prof, old.1 != now { liveFavsMoved += 1 }
                syncFavs = (prof, now)
            }
        }
        let gap: TimeInterval = ver.isEmpty ? 55 : (ver == syncVer ? 170 : 0)
        guard Date().timeIntervalSince(syncFullAt) >= gap else { return }
        syncFullAt = Date()
        if !ver.isEmpty { syncVer = ver }
        await pull()
    }

    /// Same contract as Android Sync.auth / desktop auth(): POST /tvapp/auth
    /// {email, password, mode: "signin"|"signup", name?, appVer} → {ok, token, error?, created?}.
    /// NOTHING commits until the credentials are accepted (Android Sync.auth order) — a
    /// typo'd or abandoned sign-in must never wipe the real owner's library or leave the
    /// device half signed-in as a garbage account. Returns the error to show, nil on success.
    func signIn(email rawEmail: String, password: String, create: Bool, name: String = "") async -> String? {
        let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@"), email.contains(".") else { return "Enter a valid email" }
        guard !password.isEmpty else { return "Enter email and password" }
        if create && password.count < 4 { return "Password needs 4+ characters" }
        do {
            var body: [String: Any] = ["email": email, "password": password,
                                       "mode": create ? "signup" : "signin", "appVer": Self.appVer]
            if create { body["name"] = name.trimmingCharacters(in: .whitespaces) }
            let (r, code) = try await API.postStatus("/tvapp/auth", body: body)
            let ok = (r["ok"] as? Bool) ?? false
            guard ok || code == 200, let t = r["token"] as? String, !t.isEmpty else {
                if let e = r["error"] as? String, !e.isEmpty { return e }
                switch code {
                case 401, 403: return create ? "Couldn't create the account" : "Wrong email or password"
                case 0: return "Can't reach CouchKing — check your connection"
                default: return create ? "Couldn't create the account" : "Sign-in failed"
                }
            }
            // verified — NOW commit. A DIFFERENT account than the one this device's library
            // belongs to: start clean (content-owner guard, Store.contentOwner parity).
            if !contentOwner.isEmpty && contentOwner.lowercased() != email {
                clearContentState()
            }
            contentOwner = email
            self.email = email
            UserDefaults.standard.set(email, forKey: "email")
            // same email returning after sign-out: everything comes back from the on-device
            // stash BEFORE any network — profiles, addons, every profile's library/continue
            unstashAccount(email)
            self.token = t
            UserDefaults.standard.set(t, forKey: "token")
            #if os(iOS)
            Push.register()   // fresh sign-in → APNs prompt + token upload (Oct 22)
            #endif
            profilePicked = false
            pulledOk = false
            setOnboarded(true)
            // Android finishAuth: restore the account BEFORE the who's-watching gate, with
            // retries — one dropped request must never read as "brand-new account"
            var pulled = false, acc = false
            for _ in 0..<3 {
                if !pulled { pulled = await pull() }
                if !acc { acc = await checkAccess() }
                if pulled && acc { break }
                try? await Task.sleep(for: .milliseconds(1200))
            }
            await detectLiveTv()
            return nil
        } catch { return "Can't reach CouchKing — check your connection" }
    }

    /// Forgot password (Android showForgotPassword): POST /tvapp/reset-request {email} — the
    /// service always answers the same way so nobody can probe for accounts.
    func requestReset(email: String) async -> Bool {
        let e = email.trimmingCharacters(in: .whitespaces).lowercased()
        return (try? await API.postJSON("/tvapp/reset-request", body: ["email": e])) != nil
    }

    /// POST /tvapp/reset {email, code, password} → {ok} then a normal sign-in with the new
    /// password. Returns the error to show, nil when signed in.
    func resetPassword(email: String, code: String, password: String) async -> String? {
        let e = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard let r = try? await API.postJSON("/tvapp/reset", body: ["email": e, "code": code.trimmingCharacters(in: .whitespaces), "password": password]) else {
            return "Can't reach CouchKing — check your connection"
        }
        guard r["ok"] as? Bool == true else {
            return (r["error"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Wrong or expired code"
        }
        return await signIn(email: e, password: password, create: false)
    }

    /// Android sign-out semantics: park the WHOLE account state under its email (device-local
    /// safety net so re-sign-in restores instantly, even offline), then a guest starts CLEAN —
    /// addons, library, Live TV all leave with the account. The serviceBase deliberately
    /// SURVIVES: it's where accounts live, not account content.
    func signOut() {
        stashAccount()
        email = ""; token = ""
        UserDefaults.standard.removeObject(forKey: "email")
        UserDefaults.standard.removeObject(forKey: "token")
        clearContentState()
        setAccessStatus(expires: "", daysLeft: -1, allowed: false)
        profilePicked = false; pulledOk = false
        setOnboarded(false)   // the login screen is the front door again
        applyAccentFromPrefs(force: false)   // …and it is purple, not the color the last person picked
    }

    /// Wipe everything an ACCOUNT owns from memory + device: library, profiles, addons,
    /// Live TV. Without this, sign-in merged the device's existing library into the new
    /// account and pushed it up — every email used on the device "shared" one library.
    func clearContentState() {
        state = [:]; profiles = []; addons = []; liveTvOn = false; catalogs = []
        currentProfile = ""
        UserDefaults.standard.set("", forKey: "curProfile")
        _ = Self.saves.next()   // a save still in line belongs to the account that just left
        UserDefaults.standard.removeObject(forKey: "acctstate")
    }

    private func stashKey(_ e: String) -> String {
        "acctstash:" + e.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    func stashAccount() {
        guard !email.isEmpty, !state.isEmpty,
              JSONSerialization.isValidJSONObject(state),
              let d = try? JSONSerialization.data(withJSONObject: state) else { return }
        UserDefaults.standard.set(d, forKey: stashKey(email))
    }

    @discardableResult
    func unstashAccount(_ email: String) -> Bool {
        let k = stashKey(email)
        guard let d = UserDefaults.standard.data(forKey: k),
              let st = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return false }
        apply(st)   // local state is empty right after sign-out/owner-wipe, so apply = restore
        UserDefaults.standard.removeObject(forKey: k)
        return true
    }

    func dropStash(_ email: String) { UserDefaults.standard.removeObject(forKey: stashKey(email)) }

    /// Permanently delete the account server-side (App Store requires this for apps with
    /// account creation), then forget it locally. Returns false when unreachable/refused.
    func deleteAccount() async -> Bool {
        guard signedIn else { return false }
        guard let r = try? await API.postJSON("/tvapp/delete", body: ["email": email, "token": token]),
              r["ok"] as? Bool == true else { return false }
        dropStash(email)
        email = ""; token = ""
        UserDefaults.standard.removeObject(forKey: "email")
        UserDefaults.standard.removeObject(forKey: "token")
        contentOwner = ""
        clearContentState()
        setAccessStatus(expires: "", daysLeft: -1, allowed: false)
        return true
    }

    func setAccessStatus(expires: String, daysLeft: Int, allowed: Bool? = nil, devices: Int? = nil, own: Bool? = nil) {
        if let own { if planOwn != own { planOwn = own }; UserDefaults.standard.set(own, forKey: "accessOwn") }
        // only real changes: each assignment repaints everything on screen
        if accessExpiry != expires { accessExpiry = expires }
        if accessDaysLeft != daysLeft { accessDaysLeft = daysLeft }
        UserDefaults.standard.set(expires, forKey: "accessExpiry")
        UserDefaults.standard.set(daysLeft, forKey: "accessDaysLeft")
        if let devices { if accessDevices != devices { accessDevices = devices }; UserDefaults.standard.set(devices, forKey: "accessDevices") }
        if let allowed {
            if accessAllowed != allowed { accessAllowed = allowed }
            UserDefaults.standard.set(allowed, forKey: "accessAllowed")
        }
    }

    /// Every foreground (Android onResume parity): pull cross-device state, refresh the
    /// cached expiry, pick up an addon assigned AFTER sign-in without visiting Settings,
    /// and re-detect Live TV so the tab appears/disappears live.
    func foregroundResume() async {
        await checkStoreVersion()   // re-check on every foreground; clears a stale gate once updated
        guard signedIn else { return }
        await pull()
        await checkAccess()
        await detectLiveTv()
    }

    @discardableResult
    func pull() async -> Bool {
        guard signedIn else { return false }
        // upgrade migration: devices from before contentOwner existed — the signed-in
        // account claims the local library so a future different-email sign-in wipes it
        if contentOwner.isEmpty { contentOwner = email }
        let e = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let t = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        // dev = which install is asking (the same id as d= elsewhere); the server may use it, older ones ignore it
        let dev = API.deviceId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let r = try? await API.jsonStatus("/tvapp/state?e=\(e)&t=\(t)&dev=\(dev)") else { return false }
        // 401/403 = token revoked server-side (/logout, password change) — sign this device
        // out for real instead of living on local state forever (AJ Oct 16, Brandon)
        if r.1 == 401 || r.1 == 403 {
            await MainActor.run { signOut() }
            return false
        }
        guard r.1 == 200 else { return false }
        apply(r.0)
        if !pulledOk { pulledOk = true }
        // send the union back only when this device has something the server doesn't: an upload counts as a
        // change there, so answering every pull with one kept the two going around in circles
        if !StateMerge.serverHasAll(state, server: r.0, profile: currentProfile) { push(save: false) }
        return true
    }

    /// GET /tvapp/access (Android Addons.access / checkAccessThen, desktop bootstrap): caches
    /// expires/daysLeft for the Settings card + the play-time expiry banner, and when the account
    /// is allowed and has an ASSIGNED addon that isn't attached yet, attaches it as account data
    /// — the addon then rides the synced state to every device; nobody pastes anything.
    @discardableResult
    func checkAccess() async -> Bool {
        guard signedIn else { return false }
        let e = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let t = token.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? token
        // appVer rides every access check so /stale sees the REAL installed version, not the
        // sign-in-era one (Nov 3 — devices that stay signed in looked ancient forever)
        guard let r = try? await API.json("/tvapp/access?e=\(e)&t=\(t)&appVer=\(Self.appVer)") else { return false }
        // `allowed` absent (older service) = the service didn't say no
        let allowed = (r["allowed"] as? Bool) ?? true
        setAccessStatus(expires: r["expires"] as? String ?? "",
                        daysLeft: r["daysLeft"] as? Int ?? -1,
                        allowed: allowed,
                        devices: r["devices"] as? Int ?? 0,
                        own: (r["own"] as? Bool) ?? true)
        if allowed, addons.isEmpty, let assigned = r["addon"] as? String, !assigned.isEmpty {
            let u = API.normalizeAddress(assigned)
            // the probe only gives a prettier name, never a gate (Android finishAuth)
            let name = ((try? await API.json("/manifest.json", base: u))?["name"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 } ?? "CouchKing"
            addons.append(Addon(url: u, name: name))
            state["addons"] = addons.map { ["url": $0.url, "name": $0.name] }
            push()
            await detectLiveTv()   // the tab appears now, not on the next relaunch
        }
        return true
    }

    static var pushNo = 0
    /// save: false = apply() already saved it (or nothing changed).
    func push(save: Bool = true) {
        if save { persist() }
        guard signedIn else { return }
        // Dec 15 profile separation: the export body (every profile's states[pid] blob + the
        // activeProfile marker) is captured HERE, synchronously on the MainActor. switchProfile
        // is MainActor-isolated too and only moves the marker — content never leaves its
        // states[pid] slot — so a racing switch can't pair one profile's content with another's
        // id (Android Store.kt had that window; its switchProfile/exportState are @Synchronized
        // for the same reason). Keep the capture before any await.
        Session.pushNo += 1
        let no = Session.pushNo
        var out = state
        out["v"] = 2
        out["activeProfile"] = currentProfile   // per-profile settings guard (server 2.0.93+)
        // a profile that never chose sends the default for Play buttons / anime audio, without the "chosen" marker
        if !currentProfile.isEmpty, var sts = out["states"] as? [String: Any], var mine = sts[currentProfile] as? [String: Any] {
            mine["prefs"] = StateMerge.chosenOut(mine["prefs"] as? [String: Any] ?? [:])
            sts[currentProfile] = mine; out["states"] = sts
        }
        // dev = this install, now = this device's clock when it is sent (ms): lets the server tell a wrong
        // clock and two devices of one model apart. Extra fields only; older servers ignore them.
        let body: [String: Any] = ["email": email, "token": token, "appVer": Self.appVer, "state": out,
                                   "dev": API.deviceId]
        let sent = pstate()["prefs"] as? [String: Any] ?? [:], pid = currentProfile
        Task { @MainActor in
            for wait in [0, 5, 20, 60] {   // a save that didn't get through is tried again (a newer one replaces it)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard Session.pushNo == no else { return }
                var send = body
                send["now"] = Int(Date().timeIntervalSince1970 * 1000)   // stamped per try, not when it was queued
                if let (r, code) = try? await API.postStatus("/tvapp/state", body: send), code == 200, r["ok"] as? Bool == true {
                    prefsSaved(sent, profile: pid)
                    return
                }
            }
        }
    }

    /// Merge a remote/stashed blob into local state (union — nothing ever lost; offline
    /// changes since the last push survive) and re-derive profiles/addons from the result.
    private func apply(_ st: [String: Any]) {
        let merged = keepUnsent(StateMerge.merge(local: state, remote: st))
        // most syncs bring nothing new: leave the screen (and the saved copy) alone then
        if !state.isEmpty, NSDictionary(dictionary: merged).isEqual(to: state),
           currentProfile.isEmpty || profiles.contains(where: { $0.id == currentProfile }) { return }
        state = merged
        profiles = (state["profiles"] as? [[String: Any]] ?? []).compactMap(Profile.init)
        if !currentProfile.isEmpty, !profiles.contains(where: { $0.id == currentProfile }) {
            currentProfile = ""; profilePicked = false   // the picked profile was deleted elsewhere
        }
        // addons follow the ACCOUNT (Android Store.addons / desktop S.state.addons): an addon
        // attached on any device is just there after sign-in — no paste step. The desktop app
        // stores its copy inside the active profile's blob, so fall back to any profile's list
        // when the account level has none.
        var list = state["addons"] as? [[String: Any]] ?? []
        if list.isEmpty, let states = state["states"] as? [String: Any] {
            for (_, v) in states {
                if let a = (v as? [String: Any])?["addons"] as? [[String: Any]], !a.isEmpty { list = a; break }
            }
        }
        addons = list.compactMap {
            guard let u = $0["url"] as? String, !u.isEmpty else { return nil }
            return Addon(url: u, name: $0["name"] as? String ?? "Addon")
        }
        persist()
        // a sync may carry an accent change made on another device — re-apply for the
        // active profile (no-op visually when unchanged; themeTick only matters to RootView).
        if !currentProfile.isEmpty { applyAccentFromPrefs(force: false) }
    }

    /// The ACTIVE profile's content blob (ratings, lists, prefs live here).
    /// Dec 15 profile separation: a profile whose states[pid] entry is missing starts EMPTY —
    /// never fall back to the top-level legacy lists (historically the household union) or the
    /// whole account blob; falling back meant the next setPstate pushed everyone's content back
    /// up as this profile's own. Top-level is only the truth in profile-less legacy mode.
    func pstate() -> [String: Any] {
        guard !currentProfile.isEmpty else { return state }   // legacy profile-less mode
        let states = state["states"] as? [String: Any] ?? [:]
        return states[currentProfile] as? [String: Any] ?? [:]
    }

    /// `push: false` = local-only save (the player's 30s resume beat; the account blob
    /// rides up on its own 90s cadence instead of every save).
    func setPstate(_ ps: [String: Any], push doPush: Bool = true) {
        if currentProfile.isEmpty { state.merge(ps) { _, new in new } }
        else {
            var states = state["states"] as? [String: Any] ?? [:]
            states[currentProfile] = ps
            state["states"] = states
        }
        if doPush { push() } else { persist() }
    }

    // ---- thumbs (identical semantics to Android/web: {v: 1|-1|0, ts}) ----
    func rating(_ id: String) -> Int {
        ((pstate()["ratings"] as? [String: Any])?[id] as? [String: Any])?["v"] as? Int ?? 0
    }
    func setRating(_ id: String, _ v: Int) {
        var ps = pstate()
        var ratings = ps["ratings"] as? [String: Any] ?? [:]
        let cur = (ratings[id] as? [String: Any])?["v"] as? Int ?? 0
        ratings[id] = ["v": cur == v ? 0 : v, "ts": Int(Date().timeIntervalSince1970 * 1000)]
        ps["ratings"] = ratings
        setPstate(ps)
        MoreLike.forget()   // "Because you watched" follows a thumb at once
    }

    /// One tiny POST per beat/sit-down (Android Ck.reportServer): powers For You's
    /// completion signal, cross-device resume, and the learned credits timing.
    func reportProgress(id: String, season: Int?, episode: Int?, pos: Int, dur: Int, stop: Bool = false) {
        let k = subKey
        guard !k.isEmpty, dur > 0, pos >= 5000 else { return }
        var body: [String: Any] = ["k": k, "u": profileSeg, "i": id,
                                   "s": season.map(String.init) ?? "",
                                   "e": episode.map(String.init) ?? "",
                                   "pos": pos, "dur": dur,
                                   "d": API.deviceId]   // which device this beat is from
        if stop { body["stop"] = 1 }   // sit-down over → server frees this device's streaming slot
        Task { _ = try? await API.postJSON("/player/progress", body: body) }
    }

    /// What the last slot answer said about a "no" ("device" = signed out by the account holder).
    var beatWhy = ""
    /// Streaming-slot heartbeat (AJ Oct 16, Live TV parity): tiny GET every ~15s while the
    /// player is actually playing claims/refreshes this device's slot; stop=true frees it
    /// the instant the player closes. Returns false when another IP holds the slot — the
    /// player kicks after 3 consecutive misses (network blips return true: never kick on
    /// an error, only on an explicit "no slot" answer).
    @discardableResult
    func beat(stop: Bool = false) async -> Bool {
        let k = subKey
        guard !k.isEmpty else { return true }
        let u = profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let r = try? await API.json("/player/beat?k=\(k)&u=\(u)&d=\(API.deviceId)\(stop ? "&stop=1" : "")") else { return true }
        beatWhy = r["ckWhy"] as? String ?? ""   // "device" = this device was signed out by the account holder
        return !(r["ok"] as? Bool == false)
    }

    /// 🔴 Creator live (AJ's Twitch): is AJ streaming right now + the stream metadata. The
    /// apps show a banner on Home when live; nil = offline (hide everything).
    func creatorLive() async -> CreatorLive? {
        let k = subKey.isEmpty ? "x" : subKey
        guard let r = try? await API.json("/live/\(k)/creator.json"),
              (r["live"] as? Bool) == true else { return nil }
        return CreatorLive(
            channel: r["channel"] as? String ?? "",
            name: r["name"] as? String ?? "KruzAurora",
            platform: r["platform"] as? String ?? "Twitch",
            title: r["title"] as? String ?? "",
            game: r["game"] as? String ?? "",
            viewers: r["viewers"] as? Int ?? 0,
            thumb: r["thumb"] as? String ?? "",
            embedPath: (r["embedPath"] as? String) ?? "/live/twitchembed?c=\(r["channel"] as? String ?? "")")
    }

    /// 🛟 Report a problem (AJ Oct 17, parity with the Android/web clients): fire the user's
    /// text to the server's Problem Reports channel with who/where/version attached.
    /// Returns true on a confirmed send so the UI can confirm.
    @discardableResult
    func reportProblem(text: String, ctx: String, hash: String = "", stitle: String = "") async -> Bool {
        // hash/stitle (AJ Oct 27): long-pressing a specific stream reports THAT copy, so AJ gets
        // a one-tap ban button for it. Empty hash = the normal "report a problem" flow.
        var body: [String: Any] = ["text": text, "u": profileSeg, "key": subKey,
                                   "v": Session.appVer, "model": API.deviceModel, "ctx": ctx]
        if !hash.isEmpty { body["hash"] = hash; body["stitle"] = stitle }
        guard let r = try? await API.postJSON("/tvapp/report", body: body) else { return false }
        return (r["ok"] as? Bool) == true
    }

    /// Wipe the server's resume for a title (Android Ck.clearServer) — without it the
    /// other device re-fetches ckpos and a finished/cleared title comes right back.
    func clearServerResume(id: String) {
        let k = subKey
        guard !k.isEmpty else { return }
        let body: [String: Any] = ["k": k, "u": profileSeg, "i": id]
        Task { _ = try? await API.postJSON("/player/clear", body: body) }
    }

    /// Re-read the addon manifest (every resume / sign-out / addon change): caches the catalog
    /// list the Home lineup + Discover + shelves picker are built from, and flips the Live TV
    /// tab on/off live when a `tv` catalog appears/disappears (Android detectLiveTv).
    func detectLiveTv() async {
        var found: [AddonCatalog] = []
        for a in addons {
            if let m = try? await API.json("/manifest.json", base: a.url),
               let cats = m["catalogs"] as? [[String: Any]] {
                found += cats.compactMap(AddonCatalog.init)
            }
        }
        let sig = { (l: [AddonCatalog]) in l.map { [$0.id, $0.name] + $0.genres } }
        if sig(found) != sig(catalogs) { catalogs = found }
        // the Live TV tab exists when the attached addon carries a `tv` catalog (Android
        // detectLiveTv); a plan without Live TV sees the locked panel inside the tab
        let live = canStream && found.contains { $0.isLive }
        if liveTvOn != live { liveTvOn = live }
    }

    /// Switch the active person: per-profile content leaves memory immediately (rows,
    /// CW, prefs all re-derive from the new pstate) and Home repaints (Android switchProfile /
    /// clearProfileContent). Empty id = back to the "Who's watching?" gate.
    /// Dec 15 profile separation: this is a marker-only move on the MainActor — no content is
    /// swapped (it stays keyed under states[pid]), and push() snapshots state+marker in one
    /// synchronous MainActor hop, so switch and export are atomic (see push()).
    func switchProfile(_ id: String) {
        currentProfile = id
        UserDefaults.standard.set(id, forKey: "curProfile")
        profilePicked = !id.isEmpty
        homeStale += 1
        applyAccentFromPrefs()   // the new person's accent takes over immediately
        objectWillChange.send()
    }

    /// Android `Addons.withUser`: the addon URL's config segment is URL-encoded JSON
    /// ({"subKey":…,"userName":…}); swap THIS profile's "Name #tag" into userName so every
    /// catalog/stream/For You call attributes to the person. Falls back to the raw URL
    /// when the addon has no config segment.
    func addonBase() -> String? {
        guard let a = addons.first else { return nil }
        return Session.withUser(a.url, profileSeg)
    }

    static func withUser(_ url: String, _ user: String) -> String {
        guard !user.isEmpty, var comps = URLComponents(string: url) else { return url }
        var parts = comps.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for i in parts.indices {
            guard let dec = parts[i].removingPercentEncoding, dec.hasPrefix("{"),
                  let d = dec.data(using: .utf8),
                  var cfg = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
            cfg["userName"] = user
            guard let out = try? JSONSerialization.data(withJSONObject: cfg, options: [.withoutEscapingSlashes]),
                  let js = String(data: out, encoding: .utf8) else { continue }
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "/:{}\"")
            for j in parts.indices where j != i {   // every segment must be percent-encoded
                parts[j] = parts[j].addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? parts[j]
            }
            parts[i] = js.addingPercentEncoding(withAllowedCharacters: allowed) ?? parts[i]
            comps.percentEncodedPath = parts.joined(separator: "/")
            return comps.string ?? url
        }
        return url
    }

    // ---- customizable shelves (Android Store.enabledShelves / persistShelves) ----
    // The synced `shelves` array holds SHELF LABELS ("Netflix", "Trending Today"…) from the shared
    // Discovery.SHELF_CATALOG — the same blob the Firestick, web and desktop read, so the Home
    // line-up (and its order) is identical on every device. nil = never customised → defaults.
    func shelfLabels() -> [String] {
        let saved = (pstate()["shelves"] as? [String]) ?? []
        let valid = saved.filter { l in ShelfCatalog.all.contains { $0.label == l } }
        return valid.isEmpty && saved.isEmpty ? ShelfCatalog.defaults : valid
    }

    /// Every shelf that can go on Home (the shared catalog), as AddonCatalog rows.
    func allShelves() -> [AddonCatalog] { ShelfCatalog.all.map { AddonCatalog(shelf: $0) } }

    /// The Home shelf lineup in the person's order.
    func enabledShelves() -> [AddonCatalog] {
        let all = allShelves()
        return shelfLabels().compactMap { l in all.first { $0.name == l } }
    }

    private static var shelfPushTask: Task<Void, Never>?
    /// Save the lineup (order = user order); accepts labels or catalog ids. Debounced push so
    /// the 60s pull can't revert a half-finished reorder (Android persistShelves).
    func setShelves(_ keys: [String]) {
        let all = allShelves()
        let labels = keys.compactMap { k in all.first { $0.name == k || $0.id == k }?.name }
        var ps = pstate()
        ps["shelves"] = labels
        ps["shelvesTs"] = Int(Date().timeIntervalSince1970 * 1000)   // newest pick wins on every device
        setPstate(ps, push: false)
        Session.shelfPushTask?.cancel()
        Session.shelfPushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.push()
        }
    }

    // ---- store mandatory-update gate (Android showStoreMandatoryUpdate + Updater.newer) ----
    /// GET <serviceBase>/tvapp/store-version → {minVersion, latest, url}. Below minVersion =
    /// blocking screen with one button to the App Store listing. Rides the user-entered
    /// service base (nothing baked); a cleared gate stays cleared once the app is current.
    func checkStoreVersion() async {
        guard !API.serviceBase.isEmpty else { return }
        guard let r = try? await API.json("/tvapp/store-version?platform=ios&v=\(Self.appVer)") else { return }
        let minV = (r["minVersion"] as? String) ?? (r["minVersionIos"] as? String) ?? ""
        let cur = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        if !minV.isEmpty, StoreVersion.newer(minV, than: cur) {
            updateRequired = StoreVersion(minVersion: minV,
                                          latest: r["latest"] as? String ?? minV,
                                          url: (r["iosUrl"] as? String) ?? (r["url"] as? String) ?? "")
        } else if updateRequired != nil {
            updateRequired = nil
        }
    }
}

/// Which save is the newest (see Session.persist).
final class SaveTickets: @unchecked Sendable {
    private let lock = NSLock()
    private var newest = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; newest += 1; return newest }
    func isNewest(_ n: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return n == newest }
    func ifNewest(_ n: Int, _ go: () -> Void) { lock.lock(); defer { lock.unlock() }; if n == newest { go() } }
}

struct Profile: Identifiable {
    let id: String, name: String, avatar: String, color: String
    /// 🧒 Kids profile (Android 2.0.369 / web parity): only kid-rated titles; `pin` (optional,
    /// 4 digits) is asked when LEAVING the profile.
    let kid: Bool
    let pin: String
    /// Profile picture (Android 2.0.378 / web): an https image URL or a small
    /// `data:image/jpeg;base64,…` photo that rides inside the synced profile. Empty = none.
    let pic: String
    init?(_ o: [String: Any]) {
        guard let id = o["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        name = o["name"] as? String ?? "Profile"
        avatar = o["avatar"] as? String ?? ""
        color = o["color"] as? String ?? ""
        kid = o["kid"] as? Bool ?? false
        pin = o["pin"] as? String ?? ""
        pic = o["pic"] as? String ?? ""
    }
    /// A one-character letter/number avatar (or none) = the automatic "first letter of the name"
    /// face, which follows the name when it changes. An emoji avatar is a deliberate pick.
    static func isLetterAvatar(_ a: String) -> Bool {
        a.count <= 1 && a.allSatisfy { $0.isLetter || $0.isNumber }
    }
    static func letter(for name: String) -> String {
        String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
    }
    /// The pickable avatar background colours (Android colorChoices / desktop COLOR_CHOICES).
    static var colors: [String] { ProfileChoices.colors }
    static func tint(_ hex: String) -> Color {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return Theme.card }
        return Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255)
    }
    /// Android profileHue: the chosen colour, else one derived from the id (Java hashCode over
    /// the 6-colour palette) so an old profile looks identical on every device.
    static func hue(_ p: Profile?) -> Color {
        if let c = p?.color, !c.isEmpty { return tint(c) }
        guard let id = p?.id, !id.isEmpty else { return tint("#241F3D") }
        var h: Int32 = 0
        for u in id.utf16 { h = h &* 31 &+ Int32(u) }
        let palette = ["#7B5BF5", "#E2574C", "#4CAF7D", "#E2A54C", "#4C9DE2", "#C24CE2"]
        return tint(palette[Int(abs(Int(h))) % palette.count])
    }
    /// The face glyph: the emoji, else the name's initial (Android avatarView).
    var glyph: String { avatar.isEmpty ? String(name.prefix(1)).uppercased() : avatar }
}

/// Avatar + colour choices — the SAME sets as the Firestick / web / desktop apps.
enum ProfileChoices {
    static let avatars = ["👑", "🦁", "🦊", "🐼", "🐸", "🚀", "🌸", "🎮", "🐱", "🐶", "🐰", "🐻",
                          "🐧", "🦄", "⚽", "🍕", "🤖", "👽", "🦸", "🍿", "⭐", "🌟", "🎈", "🎸",
                          "🐯", "🐵", "🐨", "🐷", "🐮", "🐺", "🦉", "🦋", "🐢", "🐙", "🦖", "🐬", "🦈", "🐝", "🐞", "🦩", "🏀", "🏈", "⚾", "🏒", "🎾", "🏎️", "🛹", "🎯", "🎬", "🎧", "🎤", "🎨", "🎹", "🥁", "🍔", "🌮", "🍩", "🍦", "🍓", "☕", "🔥", "⚡", "🌈", "🌙", "☀️", "❄️", "🌵", "🌻", "💎", "🎃", "👻", "🤠", "🥷", "🧙", "🧜", "🧛", "🧟", "😎", "🤓", "🥳", "😈", "💀"]
    static let colors = ["#7B5BF5", "#E2574C", "#4CAF7D", "#E2A54C", "#4C9DE2", "#C24CE2", "#E24C9D", "#3FB6B0"]
}

struct Addon: Identifiable {
    var id: String { url }
    let url: String, name: String
}

struct StoreVersion {
    let minVersion: String, latest: String, url: String
    /// Numeric segment compare (Android Updater.newer): "1.2.10" > "1.2.9"; missing = 0.
    static func newer(_ a: String, than b: String) -> Bool {
        func segs(_ v: String) -> [Int] {
            v.split(whereSeparator: { !$0.isNumber && $0 != "." }).first
                .map { $0.split(separator: ".").map { Int($0) ?? 0 } } ?? []
        }
        let x = segs(a), y = segs(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}

// ---- parity extensions (settings sync, profiles CRUD, player context) ----
extension Session {
    /// subKey + userName parsed from the installed addon's config URL (Android parity:
    /// the addon path carries {"subKey":..,"userName":..} URL-encoded).
    var subKey: String {
        guard let a = addons.first,
              let comp = a.url.removingPercentEncoding,
              let m = comp.range(of: #""subKey"\s*:\s*"([^"]+)""#, options: .regularExpression)
        else { return "" }
        let s = String(comp[m])
        return s.replacingOccurrences(of: #""subKey""#, with: "")
            .replacingOccurrences(of: #"[":\s]"#, with: "", options: .regularExpression)
    }

    // Per-person prefs live in the profile state (2.0.93 semantics) — these helpers keep
    // a local mirror for instant UI and push the profile copy for cross-device sync.
    func pref<T>(_ key: String, _ def: T) -> T {
        // Play buttons: ON unless the member switched them off (the stored value alone says nothing — Anime.swift)
        if key == "playButtons", let v = playButtonsOn as? T { return v }
        let raw = (pstate()["prefs"] as? [String: Any])?[key]
        if let v = raw as? T { return v }
        // a size saved a moment ago is a Double, and asking for it as a CGFloat found nothing until the
        // app re-read it from disk: "Huge" did nothing until the player was reopened (Dec 29)
        return (raw as? NSNumber) as? T ?? def
    }
    func setPref(_ key: String, _ value: Any) {
        // the Play buttons switch was flipped: a choice from here on, on every device
        if key == "playButtons" { setPrefs([key: value, "playbtnsSet": true]); return }
        setPrefs([key: value])
    }
    /// Several settings in one save.
    func setPrefs(_ values: [String: Any]) {
        guard !values.isEmpty else { return }
        var ps = pstate()
        var prefs = ps["prefs"] as? [String: Any] ?? [:]
        for (k, v) in values { prefs[k] = v; markUnsent(k) }
        // the other apps only take a colour that is newer than their own: say when it was picked
        if values["accentColor"] != nil || values["accentName"] != nil {
            prefs["accentTs"] = Int(Date().timeIntervalSince1970 * 1000)
            markUnsent("accentTs")
        }
        ps["prefs"] = prefs
        setPstate(ps)
    }
    // A SETTING YOU JUST CHANGED STAYS CHANGED (Android rule, Dec 29): until the account has it, a sync that
    // reads the account's older copy must not flip it back. Kept per profile, and through a restart.
    private var unsentKey: String { "prefsUnsent:" + currentProfile }
    private var unsent: [String] { UserDefaults.standard.stringArray(forKey: unsentKey) ?? [] }
    private func markUnsent(_ k: String) {
        guard signedIn, !currentProfile.isEmpty else { return }
        UserDefaults.standard.set(Array(Set(unsent + [k])), forKey: unsentKey)
    }
    /// The account's copy with this device's not-yet-saved settings put back on top.
    func keepUnsent(_ merged: [String: Any]) -> [String: Any] {
        let keys = unsent
        guard !keys.isEmpty, !currentProfile.isEmpty, let mine = pstate()["prefs"] as? [String: Any],
              var states = merged["states"] as? [String: Any], var ps = states[currentProfile] as? [String: Any] else { return merged }
        var prefs = ps["prefs"] as? [String: Any] ?? [:]
        for k in keys { if let v = mine[k] { prefs[k] = v } }
        ps["prefs"] = prefs; states[currentProfile] = ps
        var out = merged; out["states"] = states
        return out
    }
    /// The account took this save: settings that haven't moved since are no longer waiting.
    func prefsSaved(_ sent: [String: Any], profile: String) {
        guard profile == currentProfile else { return }
        let now = pstate()["prefs"] as? [String: Any] ?? [:]
        let left = unsent.filter { k in !((sent[k] as? NSObject)?.isEqual(now[k]) ?? false) }
        UserDefaults.standard.set(left, forKey: unsentKey)
    }

    /// Push the active profile's accent pref into Theme and repaint the tree (Android
    /// applyAccent on profile load / switch). Blank → Royal default. `force` always repaints
    /// (profile switch / pick); otherwise the tree only rebuilds when the hue actually changed
    /// — so the 60s background pull can call this every minute without churning the UI.
    func applyAccentFromPrefs(force: Bool = true) {
        let hex = pref("accentColor", "")
        Theme.applyAccent(hex)
        if force { treeTick += 1 } else if hex != lastAccentHex { themeTick += 1 }
        lastAccentHex = hex
    }

    // ---- profiles CRUD (Android parity: max 5, tombstoned deletes) ----
    @discardableResult
    func addProfile(name: String, avatar: String, color: String = "", pic: String = "") -> String? {
        guard profiles.count < 5 else { return nil }
        let id = "p" + String(Int(Date().timeIntervalSince1970 * 1000), radix: 36)
        var profs = state["profiles"] as? [[String: Any]] ?? []
        profs.append(["id": id, "name": name, "avatar": avatar, "color": color, "pic": pic,
                      "mt": Int(Date().timeIntervalSince1970 * 1000)])
        state["profiles"] = profs
        var states = state["states"] as? [String: Any] ?? [:]
        states[id] = [:] as [String: Any]
        state["states"] = states
        profiles = profs.compactMap(Profile.init)
        push()
        return id
    }
    func renameProfile(_ id: String, name: String, avatar: String, color: String? = nil, pic: String? = nil) {
        var profs = state["profiles"] as? [[String: Any]] ?? []
        for i in profs.indices where profs[i]["id"] as? String == id {
            profs[i]["name"] = name; profs[i]["avatar"] = avatar
            if let color { profs[i]["color"] = color }
            if let pic { profs[i]["pic"] = pic }
            profs[i]["mt"] = Int(Date().timeIntervalSince1970 * 1000)
        }
        state["profiles"] = profs
        profiles = profs.compactMap(Profile.init)
        push()
    }
    // ---- 🧒 Kids profiles ----
    var activeProfile: Profile? { profiles.first { $0.id == currentProfile } }
    /// The active person is a Kids profile → the app shows the Kids page and nothing else.
    var kidMode: Bool { signedIn && (activeProfile?.kid ?? false) }
    func setKid(_ id: String, kid: Bool, pin: String) {
        var profs = state["profiles"] as? [[String: Any]] ?? []
        for i in profs.indices where profs[i]["id"] as? String == id {
            profs[i]["kid"] = kid; profs[i]["pin"] = kid ? pin : ""
            profs[i]["mt"] = Int(Date().timeIntervalSince1970 * 1000)
        }
        state["profiles"] = profs
        profiles = profs.compactMap(Profile.init)
        push()
    }
    /// The Kids profile this device is locked into (it has a PIN and was the last one in use).
    /// A profile that was deleted, un-kidded or lost its PIN elsewhere no longer locks anything.
    var kidLock: Profile? {
        let id = UserDefaults.standard.string(forKey: "kidLockPid") ?? ""
        guard !id.isEmpty, let p = profiles.first(where: { $0.id == id }), p.kid, !p.pin.isEmpty else { return nil }
        return p
    }
    func setKidLock(_ id: String) { UserDefaults.standard.set(id, forKey: "kidLockPid") }
    /// "Forgot PIN?": the account password proves it's the grown-up. nil = right password.
    func checkPassword(_ password: String) async -> String? {
        guard !password.isEmpty else { return "Type the account password" }
        guard let (r, code) = try? await API.postStatus("/tvapp/auth", body: [
            "email": email, "password": password, "mode": "signin", "appVer": Self.appVer]) else {
            return "Couldn't check that right now — try again"
        }
        guard ((r["ok"] as? Bool) ?? false) || code == 200, let t = r["token"] as? String, !t.isEmpty else {
            return code == 0 ? "Couldn't check that right now — try again" : "That's not the account password"
        }
        token = t
        UserDefaults.standard.set(t, forKey: "token")
        return nil
    }
    func deleteProfile(_ id: String) {
        var profs = state["profiles"] as? [[String: Any]] ?? []
        profs.removeAll { $0["id"] as? String == id }
        state["profiles"] = profs
        var tomb = state["profilesRemoved"] as? [String: Any] ?? [:]
        tomb[id] = Int(Date().timeIntervalSince1970 * 1000)
        state["profilesRemoved"] = tomb
        var states = state["states"] as? [String: Any] ?? [:]
        states.removeValue(forKey: id)
        state["states"] = states
        profiles = profs.compactMap(Profile.init)
        if currentProfile == id { currentProfile = "" ; UserDefaults.standard.set("", forKey: "curProfile") }
        push()
    }
    /// Settings → Addons "Add" (Android showAddons, power users / accounts that never attached a
    /// service anywhere): the pasted addon code / URL is probed as a Stremio-style manifest
    /// (`<url>/manifest.json`); nothing is added until it answers, its own name is taken, and the
    /// entry goes into the synced account state so every signed-in device gets it. Addons enter
    /// the app only as account data — from here or from the account's assignment — never from code.
    func addAddon(_ raw: String) async -> String? {
        let u = API.normalizeAddress(raw)
        guard !u.isEmpty else { return "Enter your addon code or URL" }
        guard signedIn else { return "Sign in first — addons belong to your account" }
        guard let m = try? await API.json("/manifest.json", base: u),
              (m["id"] != nil || m["catalogs"] is [[String: Any]] || m["resources"] != nil) else {
            return "Couldn't add that — check the code or URL"
        }
        if addons.contains(where: { $0.url == u }) { return "Already added" }
        let name = (m["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Addon"
        addons.append(Addon(url: u, name: name))
        state["addons"] = addons.map { ["url": $0.url, "name": $0.name] }
        push()
        await detectLiveTv()
        return nil
    }

    func removeAddon(_ url: String) {
        addons.removeAll { $0.url == url }
        state["addons"] = addons.map { ["url": $0.url, "name": $0.name] }
        liveTvOn = false
        push()
        Task { await detectLiveTv() }
    }
}

// A Continue Watching tile: the title, how far through it is (0…1) for the progress bar, the
// episode the tap resumes (cwlast), its activity stamp (cwOrder) and the +N new-episodes badge.
struct CWItem: Identifiable {
    let meta: Meta
    let progress: Double
    var resumeKey: String = ""     // "tt1:2:5" for a show, the id for a movie
    var order: Int = 0             // Android cwOrder: watch stamp, floated by a new ep's air time
    var newEps: Int = 0
    var latestAir: Int = 0
    var latestKey: Int = 0         // season*10000+episode — the dismissal unit all clients share
    var id: String { meta.id }
}

extension Session {
    /// The active profile's Continue Watching list (Android Home CW row): entries the player
    /// stamped, newest first, each with its resume % from `positions`. Fully-finished titles the
    /// player cleared won't have a live position, so they fall to 0 and can be filtered by the UI.
    func continueWatching() -> [CWItem] {
        let ps = pstate()
        let cw = ps["continue"] as? [[String: Any]] ?? []
        let positions = ps["positions"] as? [String: Any] ?? [:]
        let cwlast = ps["cwlast"] as? [String: Any] ?? [:]
        let watchedIds = Set(ps["watchedIds"] as? [String] ?? [])
        var out: [CWItem] = []
        for e in cw {
            guard let id = e["id"] as? String,
                  let meta = Meta(e, type: e["type"] as? String ?? "movie") else { continue }
            // series resume-target is the last-watched episode's posKey; movies key on the id
            let key = (cwlast[id] as? String) ?? id
            var prog = 0.0
            var stamp = StateMerge.stamp(e["ts"])
            if let s = positions[key] as? String {
                let p = s.split(separator: "|")
                if p.count >= 2, let pos = Double(p[0]), let dur = Double(p[1]), dur > 0 {
                    prog = min(1.0, pos / dur)
                }
                stamp = max(stamp, StateMerge.posStamp(s))
            }
            // a movie marked watched is done, unless they're watching it again
            if meta.type == "movie" && watchedIds.contains(id) && !replaying(id, key: id, mark: id) { continue }
            out.append(CWItem(meta: meta, progress: prog, resumeKey: key, order: stamp))
        }
        return out.sorted { $0.order > $1.order }
    }
}

extension Session {
    /// The person's own library as rec-graph seeds (IOS_CONTRACTS §1b): continue + watchlist +
    /// watched, strongest first (continue → watchlist → watched), de-duplicated.
    func librarySeeds() -> [Meta] {
        let ps = pstate()
        var out: [Meta] = []
        var seen = Set<String>()
        for k in ["continue", "watchlist", "watchedTitles"] {
            for e in ps[k] as? [[String: Any]] ?? [] {
                guard let m = Meta(e, type: e["type"] as? String ?? "movie"), !seen.contains(m.id) else { continue }
                seen.insert(m.id); out.append(m)
            }
        }
        return out
    }
    /// Every id the library already holds (recs never re-suggest these).
    func libraryIds() -> Set<String> { Set(librarySeeds().map(\.id)) }
}

// ---- library / watched / progress mutations (Android titleMenu + scoped tombstones) ----
// Every list carries an addedTs/removedTs ledger keyed wl:/wt:/cw: so the server merge keeps
// adds and removes straight across devices (Android Store scoped-tombstones, Sep 17).
extension Session {
    private func nowMs() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    func inLibrary(_ id: String) -> Bool {
        if let s = libIds { return s.contains(id) }
        let s = Set((pstate()["watchlist"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        libIds = s
        return s.contains(id)
    }
    func isWatched(_ id: String) -> Bool { watchedSet().contains(id) }
    func watchedSet() -> Set<String> {
        if let s = seenIds { return s }
        let s = Set(pstate()["watchedIds"] as? [String] ?? [])
        seenIds = s
        return s
    }

    func toggleLibrary(_ meta: Meta) {
        var ps = pstate()
        var wl = ps["watchlist"] as? [[String: Any]] ?? []
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let now = nowMs()
        if let i = wl.firstIndex(where: { $0["id"] as? String == meta.id }) {
            wl.remove(at: i); removed["wl:" + meta.id] = now; added["wl:" + meta.id] = nil
        } else {
            wl.insert(meta.dict, at: 0); added["wl:" + meta.id] = now; removed["wl:" + meta.id] = nil
        }
        ps["watchlist"] = wl; ps["addedTs"] = added; ps["removedTs"] = removed
        setPstate(ps)
    }

    func toggleWatched(_ meta: Meta) {
        var ps = pstate()
        var ids = ps["watchedIds"] as? [String] ?? []      // server merges this as a set union
        var wt = ps["watchedTitles"] as? [[String: Any]] ?? []
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let now = nowMs()
        let show = meta.type == "series"
        // Marked watched BY HAND while it was in Continue Watching: it stays in the row, wearing the eye, until Clear
        // Progress (AJ Dec 29). Really watching something to the end still takes it off. "kp:" is as new as the mark
        // itself for as long as that hand-made mark is the last word. Same rule on Android and web.
        func keep() {
            if (ps["continue"] as? [[String: Any]] ?? []).contains(where: { $0["id"] as? String == meta.id }) { added["kp:" + meta.id] = now }
        }
        // its eye was off for a new episode: this press marks it watched AGAIN, it doesn't take the mark away
        if show, ids.contains(meta.id), !eyeOn(meta.id) {
            let old = StateMerge.stamp(added["wt:" + meta.id])
            for id in ids where id.hasPrefix(meta.id + ":") && StateMerge.stamp(added["wt:" + id]) == old { added["wt:" + id] = now }
            added["wt:" + meta.id] = now; keep()
            ps["addedTs"] = added
            setPstate(ps); setEpBoost(meta.id, 0)
            Task { await markShowEpisodes(meta.id, at: now) }
            return
        }
        let wasOn = ids.contains(meta.id)
        if wasOn {
            // the episodes that came along with the show's mark carry its exact stamp; ones really
            // watched one by one have their own and stay (AJ Dec 28)
            let at = StateMerge.stamp(added["wt:" + meta.id])
            if show && at > 0 {
                let gone = Set(ids.filter { $0.hasPrefix(meta.id + ":") && StateMerge.stamp(added["wt:" + $0]) == at })
                ids.removeAll { gone.contains($0) }
                for id in gone { removed["wt:" + id] = now; added["wt:" + id] = nil }
            }
            ids.removeAll { $0 == meta.id }; wt.removeAll { $0["id"] as? String == meta.id }
            removed["wt:" + meta.id] = now; added["wt:" + meta.id] = nil
        } else {
            ids.append(meta.id)
            if !wt.contains(where: { $0["id"] as? String == meta.id }) { wt.insert(meta.dict, at: 0) }
            added["wt:" + meta.id] = now; removed["wt:" + meta.id] = nil
            keep()
        }
        ps["watchedIds"] = ids; ps["watchedTitles"] = wt
        ps["addedTs"] = added; ps["removedTs"] = removed
        setPstate(ps)
        if show && !wasOn { setEpBoost(meta.id, 0) }   // every episode out is watched now: nothing new
        if show && !wasOn { Task { await markShowEpisodes(meta.id, at: now) } }
    }

    /// "Mark as Watched" on a SHOW: every episode that's out gets the eye and loses its blur (AJ Dec 28).
    private func markShowEpisodes(_ id: String, at: Int) async {
        let m = await Catalog.fullMeta(session: self, type: "series", id: id)
        let vids = (m["videos"] as? [[String: Any]] ?? []).compactMap { Episode($0) }
        var ps = pstate()
        var ids = ps["watchedIds"] as? [String] ?? []
        guard ids.contains(id) else { return }   // taken off again meanwhile
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let have = Set(ids)
        let fresh = vids.filter { $0.season > 0 && $0.airMs > 0 && !$0.unaired && !have.contains($0.id) }.map(\.id)
        guard !fresh.isEmpty else { return }
        for e in fresh { ids.append(e); added["wt:" + e] = at; removed["wt:" + e] = nil }
        ps["watchedIds"] = ids; ps["addedTs"] = added; ps["removedTs"] = removed
        setPstate(ps)
    }

    /// Every episode out is marked and none of the last season is still to come: the show itself is
    /// watched too (same as Android and web, Dec 29).
    func finishedByMarks(_ epId: String) async {
        guard epId.hasPrefix("tt"), let id = epId.split(separator: ":").first.map(String.init), id != epId,
              !(pstate()["watchedIds"] as? [String] ?? []).contains(id) else { return }
        let m = await Catalog.fullMeta(session: self, type: "series", id: id)
        let vids = (m["videos"] as? [[String: Any]] ?? []).compactMap { Episode($0) }.filter { $0.season > 0 }
        let out = vids.filter { $0.airMs > 0 && !$0.unaired }
        var ps = pstate()
        var ids = ps["watchedIds"] as? [String] ?? []
        let have = Set(ids)
        guard let last = out.map(\.season).max(), !have.contains(id), out.allSatisfy({ have.contains($0.id) }),
              !vids.contains(where: { $0.season == last && ($0.airMs <= 0 || $0.unaired) }),
              let show = Meta(m, type: "series") else { return }
        var wt = ps["watchedTitles"] as? [[String: Any]] ?? []
        var added = ps["addedTs"] as? [String: Any] ?? [:]
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        ids.append(id)
        wt.removeAll { $0["id"] as? String == id }; wt.insert(show.dict, at: 0)
        added["wt:" + id] = nowMs(); removed["wt:" + id] = nil
        ps["watchedIds"] = ids; ps["watchedTitles"] = wt; ps["addedTs"] = added; ps["removedTs"] = removed
        setPstate(ps); setEpBoost(id, 0)
    }

    /// Clear progress = drop from Continue Watching + wipe resume positions (Android "Clear
    /// Progress" single option leaves CW) and tell the server so it can't re-hydrate.
    func clearProgress(_ meta: Meta) { clearProgress(id: meta.id) }
    func clearProgress(id: String) {
        var ps = pstate()
        var cw = ps["continue"] as? [[String: Any]] ?? []
        cw.removeAll { $0["id"] as? String == id }
        ps["continue"] = cw
        var positions = ps["positions"] as? [String: Any] ?? [:]
        let cleared = positions.keys.filter { $0 == id || $0.hasPrefix(id + ":") }
        cleared.forEach { positions[$0] = nil }
        ps["positions"] = positions
        var cwlast = ps["cwlast"] as? [String: Any] ?? [:]
        cwlast[id] = nil; ps["cwlast"] = cwlast
        var cwts = ps["cwlastts"] as? [String: Any] ?? [:]
        cwts[id] = nil; ps["cwlastts"] = cwts   // stamp follows the pointer (Nov 3)
        var removed = ps["removedTs"] as? [String: Any] ?? [:]
        let now = nowMs()
        removed["cw:" + id] = now
        cleared.forEach { removed["pos:" + $0] = now }   // or the next sync brings every spot back (Dec 29)
        ps["removedTs"] = removed
        setPstate(ps)
        clearServerResume(id: id)
    }
}

// Skip windows + resume from the addon (same endpoint the Android player uses).
struct PlayerWindows {
    var introFrom = 0, introTo = 0, recapFrom = 0, recapTo = 0, credits = 0, creditsAt = 0
    var afterCredits: [[Int]] = []
    var resumeMs = 0

    @MainActor
    static func fetch(session: Session, id: String, season: Int?, episode: Int?) async -> PlayerWindows {
        var w = PlayerWindows()
        let k = session.subKey
        guard !k.isEmpty else { return w }
        let u = session.profileSeg.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        var path = "/player/resume?k=\(k)&u=\(u)&i=\(id)&d=\(API.deviceId)"
        if let s = season, let e = episode { path += "&s=\(s)&e=\(e)" }
        guard let r = try? await API.json(path) else { return w }
        w.introFrom = r["introFrom"] as? Int ?? 0
        w.introTo = r["introTo"] as? Int ?? 0
        w.recapFrom = r["recapFrom"] as? Int ?? 0
        w.recapTo = r["recapTo"] as? Int ?? 0
        w.credits = r["credits"] as? Int ?? 0
        w.creditsAt = r["creditsAt"] as? Int ?? 0
        w.afterCredits = Self.scenes(r["afterCredits"])
        // the server keeps ONE spot per show: only a spot from THIS episode counts, and not a finished one.
        // Without this the next episode opened where the last one was left (AJ Dec 29)
        func same(_ k: String, _ want: Int?) -> Bool { (r[k].flatMap { Int("\($0)") } ?? 0) == (want ?? 0) }
        let pos = r["pos"] as? Int ?? 0, dur = r["dur"] as? Int ?? 0
        if same("s", season), same("e", episode), pos > 60_000, dur <= 0 || pos * 100 < dur * 92 { w.resumeMs = pos }
        return w
    }

    /// Chapter windows riding on a stream object (Android `windows` intent extra): either a
    /// nested `windows` dict or the same keys flat on the stream.
    init(stream s: [String: Any]) {
        let w = (s["windows"] as? [String: Any]) ?? s
        func i(_ k: String) -> Int {
            if let v = w[k] as? Int { return v }
            if let v = w[k] as? Double { return Int(v) }
            return 0
        }
        introFrom = i("introFrom"); introTo = i("introTo")
        recapFrom = i("recapFrom"); recapTo = i("recapTo")
        credits = i("credits"); creditsAt = i("creditsAt")
        afterCredits = Self.scenes(w["afterCredits"])
    }
    init() {}

    /// Scenes after the credits: the server sends [{from, to}], a stream may carry [[from, to]].
    static func scenes(_ v: Any?) -> [[Int]] {
        if let l = v as? [[Int]] { return l }
        return (v as? [[String: Any]] ?? []).compactMap { d in
            guard let f = d["from"] as? Int else { return nil }
            return [f, d["to"] as? Int ?? f]
        }
    }

    var hasWindows: Bool { introTo > 0 || recapTo > 0 || credits > 0 || !afterCredits.isEmpty }

    /// Take the stream's windows over the server's, keeping the server's resume position.
    mutating func adopt(_ o: PlayerWindows) {
        if o.introTo > 0 { introFrom = o.introFrom; introTo = o.introTo }
        if o.recapTo > 0 { recapFrom = o.recapFrom; recapTo = o.recapTo }
        if o.credits > 0 { credits = o.credits }
        if o.creditsAt > 0 { creditsAt = o.creditsAt }
        if !o.afterCredits.isEmpty { afterCredits = o.afterCredits }
    }
}
