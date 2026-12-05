import Foundation
#if canImport(UIKit)
  import UIKit
#endif

/// Presents the system share sheet for the export zip. Returns true only when the adult
/// completed an activity, such as AirDrop or Save to Files.
@MainActor
enum ShareSheet {
  static func present(_ url: URL) async -> Bool {
    #if canImport(UIKit)
      guard
        let window = UIApplication.shared.connectedScenes
          .compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first(where: \.isKeyWindow),
        var top = window.rootViewController
      else { return false }
      while let presented = top.presentedViewController { top = presented }
      return await withCheckedContinuation { continuation in
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, _ in continuation.resume(returning: completed) }
        sheet.popoverPresentationController?.sourceView = window
        sheet.popoverPresentationController?.sourceRect = CGRect(x: window.bounds.midX, y: window.bounds.maxY - 80, width: 1, height: 1)
        top.present(sheet, animated: true)
      }
    #else
      return false
    #endif
  }
}
