import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import HiddifyPlugin from '../plugins/HiddifyPlugin';
import { VpnShell } from '../vpnext/VpnShell';

export default class EntryAbility extends FlutterAbility {
  configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    // The shell adds no pub package, so the generated registrant never knows about it.
    // VpnShell needs the ability context: only a UIAbility may start/stop the VPN extension.
    VpnShell.init(this.context);
    // getPlugins() is nullable in the fork's types.
    const plugins = flutterEngine.getPlugins();
    if (plugins !== null) {
      plugins.add(new HiddifyPlugin(this.context));
    }
  }
}
