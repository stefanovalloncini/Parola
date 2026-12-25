// Sets the main display to its largest mode, for GitHub's Macs, which start at 1024 × 768.
import CoreGraphics
let id = CGMainDisplayID()
let now = CGDisplayCopyDisplayMode(id)
print("now", now?.width ?? 0, now?.height ?? 0)
let modes = (CGDisplayCopyAllDisplayModes(id, nil) as? [CGDisplayMode] ?? [])
    .filter { $0.isUsableForDesktopGUI() }
for mode in modes { print("mode", mode.width, mode.height, mode.pixelWidth, mode.pixelHeight) }
if let best = modes.max(by: { $0.width * $0.height < $1.width * $1.height }) {
    var config: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&config)
    CGConfigureDisplayWithDisplayMode(config, id, best, nil)
    print("set", CGCompleteDisplayConfiguration(config, .forSession).rawValue)
}
print("after", CGDisplayBounds(id))
