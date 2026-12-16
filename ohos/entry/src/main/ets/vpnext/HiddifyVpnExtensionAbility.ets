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
import { bundleManager, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { connection } from '@kit.NetworkKit';
import { fileIo } from '@kit.CoreFileKit';

import { CoreHost, CoreSetupOptions, CoreStartOptions } from '../plugins/CoreHost';
import { CoreAlert, CoreStatus, ServiceState } from '../plugins/ServiceState';
import { TunConfig, Tunnel } from './TunConfig';
import { VPN_START_PARAMS_FILE, VpnStartParams } from './VpnShell';

const TAG = 'Hiddify/VpnExt';
const DOMAIN = 0x0000;

export default class HiddifyVpnExtensionAbility extends VpnExtensionAbility {
  private tunnel: Tunnel | null = null;
  private started: boolean = false;
  // A stop can arrive while bringUp is still awaiting; without this the core would be started
  // after the teardown that already ran, leaving a tunnel nobody is tracking.
  private destroyed: boolean = false;
  private tearDownPromise: Promise<void> | null = null;

  onCreate(want: Want): void {
    hilog.info(DOMAIN, TAG, 'onCreate');
    let raw = '';
    try {
      raw = fileIo.readTextSync(`${this.context.filesDir}/${VPN_START_PARAMS_FILE}`);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'no start parameters file: %{public}s', JSON.stringify(error));
    }
    if (raw.length === 0) {
      const parameters = want.parameters;
      raw = (parameters === undefined ? undefined : parameters['hiddify'] as string) ?? '';
    }
    if (raw.length === 0) {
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
    this.destroyed = true;
    this.tearDown().catch((error: Error) => {
      hilog.error(DOMAIN, TAG, 'teardown: %{public}s', error.message);
    });
  }

  private async bringUp(params: VpnStartParams): Promise<void> {
    ServiceState.get().setStatus(CoreStatus.Starting);

    const tunnel = new Tunnel(this.context as vpnExtension.VpnExtensionContext);
    this.tunnel = tunnel;

    // 1. The interface exists before the core, because the core is handed the fd, not the config.
    //    The proxy endpoints are excluded from the tunnel up front: the core dials them from this
    //    same process, and a dial that enters the tunnel cannot reach anything.
    const selfPackage = bundleManager
      .getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).name;
    const fd = await tunnel.create(TunConfig.fromOptions({}, this.proxyEndpointCidrs(), selfPackage));
    if (this.destroyed) {
      hilog.info(DOMAIN, TAG, 'stopped while creating the tunnel');
      await this.tearDown();
      return;
    }

    // 2. The core: sockets it opens bypass the tunnel, its log lines reach the screen.
    CoreHost.registerHost(
      (socketFd: number) => {
        // Issued synchronously for the caller: the core waits for this callback to return before
        // it connects the socket.
        tunnel.protect(socketFd).catch((error: BusinessError) => {
          hilog.error(DOMAIN, TAG, 'protect(%{public}d) failed: %{public}s', socketFd, JSON.stringify(error));
        });
      },
      (line: string) => {
        hilog.info(DOMAIN, TAG, '%{public}s', line);
      },
    );
    CoreHost.setTunFd(fd);

    // The core dials the proxy from this process; without this its sockets would leave through the
    // tunnel it just created.
    await tunnel.protectProcess();

    // Go cannot see interfaces from this process (netlink is denied), so the platform answers.
    await this.reportDefaultInterface();

    const setupError = CoreHost.setup(this.setupOptions(params));
    if (setupError.length > 0) {
      await this.failAndTearDown(CoreAlert.CreateService, setupError);
      return;
    }

    const startOptions: CoreStartOptions = {
      configPath: params.configPath,
      profileName: params.profileName,
    };
    if (this.destroyed) {
      hilog.info(DOMAIN, TAG, 'stopped before the core started');
      await this.tearDown();
      return;
    }
    const startError = CoreHost.start(startOptions);
    if (startError.length > 0) {
      await this.failAndTearDown(CoreAlert.StartService, startError);
      return;
    }

    this.started = true;
    ServiceState.get().setStatus(CoreStatus.Started);
    hilog.info(DOMAIN, TAG, 'tunnel up with profile %{public}s', params.profileName);
  }

  /**
   * The proxy servers from the config the core generated, as /32 routes excluded from the tunnel.
   * Read before the tunnel exists, because routes are fixed at creation.
   */
  private proxyEndpointCidrs(): string[] {
    const cidrs: string[] = [];
    try {
      const path = `${this.context.filesDir}/support/data/current-config.json`;
      const config = JSON.parse(fileIo.readTextSync(path)) as Record<string, Object>;
      const outbounds = config['outbounds'] as Array<Record<string, Object>>;
      if (outbounds === undefined) return cidrs;
      for (const outbound of outbounds) {
        const server = outbound['server'] as string;
        if (server === undefined || server.length === 0) continue;
        // Only literals: a hostname is resolved by the core, and its addresses are not known here.
        if (/^[0-9.]+$/.test(server)) {
          cidrs.push(`${server}/32`);
        } else if (server.indexOf(':') >= 0) {
          cidrs.push(`${server}/128`);
        }
      }
      hilog.info(DOMAIN, TAG, 'excluded %{public}d proxy endpoints from the tunnel', cidrs.length);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'no proxy endpoints to exclude: %{public}s', JSON.stringify(error));
    }
    return cidrs;
  }

  /** Hands the core the interface traffic leaves through, which only ArkTS can ask for. */
  private async reportDefaultInterface(): Promise<void> {
    try {
      const net = connection.getDefaultNetSync();
      const properties = await connection.getConnectionProperties(net);
      const name = properties.interfaceName;
      if (name === undefined || name.length === 0) {
        hilog.warn(DOMAIN, TAG, 'no default interface name');
        return;
      }
      const addresses: string[] = [];
      for (const link of properties.linkAddresses) {
        addresses.push(`${link.address.address}/${link.prefixLength}`);
      }
      CoreHost.setDefaultInterface(name, addresses.join(','));
      hilog.info(DOMAIN, TAG, 'default interface %{public}s %{public}s', name, addresses.join(','));
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'default interface lookup failed: %{public}s', JSON.stringify(error));
    }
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
    if (this.tearDownPromise !== null) {
      return this.tearDownPromise;
    }
    this.tearDownPromise = this.doTeardown();
    return this.tearDownPromise;
  }

  private async doTeardown(): Promise<void> {
    this.started = false;
    ServiceState.get().setStatus(CoreStatus.Stopping);
    try {
      CoreHost.stop();
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'core stop: %{public}s', JSON.stringify(error));
    }
    const tunnel = this.tunnel;
    this.tunnel = null;
    const destruction = tunnel === null ? Promise.resolve() : tunnel.destroy();
    // onDestroy is synchronous and the system may end the :vpn process as soon as it returns.
    // Publish Stopped before awaiting destroy() so the transition is not lost in that exit.
    ServiceState.get().setStatus(CoreStatus.Stopped);
    await destruction;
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
