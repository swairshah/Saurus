import Foundation

struct Choice: Identifiable {
  var id: String
  var title: String
  var detail = ""
  var icon = "terminal"
  var keywords = ""
  var shortcut = ""
  var subtitle = ""
  var run: () -> Void
}
