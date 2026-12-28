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
    // The key is injected into Info.plist from ios/Flutter/GoogleMaps.xcconfig.
    // Passing an empty key to GMSServices.provideAPIKey throws an exception and
    // crashes the app at launch, so only call it with a real key.
    let mapsKey = (Bundle.main.object(forInfoDictionaryKey: "GOOGLE_MAPS_API_KEY_IOS") as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let isPlaceholder = mapsKey.isEmpty
      || mapsKey.hasPrefix("$(")
      || mapsKey == "YOUR_IOS_MAPS_KEY_HERE"
    if isPlaceholder {
      NSLog("[LeisureRyde] GOOGLE_MAPS_API_KEY_IOS is missing or invalid. Set it in ios/Flutter/GoogleMaps.xcconfig; maps will not load.")
    } else {
      GMSServices.provideAPIKey(mapsKey)
    }
    UNUserNotificationCenter.current().delegate = self
    // Registering plugins also lets firebase_core configure the default
    // Firebase app from GoogleService-Info.plist.
    GeneratedPluginRegistrant.register(with: self)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
