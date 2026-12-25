import CTunnelsGTK
import Foundation
import TunnelsCore
enum SettingsTab { case general, about }
final class HostsPage: Pane {}
final class SessionPage: Pane {}
final class SnippetsPage: Pane {}
final class SettingsPane: Pane {}
enum Finder { static func open() {} }
enum Askpass { static func answer(account: String, prompt: String) {} }
final class Sessions { static let shared = Sessions(); struct Row { var id: UUID, title: String, sub: String, tone: String, mark: String? }
  struct V { var id: UUID }; var views: [V] = []; var onChange: [() -> Void] = []; var count = 0, running = 0
  func has(_ i: UUID) -> Bool { false }; func row(_ v: V) -> Row { fatalError() }; func menu(_ i: UUID) -> [MenuItem] { [] }
  func endAll() {}; func open(tunnel: Tunnel) {}; func reveal(_ i: UUID) {} }
