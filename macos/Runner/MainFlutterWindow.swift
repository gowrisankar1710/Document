import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    // Open filling the screen (without covering the menu bar and Dock),
    // instead of the small size in MainMenu.xib.
    let screen = NSScreen.main ?? self.screen
    let windowFrame = screen?.visibleFrame ?? self.frame
    self.setFrame(windowFrame, display: true)
    self.minSize = NSSize(width: 720, height: 560)

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
