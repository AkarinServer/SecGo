import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    let defaultSize = NSSize(width: 1160, height: 760)
    self.minSize = NSSize(width: 820, height: 580)
    self.setContentSize(defaultSize)
    self.center()
    self.title = "SecGo Manager"

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
