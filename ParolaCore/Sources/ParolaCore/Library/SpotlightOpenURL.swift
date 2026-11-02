import CoreSpotlight
import Foundation

public enum SpotlightOpenURL {
    /// The entry a tapped Spotlight result stands for, or nil for any other activity.
    public static func entryID(from userActivity: NSUserActivity) -> String? {
        guard userActivity.activityType == CSSearchableItemActionType else { return nil }
        return userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String
    }

    /// The `parola://open` link for a tapped Spotlight result, or nil for any other activity.
    public static func url(from userActivity: NSUserActivity) -> URL? {
        guard let entryID = entryID(from: userActivity) else { return nil }
        var components = URLComponents()
        components.scheme = "parola"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "entry", value: entryID)]
        return components.url
    }
}
