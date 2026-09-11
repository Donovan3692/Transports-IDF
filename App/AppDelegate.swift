//
//  AppDelegate.swift
//  Transports IDF
//
//  Created by Donovan on 07/08/2026.
//
import UIKit
import UserNotifications

extension Notification.Name {
    static let apnsTokenReceived = Notification.Name("apnsTokenReceived")
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static var apnsDeviceToken: String?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            print("🔔 Autorisation notifications : granted=\(granted)" + (error != nil ? ", error=\(error!)" : ""))

            guard granted else { return }

            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        let tokenParts = deviceToken.map { String(format: "%02.2hhx", $0) }
        let token = tokenParts.joined()
        AppDelegate.apnsDeviceToken = token
        print("🟢 Device Token APNs : \(token)")

        // 👈 Déclenche immédiatement l'enregistrement vers ton serveur dès que le token est prêt
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .apnsTokenReceived, object: token)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        print("🔴 Échec d'enregistrement aux notifications distantes : \(error)")
        AppDelegate.apnsDeviceToken = nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        return [.banner, .sound, .badge]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        await NotificationRouter.shared.handle(userInfo: userInfo)
    }
}
