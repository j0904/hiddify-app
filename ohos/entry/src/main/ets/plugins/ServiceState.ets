import { commonEventManager } from '@kit.BasicServicesKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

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

const TAG = 'Hiddify/ServiceState';
const DOMAIN = 0x0000;

/**
 * The VPN extension runs in its own process (module.json5 gives it one), so the singleton below
 * only reaches listeners inside that process. Status has to cross to the UI, which owns the event
 * channels: a common event carries it, same bundle, both processes.
 */
const STATUS_EVENT = 'ai.bigt.hiddify.status';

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

  private static subscribed = false;

  /** Forwards this process' status payloads to the other one. */
  private static publish(payload: Object): void {
    try {
      commonEventManager.publish(STATUS_EVENT, { parameters: { payload: JSON.stringify(payload) } },
        (error: BusinessError) => {
          if (error) {
            hilog.warn(DOMAIN, TAG, 'publish failed: %{public}s', JSON.stringify(error));
          }
        });
    } catch (error) {
      hilog.warn(DOMAIN, TAG, 'publish threw: %{public}s', JSON.stringify(error));
    }
  }

  /** Listens for the other process' payloads; call once from the UI plugin. */
  static subscribeRemote(): void {
    if (ServiceState.subscribed) {
      return;
    }
    ServiceState.subscribed = true;
    const info: commonEventManager.CommonEventSubscribeInfo = { events: [STATUS_EVENT] };
    commonEventManager.createSubscriber(info)
      .then((subscriber: commonEventManager.CommonEventSubscriber) => {
        commonEventManager.subscribe(subscriber, (error: BusinessError, data: commonEventManager.CommonEventData) => {
          if (error) {
            return;
          }
          const parameters = data.parameters;
          if (parameters === undefined) {
            return;
          }
          const raw = parameters['payload'] as string;
          if (raw === undefined || raw.length === 0) {
            return;
          }
          const payload = JSON.parse(raw) as StatusPayload;
          ServiceState.get().dispatchRemote(payload);
        });
      })
      .catch((error: BusinessError) => {
        hilog.warn(DOMAIN, TAG, 'subscribe failed: %{public}s', JSON.stringify(error));
      });
  }

  /** A payload that arrived from the other process: hand it to the local listeners only. */
  dispatchRemote(payload: StatusPayload): void {
    this.status = payload.status as CoreStatus;
    this.statusListeners.forEach((listener: StatusListener) => {
      listener(payload);
    });
  }

  setStatus(status: CoreStatus): void {
    this.status = status;
    const payload: StatusPayload = { status: String(status) };
    this.statusListeners.forEach((listener: StatusListener) => {
      listener(payload);
    });
    ServiceState.publish(payload);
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
    ServiceState.publish(payload);
  }
}
