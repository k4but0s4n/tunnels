import AppKit
import ApplicationServices
// press NAME: presses the control of Tunnels whose title, description or text starts with NAME
let app = NSWorkspace.shared.runningApplications.first { $0.executableURL?.lastPathComponent == "Tunnels" }!
if CommandLine.arguments[1] == "--menu" { }
let root = AXUIElementCreateApplication(app.processIdentifier), want = CommandLine.arguments[1]
func get(_ e: AXUIElement, _ a: String) -> AnyObject? { var v: AnyObject?; AXUIElementCopyAttributeValue(e, a as CFString, &v); return v }
func text(_ e: AXUIElement) -> [String] { [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { get(e, $0) as? String } }
var seen = 0
func deep(_ e: AXUIElement) -> [String] { text(e) + ((get(e, kAXChildrenAttribute) as? [AXUIElement]) ?? []).flatMap(deep) }
func find(_ e: AXUIElement) -> AXUIElement? {
  seen += 1; if seen > 6000 { return nil }
  let role = get(e, kAXRoleAttribute) as? String ?? ""
  if ["AXButton", "AXMenuItem", "AXCheckBox"].contains(role), deep(e).contains(where: { $0.hasPrefix(want) }) { return e }
  for c in (get(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { if let f = find(c) { return f } }
  return nil
}
app.activate()
print("trusted", AXIsProcessTrusted())
var hit: AXUIElement?
for w in (get(root, kAXWindowsAttribute) as? [AXUIElement]) ?? [] { if let f = find(w) { hit = f; break } }
if hit == nil, let m = get(root, kAXMenuBarAttribute) { hit = find(m as! AXUIElement) }
guard let hit else { print("NOT FOUND", want, seen); exit(1) }
print(want, AXUIElementPerformAction(hit, kAXPressAction as CFString).rawValue)
