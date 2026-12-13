/**
 * The ArkTS side of the Go core: a thin, typed wrapper over the NAPI module that links
 * libhiddifycore.a (see docs/ohos/PORT.md §5 and src/main/cpp/napi_init.cpp).
 *
 * Mirrors what Android gets from `com.hiddify.core.mobile.Mobile` (MethodHandler.kt:
 * Mobile.setup / Mobile.start / Mobile.getServerPublicKey).
 *
 * The native calls are synchronous and return "" when they worked, or the error text otherwise —
 * the plugin turns that into result.error(...), never into a thrown exception across the bridge.
 */

import { setup as nativeSetup, start as nativeStart, stop as nativeStop,
  getServerPublicKey, setTunFd as nativeSetTunFd, setDefaultInterface as nativeSetDefaultInterface,
  setHost as nativeSetHost } from 'libhiddify_napi.so';

export interface CoreSetupOptions {
  baseDir: string;
  workingDir: string;
  tempDir: string;
  grpcPort: number;
  /** 1 = gRPC front (mTLS), 2 = gRPC background (mTLS), 4 = background insecure. Same as Android. */
  mode: number;
  debug: boolean;
}

export interface CoreStartOptions {
  configPath: string;
  profileName: string;
}

export class CoreHost {
  /**
   * Sets the core up: paths, the gRPC listener, the platform interface. Does not start a tunnel.
   * Idempotent per process in the sense that a second call replaces the old setup, as on Android
   * (setup runs again on every app resume).
   */
  static setup(options: CoreSetupOptions): string {
    return nativeSetup(JSON.stringify(options));
  }

  /** Starts the core with the profile at [options.configPath]; empty string on success. */
  static start(options: CoreStartOptions): string {
    return nativeStart(options.configPath, options.profileName);
  }

  static stop(): void {
    nativeStop();
  }

  static serverPublicKey(): string {
    return getServerPublicKey();
  }

  /**
   * The TUN fd the core must use. The extension creates the interface first (TunConfig.ets) and
   * hands the fd over here; the core's PlatformInterface.openTun returns it instead of asking the
   * host, which keeps the fd away from a Go→JS round trip.
   */
  /**
   * The interface traffic leaves through. The core cannot look it up itself here: HarmonyOS denies
   * the netlink socket Go uses, so @ohos.net.connection answers instead.
   */
  static setDefaultInterface(name: string, addressesCsv: string): void {
    nativeSetDefaultInterface(name, addressesCsv);
  }

  static setTunFd(fd: number): void {
    nativeSetTunFd(fd);
  }

  /**
   * Registers the two calls the core makes back into ArkTS:
   * - protect(fd): sockets the core opens itself must bypass the tunnel (VpnConnection.protect);
   * - log(line): core output, forwarded to the log screen / hilog.
   * Native threads call these, so the NAPI shim marshals them onto the JS thread.
   */
  static registerHost(protect: (fd: number) => void, log: (line: string) => void): void {
    nativeSetHost(protect, log);
  }
}
