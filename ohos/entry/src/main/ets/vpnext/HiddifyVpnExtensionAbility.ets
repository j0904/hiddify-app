/**
 * The VPN extension: the process that owns the tunnel.
 *
 * Android counterpart: bg/BoxService.kt + bg/VPNService.kt, fused into one ability because
 * HarmonyOS gives the TUN and the VPN lifecycle to the extension that created them.
 *
 * Flow (docs/ohos/PORT.md §6, docs/ohos/HDC.md §6):
 *   UI  --startVpnExtensionAbility(want: {hiddify: <params>})-->  onCreate
 *   onCreate: VpnConfig -> vpnConnection.create() -> fd -> core gets the fd -> core starts
 *   onDestroy: core stops -> vpnConnection.destroy()
 *
 * Two things must not drift:
 *  - the extension dies with the process that started it, so the tunnel is not "always on";
 *  - only one VPN may exist at a time, so a foreign VPN connected makes start fail (VpnShell.isBusy).
 */

import { VpnExtensionAbility } from '@kit.NetworkKit';
import { vpnExtension } from '@kit.NetworkKit';
import { Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

import { CoreHost, CoreSetupOptions, CoreStartOptions } from '../plugins/CoreHost';
import { CoreAlert, CoreStatus, ServiceState } from '../plugins/ServiceState';
import { TunConfig, Tunnel } from './TunConfig';
import { VpnStartParams } from './VpnShell';

const TAG = 'Hiddify/VpnExt';
const DOMAIN = 0x0000;

export default class HiddifyVpnExtensionAbility extends VpnExtensionAbility {
  private tunnel: Tunnel | null = null;
  private started: boolean = false;

  onCreate(want: Want): void {
    hilog.info(DOMAIN, TAG, 'onCreate');
    const parameters = want.parameters;
    const raw = parameters === undefined ? undefined : parameters['hiddify'] as string;
    if (raw === undefined || raw.length === 0) {
      this.fail(CoreAlert.StartService, 'the extension was started without its parameters');
      return;
    }
    const params = JSON.parse(raw) as VpnStartParams;
    this.bringUp(params).catch((error: Error) => {
      this.fail(CoreAlert.StartService, error.message);
    });
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, 'onDestroy');
    this.tearDown().catch((error: Error) => {
      hilog.error(DOMAIN, TAG, 'teardown: %{public}s', error.message);
    });
  }

  private async bringUp(params: VpnStartParams): Promise<void> {
    ServiceState.get().setStatus(CoreStatus.Starting);

    const tunnel = new Tunnel(this.context as vpnExtension.VpnExtensionContext);
    this.tunnel = tunnel;

    // 1. The interface exists before the core, because the core is handed the fd, not the config.
    const fd = await tunnel.create(TunConfig.defaults());

    // 2. The core: sockets it opens bypass the tunnel, its log lines reach the screen.
    CoreHost.registerHost(
      (socketFd: number) => {
        tunnel.protect(socketFd).catch((error: BusinessError) => {
          hilog.warn(DOMAIN, TAG, 'protect(%{public}d): %{public}s', socketFd, JSON.stringify(error));
        });
      },
      (line: string) => {
        hilog.info(DOMAIN, TAG, '%{public}s', line);
      },
    );
    CoreHost.setTunFd(fd);

    const setupError = CoreHost.setup(this.setupOptions(params));
    if (setupError.length > 0) {
      await this.failAndTearDown(CoreAlert.CreateService, setupError);
      return;
    }

    const startOptions: CoreStartOptions = {
      configPath: params.configPath,
      profileName: params.profileName,
    };
    const startError = CoreHost.start(startOptions);
    if (startError.length > 0) {
      await this.failAndTearDown(CoreAlert.StartService, startError);
      return;
    }

    this.started = true;
    ServiceState.get().setStatus(CoreStatus.Started);
    hilog.info(DOMAIN, TAG, 'tunnel up with profile %{public}s', params.profileName);
  }

  private setupOptions(params: VpnStartParams): CoreSetupOptions {
    return {
      baseDir: params.baseDir,
      workingDir: params.workingDir,
      tempDir: params.tempDir,
      grpcPort: params.grpcPort,
      // 2 when the UI picked mTLS, 4 otherwise — the same pair Mobile.close expects.
      mode: params.mode,
      debug: params.debug,
    };
  }

  private async tearDown(): Promise<void> {
    this.started = false;
    ServiceState.get().setStatus(CoreStatus.Stopping);
    try {
      CoreHost.stop();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'core stop: %{public}s', JSON.stringify(error));
    }
    const tunnel = this.tunnel;
    this.tunnel = null;
    if (tunnel !== null) {
      await tunnel.destroy();
    }
    ServiceState.get().setStatus(CoreStatus.Stopped);
  }

  private fail(alert: CoreAlert, message: string): void {
    hilog.error(DOMAIN, TAG, '%{public}s: %{public}s', String(alert), message);
    ServiceState.get().alert(alert, message);
  }

  private async failAndTearDown(alert: CoreAlert, message: string): Promise<void> {
    this.fail(alert, message);
    await this.tearDown();
  }
}
