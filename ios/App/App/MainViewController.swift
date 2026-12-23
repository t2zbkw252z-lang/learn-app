import Capacitor

/// Curio 主控制器：注册 QQ 音乐音源插件。
class MainViewController: CAPBridgeViewController {
    override func capacitorDidLoad() {
        bridge?.registerPluginInstance(QQSourcePlugin())
    }
}
