import DequeModule
import SwiftyJSON
import UserNotifications

/// A notification service extension with a pod of its Podfile target and a package of the app's project.
class NotificationService: UNNotificationServiceExtension {
  override func didReceive(
    _ request: UNNotificationRequest,
    withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
  ) {
    let words = Deque([request.content.title, request.content.body])
    NSLog("ios_mixed: notification %@", JSON(Array(words)).description)
    contentHandler(request.content)
  }
}
