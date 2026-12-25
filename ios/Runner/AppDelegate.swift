import Flutter
import UIKit
import GoogleMaps
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let mapsKey = Bundle.main.object(forInfoDictionaryKey: "GOOGLE_MAPS_API_KEY_IOS") as? String ?? ""
    // Guard against missing/unsubstituted keys in release/TestFlight builds.
    // An invalid key here can crash on launch; skip init so the app can still start.
    let isValidKey = !mapsKey.isEmpty && !mapsKey.contains("$(")
    if isValidKey {
      GMSServices.provideAPIKey(mapsKey)
    } else {
      NSLog("GOOGLE_MAPS_API_KEY_IOS is missing or invalid; skipping Google Maps SDK init.")
    }
    UNUserNotificationCenter.current().delegate = self
    GeneratedPluginRegistrant.register(with: self)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
