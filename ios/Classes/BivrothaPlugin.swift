import Flutter

/// No native code: this plugin exists so the iOS build bundles the SDK's privacy manifest.
public class BivrothaPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {}
}
