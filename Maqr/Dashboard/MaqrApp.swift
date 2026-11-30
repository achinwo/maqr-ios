//
//  MaqrApp.swift
//  Maqr
//
//  The maQR app: the /my dashboard, drawn natively over MaqrDashboard.
//

import GuestExperience
import MaqrDashboard
import SwiftData
import SwiftUI
import UserNotifications

@main
struct MaqrApp: App {
    @UIApplicationDelegateAdaptor(AppPushDelegate.self) private var push
    @State private var model: AppModel

    init() {
        UIFont.installAppTypeface()
        #if DEBUG
        let isDebug = true
        #else
        let isDebug = false
        #endif

        let env = Bundle.main.url(forResource: "env", withExtension: "json").flatMap { try? Data(contentsOf: $0) }
        var site = ServerEnvironment.site(envJSON: env, isDebug: isDebug)
        #if DEBUG
        // `-maqrServer https://127.0.0.1:18080` points a debug build at a
        // local server without touching env.json.
        if let override = UserDefaults.standard.string(forKey: "maqrServer"), let url = URL(string: override) {
            site = url
        }
        #endif
        let host = site.host ?? ""
        let urlSession = LocalServerTrust.isLocal(host)
            ? URLSession(configuration: .default, delegate: LocalServerTrust(host: host), delegateQueue: nil)
            : URLSession.shared

        let device = DeviceIdentity(
            uuid: DeviceIdentity.persistentUUID(),
            name: UIDevice.current.name,
            model: UIDevice.current.model)
        let client = MaqrClient(site: site, device: device, urlSession: urlSession)
        // Catalogue typefaces, for the guest pages and the designer.
        GuestFonts.install(client: client)

        // A store that cannot be opened (a failed migration, a full disk)
        // costs the offline copy, not the app: it runs from memory instead.
        let container = (try? DashboardSchema.container()) ?? (try! DashboardSchema.container(inMemory: true))

        let dashboard = Dashboard(client: client, container: container)
        // Publishing is bought through the App Store (Purchasing.swift).
        let purchases = StoreKitPurchases(client: client,
                                          isSignedIn: { @MainActor in dashboard.session.isSignedIn },
                                          offerCodeExperience: { @MainActor in dashboard.offerCodeExperience },
                                          offerCodeRedeemed: { @MainActor redemption in dashboard.offerCodeRedeemed(redemption) })
        dashboard.purchasing = purchases
        self.purchases = purchases

        _model = State(initialValue: AppModel(dashboard: dashboard))
    }

    private let purchases: StoreKitPurchases

    var body: some Scene {
        WindowGroup {
            DashboardRoot(model: model)
                .task {
                    // Push: support replies (lib/push.ts on the server). The
                    // delegate holds a tap that launched the app until now.
                    push.attach(client: model.dashboard.client) { [model] url in model.open(url) }
                    await adoptLegacySession()
                    // Purchases interrupted last time, or approved since.
                    purchases.startListening()
                    #if DEBUG
                    // `-maqrToken <session token>` signs in as that session.
                    if let token = UserDefaults.standard.string(forKey: "maqrToken") {
                        await model.dashboard.session.adoptToken(token)
                    }
                    // `-maqrOpen https://maqr.co/my/…` as a launch argument opens
                    // that screen, for checking one without tapping to it.
                    if let link = UserDefaults.standard.string(forKey: "maqrOpen"), let url = URL(string: link) {
                        model.open(url)
                    }
                    // `-maqrDesigner wedding` opens the designer on that
                    // template, `-maqrDesigner remix:demo-ada-theo` on a copy
                    // of that experience — signed in or not, both are public.
                    // `-maqrDesignerStep 7` then opens it on that step.
                    if let seed = UserDefaults.standard.string(forKey: "maqrDesigner") {
                        model.designer = seed.hasPrefix("remix:")
                            ? .remix(uuid: String(seed.dropFirst("remix:".count)))
                            : .template(code: seed)
                    }
                    #endif
                }
        }
    }

    /// The previous version of the app kept its session token in user
    /// defaults. Signing in with it once means an update does not sign
    /// anybody out.
    private func adoptLegacySession() async {
        let key = "active-session-id"
        guard let token = UserDefaults.standard.string(forKey: key), !token.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: key)
        if await model.dashboard.session.adoptToken(token) {
            model.tab = .home
        }
    }
}

/// Remote notifications for the app — today, "maQR Support replied".
///
/// Permission is asked for only after somebody sends a support request
/// (``SupportNotifications/requestAfterSending()``); once granted, every launch
/// re-registers so the server always holds a current token (`POST /api/apn`).
/// A tapped notification carries the thread's URL in `url`, opened through
/// ``AppModel/open(_:)`` like any other link.
final class AppPushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var client: MaqrClient?
    private var open: ((URL) -> Void)?
    private var pending: URL?
    private var token: String?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            if status == .authorized || status == .provisional { application.registerForRemoteNotifications() }
        }
        return true
    }

    func attach(client: MaqrClient, open: @escaping (URL) -> Void) {
        self.client = client
        self.open = open
        if let token { upload(token) }
        if let pending {
            self.pending = nil
            open(pending)
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        self.token = token
        upload(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        print("[AppPushDelegate] push registration failed: \(error)")
    }

    private func upload(_ token: String) {
        guard let client else { return }
        Task {
            do { try await client.registerPushToken(token) } catch { print("[AppPushDelegate] could not register push token: \(error)") }
        }
    }

    /// Shown as a banner even while the app is open — unless that thread is on screen, the polling will show it anyway.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let link = response.notification.request.content.userInfo["url"] as? String, let url = URL(string: link) else { return }
        await MainActor.run {
            if let open { open(url) } else { pending = url }
        }
    }
}
