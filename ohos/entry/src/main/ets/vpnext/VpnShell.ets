/**
 * Starts and stops the VPN extension — the HarmonyOS counterpart of the Android
 * `BoxService.start/stop` + `VpnService.prepare` pair (MainActivity.startService0 / BoxService.kt).
 *
 * Everything the extension needs travels in the want: it is a different ability, it has no access
 * to the Dart side's arguments, and its onCreate may come much later (after the system's trust
 * dialog on first use).
 */

import { common, Want } from '@kit.AbilityKit';
import { vpnExtension } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { fileIo } from '@kit.CoreFileKit';

const TAG = 'Hiddify/VpnShell';
const DOMAIN = 0x0000;

/** Must match extensionAbilities[].name in module.json5 (docs/ohos/MODULE.md). */
export const VPN_EXTENSION_ABILITY = 'HiddifyVpnExtAbility';

/**
 * The start parameters travel through a file, not through want.parameters: the extension is a
 * different process, and what reaches it that way is not guaranteed to keep the map intact (it
 * arrived empty on HarmonyOS 7). The file lives in the app's own files dir, which both processes
 * share.
 */
export const VPN_START_PARAMS_FILE = 'vpn-start.json';

export interface VpnStartParams {
  baseDir: string;
  workingDir: string;
  tempDir: string;
  /** The profile the UI selected (Settings.activeConfigPath on Android). */
  configPath: string;
  /** For the notification and for the core's own log line. */
  profileName: string;
  /** 17079, as on mobile: the extension's core, next to the UI's 17078. */
  grpcPort: number;
  /** 2 = mTLS, 4 = insecure — same values the Android service passes to Mobile.setup. */
  mode: number;
  debug: boolean;
}

export class VpnShell {
  private static context: common.UIAbilityContext | null = null;

  /** Called once from the plugin, which is attached to the FlutterAbility's context. */
  static init(context: common.UIAbilityContext): void {
    VpnShell.context = context;
  }

  static async start(params: VpnStartParams): Promise<void> {
    const context = VpnShell.context;
    if (context === null) {
      throw new Error('VpnShell.init was not called');
    }
    const want: Want = {
      deviceId: '',
      bundleName: context.abilityInfo.bundleName,
      abilityName: VPN_EXTENSION_ABILITY,
      parameters: {
        hiddify: JSON.stringify(params),
      },
    };
    const file = fileIo.openSync(`${context.filesDir}/${VPN_START_PARAMS_FILE}`,
      fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(file.fd, JSON.stringify(params));
    } finally {
      fileIo.closeSync(file);
    }
    // The system shows its trust dialog here the first time. The promise settles when the
    // extension is started, not when the tunnel is up: status arrives through ServiceState.
    await vpnExtension.startVpnExtensionAbility(want);
    hilog.info(DOMAIN, TAG, 'extension start requested');
  }

  static async stop(): Promise<void> {
    const context = VpnShell.context;
    if (context === null) {
      throw new Error('VpnShell.init was not called');
    }
    const want: Want = {
      deviceId: '',
      bundleName: context.abilityInfo.bundleName,
      abilityName: VPN_EXTENSION_ABILITY,
    };
    // Only the app that started an extension may stop it, and the user must have trusted it.
    // The promise is not guaranteed to settle (the extension may already be gone), and the Dart
    // side waits on this call with no timeout, which left the UI on "Disconnecting…" forever.
    await Promise.race<void>([
      vpnExtension.stopVpnExtensionAbility(want),
      new Promise<void>((resolve: () => void) => {
        setTimeout(() => {
          hilog.warn(DOMAIN, TAG, 'stop did not settle in 5 s; treating the extension as gone');
          resolve();
        }, 5000);
      }),
    ]);
    hilog.info(DOMAIN, TAG, 'extension stop requested');
  }

  /** True when the failure is the "another VPN is already running" case; the UI says so plainly. */
  static isBusy(error: BusinessError): boolean {
    // 2200001 = service already active / invalid state; keep the check narrow rather than
    // swallowing every failure as "busy".
    return error.code === 2200001;
  }
}
