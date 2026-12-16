/**
 * The Flutter <-> ArkTS shell: exactly the channels Android registers in MainActivity.kt
 * (MethodHandler.kt + EventHandler.kt), with the same names, the same arguments and the same
 * payload shapes, so lib/hiddifycore/core_interface/core_interface_mobile.dart works unchanged.
 *
 *   MethodChannel  "com.hiddify.app/method"        setup | start | stop | reset |
 *                                                  get_grpc_server_public_key
 *   EventChannel   "com.hiddify.app/service.status" { "status": "Started" | … }   (JSON codec)
 *   EventChannel   "com.hiddify.app/service.alerts" { "status", "alert", "message" } (JSON codec)
 *
 * The event codec must be JSON, not the default: Dart constructs both channels with
 * JSONMethodCodec() and the payloads would not decode otherwise.
 */

import {
  Any,
  EventChannel,
  EventSink,
  FlutterPlugin,
  FlutterPluginBinding,
  JSONMethodCodec,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { util } from '@kit.ArkTS';

import { CoreHost, CoreSetupOptions } from './CoreHost';
import { AlertPayload, CoreAlert, CoreStatus, ServiceState, StatusPayload } from './ServiceState';
import { VpnShell, VpnStartParams } from '../vpnext/VpnShell';
import { PlatformShims } from './PlatformShims';
import { common } from '@kit.AbilityKit';

const TAG = 'Hiddify/Plugin';
const DOMAIN = 0x0000;
const CHANNEL = 'com.hiddify.app/method';
const SERVICE_STATUS = 'com.hiddify.app/service.status';
const SERVICE_ALERTS = 'com.hiddify.app/service.alerts';

/** Paths and ports from the last `setup`, needed again when `start` builds the extension's want. */
interface ShellConfig {
  baseDir: string;
  workingDir: string;
  tempDir: string;
  mode: number;
  debug: boolean;
}

export default class HiddifyPlugin implements FlutterPlugin, MethodCallHandler {
  private context: common.UIAbilityContext | null;

  constructor(context?: common.UIAbilityContext) {
    this.context = context ?? null;
  }

  private channel: MethodChannel | null = null;
  private statusChannel: EventChannel | null = null;
  private alertsChannel: EventChannel | null = null;

  private shell: ShellConfig = { baseDir: '', workingDir: '', tempDir: '', mode: 4, debug: false };
  private statusSink: EventSink | null = null;
  private alertsSink: EventSink | null = null;
  private statusListener: ((payload: StatusPayload) => void) | null = null;
  private alertListener: ((payload: AlertPayload) => void) | null = null;

  getUniqueClassName(): string {
    return 'HiddifyPlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL);
    this.channel.setMethodCallHandler(this);

    this.statusChannel = new EventChannel(binding.getBinaryMessenger(), SERVICE_STATUS, JSONMethodCodec.INSTANCE);
    this.alertsChannel = new EventChannel(binding.getBinaryMessenger(), SERVICE_ALERTS, JSONMethodCodec.INSTANCE);

    this.statusChannel.setStreamHandler({
      onListen: (args: Any, sink: EventSink) => {
        this.statusSink = sink;
        // A new listener is told the current status at once, as Android's LiveData does: the start
        // path waits for the first payload and would otherwise sit through a timeout.
        const current: StatusPayload = { status: String(ServiceState.get().current()) };
        sink.success(current);
      },
      onCancel: (args: Any) => {
        this.statusSink = null;
      },
    });

    this.alertsChannel.setStreamHandler({
      onListen: (args: Any, sink: EventSink) => {
        this.alertsSink = sink;
      },
      onCancel: (args: Any) => {
        this.alertsSink = null;
      },
    });

    this.statusListener = (payload: StatusPayload) => {
      this.statusSink?.success(payload);
    };
    this.alertListener = (payload: AlertPayload) => {
      this.alertsSink?.success(payload);
    };
    ServiceState.subscribeRemote();
    ServiceState.get().addStatusListener(this.statusListener);
    ServiceState.get().addAlertListener(this.alertListener);

    // The startup plugins (paths, package info, preferences) have no HarmonyOS implementation in
    // the upstream packages; these shims answer their channels so bootstrap can finish.
    if (this.context !== null) {
      PlatformShims.attach(this.context, binding.getBinaryMessenger());
    }
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    if (this.statusListener !== null) {
      ServiceState.get().removeStatusListener(this.statusListener);
      this.statusListener = null;
    }
    if (this.alertListener !== null) {
      ServiceState.get().removeAlertListener(this.alertListener);
      this.alertListener = null;
    }
    // setStreamHandler takes a StreamHandler (not null), so the channels are simply dropped with
    // the engine: the sinks above are already cleared.
    this.statusChannel = null;
    this.alertsChannel = null;
    this.channel?.setMethodCallHandler(null);
    this.channel = null;
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    switch (call.method) {
      case 'setup':
        this.onSetup(call, result);
        break;
      case 'start':
        this.onStart(call, result);
        break;
      case 'stop':
        this.onStop(result);
        break;
      case 'reset':
        // Nothing to clear on HarmonyOS: the tunnel belongs to the extension, which is stopped.
        this.onStop(result);
        break;
      case 'get_grpc_server_public_key':
        this.onServerPublicKey(result);
        break;
      default:
        result.notImplemented();
        break;
    }
  }

  /** Starts the UI-side core (17078). Same arguments Handler.setup reads on Android. */
  private onSetup(call: MethodCall, result: MethodResult): void {
    const options: CoreSetupOptions = {
      baseDir: call.argument('baseDir') as string,
      workingDir: call.argument('workingDir') as string,
      tempDir: call.argument('tempDir') as string,
      grpcPort: call.argument('grpcPort') as number,
      mode: call.argument('mode') as number,
      debug: (call.argument('debug') as boolean) ?? false,
    };
    this.shell.baseDir = options.baseDir;
    this.shell.workingDir = options.workingDir;
    this.shell.tempDir = options.tempDir;
    this.shell.mode = options.mode;
    this.shell.debug = options.debug;

    try {
      const error = CoreHost.setup(options);
      if (error.length > 0) {
        result.error('setup', error, null);
        return;
      }
      result.success('');
    } catch (e) {
      result.error('setup', (e as BusinessError).message, null);
    }
  }

  /**
   * Asks the system to start the VPN extension; the extension starts the tunnel-side core (17079).
   * On Android this is MainActivity.startService() -> BoxService; the trust dialog is the
   * VpnService.prepare() equivalent.
   */
  private onStart(call: MethodCall, result: MethodResult): void {
    const params: VpnStartParams = {
      baseDir: this.shell.baseDir,
      workingDir: this.shell.workingDir,
      tempDir: this.shell.tempDir,
      configPath: (call.argument('path') as string) ?? '',
      profileName: (call.argument('name') as string) ?? '',
      grpcPort: (call.argument('grpcPort') as number) ?? 17079,
      mode: this.shell.mode,
      debug: (call.argument('debug') as boolean) ?? this.shell.debug,
    };
    if (params.configPath.length === 0) {
      ServiceState.get().alert(CoreAlert.EmptyConfiguration, 'no profile selected');
      result.success(false);
      return;
    }
    VpnShell.start(params)
      .then(() => {
        result.success(true);
      })
      .catch((e: BusinessError) => {
        hilog.error(DOMAIN, TAG, 'start extension: %{public}s', JSON.stringify(e));
        const message = VpnShell.isBusy(e) ? 'another VPN is already connected' : e.message;
        ServiceState.get().alert(CoreAlert.RequestVPNPermission, message);
        result.success(false);
      });
  }

  private onStop(result: MethodResult): void {
    VpnShell.stop()
      .then(() => {
        // The extension owns the Stopping → Stopped transition. Publishing Stopping here raced
        // ahead of the extension's Stopped event and left the UI on "Disconnecting…" forever
        // even though the stop call had completed.
        result.success(true);
      })
      .catch((e: BusinessError) => {
        // Stopping something that is not running is not an error for the caller: the app's stop
        // path only cares that the tunnel is gone.
        hilog.warn(DOMAIN, TAG, 'stop extension: %{public}s', JSON.stringify(e));
        result.success(true);
      });
  }

  /** The Dart side casts this to Uint8List, so it must be bytes, not a string. */
  private onServerPublicKey(result: MethodResult): void {
    try {
      const pem = CoreHost.serverPublicKey();
      const bytes = new util.TextEncoder().encodeInto(pem);
      result.success(bytes);
    } catch (e) {
      result.error('get_grpc_server_public_key', (e as BusinessError).message, null);
    }
  }
}
