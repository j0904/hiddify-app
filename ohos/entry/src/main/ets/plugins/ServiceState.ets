/**
 * Status and alert fan-out — the HarmonyOS counterpart of Android's
 * MainActivity.serviceStatus / serviceAlerts (see android/.../EventHandler.kt).
 *
 * The strings are the contract with Dart: lib/singbox/model/core_status.dart maps exactly these
 * values, so do not rename them.
 *
 * Process note: this is a singleton per process. It works as-is when the VPN extension runs in the
 * app's process (the default for an extensionAbility in the same module). If the extension is moved
 * to its own process, `publish()`/`subscribe()` must carry these payloads across with
 * @ohos.commonEventManager — see the TODO in publish().
 */

export enum CoreStatus {
  Stopped = 'Stopped',
  Starting = 'Starting',
  Started = 'Started',
  Stopping = 'Stopping',
  Waiting = 'Waiting',
  NoAvailableProxies = 'NoAvailableProxies',
  HotReloading = 'HotReloading',
}

export enum CoreAlert {
  RequestVPNPermission = 'RequestVPNPermission',
  RequestNotificationPermission = 'RequestNotificationPermission',
  EmptyConfiguration = 'EmptyConfiguration',
  StartCommandServer = 'StartCommandServer',
  CreateService = 'CreateService',
  StartService = 'StartService',
}

export interface StatusPayload {
  status: string;
}

export interface AlertPayload {
  status: string;
  alert?: string;
  message?: string;
}

export type StatusListener = (payload: StatusPayload) => void;
export type AlertListener = (payload: AlertPayload) => void;

export class ServiceState {
  private static instance: ServiceState | null = null;

  private status: CoreStatus = CoreStatus.Stopped;
  private statusListeners: StatusListener[] = [];
  private alertListeners: AlertListener[] = [];

  static get(): ServiceState {
    if (ServiceState.instance === null) {
      ServiceState.instance = new ServiceState();
    }
    return ServiceState.instance;
  }

  /** The status as last set here; the UI's own copy is the gRPC port plus these events. */
  current(): CoreStatus {
    return this.status;
  }

  addStatusListener(listener: StatusListener): void {
    this.statusListeners.push(listener);
  }

  removeStatusListener(listener: StatusListener): void {
    this.statusListeners = this.statusListeners.filter((it: StatusListener) => it !== listener);
  }

  addAlertListener(listener: AlertListener): void {
    this.alertListeners.push(listener);
  }

  removeAlertListener(listener: AlertListener): void {
    this.alertListeners = this.alertListeners.filter((it: AlertListener) => it !== listener);
  }

  setStatus(status: CoreStatus): void {
    this.status = status;
    const payload: StatusPayload = { status: String(status) };
    this.statusListeners.forEach((listener: StatusListener) => {
      listener(payload);
    });
    // TODO(ohos): if the extension ends up in its own process, publish the payload with
    // commonEventManager.publish('ai.bigt.vpn.status', { parameters: payload }) and mirror it into
    // the UI process' listeners in subscribe().
  }

  alert(alert: CoreAlert, message: string): void {
    this.setStatus(CoreStatus.Stopped);
    const payload: AlertPayload = {
      status: String(CoreStatus.Stopped),
      alert: String(alert),
      message: message,
    };
    this.alertListeners.forEach((listener: AlertListener) => {
      listener(payload);
    });
  }
}
