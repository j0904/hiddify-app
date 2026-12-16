import { BusinessError } from '@kit.BasicServicesKit';
import { updateManager } from '@kit.AppGalleryKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import HiddifyPlugin from '../plugins/HiddifyPlugin';
import { VpnShell } from '../vpnext/VpnShell';

const DOMAIN = 0x0000;
const TAG = 'Hiddify';

export default class EntryAbility extends FlutterAbility {
  private updateChecked = false;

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

  onForeground(): void {
    super.onForeground();
    if (this.updateChecked) return;
    this.updateChecked = true;
    updateManager.checkAppUpdate(this.context).then((result) => {
      if (result.updateAvailable === updateManager.UpdateAvailableCode.LATER_VERSION_EXIST) {
        return updateManager.showUpdateDialog(this.context);
      }
      return undefined;
    }).catch((error: BusinessError) => {
      hilog.info(DOMAIN, TAG, 'AppGallery update check unavailable: %{public}s', error.message);
    });
  }
}
