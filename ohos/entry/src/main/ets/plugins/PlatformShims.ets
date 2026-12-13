/**
 * HarmonyOS answers for the platform channels the app's startup needs, implemented here instead of
 * pulling the OpenHarmony forks of those plugins (their git fetch is rate-limited, and these are a
 * few dozen lines each).
 *
 * What is covered:
 *   plugins.flutter.io/path_provider        path_provider 2.x   (bootstrap: directories)
 *   dev.fluttercommunity.plus/package_info  package_info_plus   (bootstrap: app info)
 *   plugins.flutter.io/shared_preferences   shared_preferences  (bootstrap: preferences)
 *
 * Each channel must answer every method the Dart side can call before the first frame, otherwise
 * bootstrap awaits a reply that never comes and the app shows a white screen with no error.
 */

import { Any, BinaryMessenger, MethodCall, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { common, bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { preferences } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'Hiddify/Shims';
const DOMAIN = 0x0000;

const PATH_PROVIDER = 'plugins.flutter.io/path_provider';
const PACKAGE_INFO = 'dev.fluttercommunity.plus/package_info';
const SHARED_PREFERENCES = 'plugins.flutter.io/shared_preferences';

const PREFS_NAME = 'hiddify';

function ensureDirectory(path: string): string {
  try {
    if (!fileIo.accessSync(path)) {
      fileIo.mkdirSync(path);
    }
  } catch (error) {
    hilog.warn(DOMAIN, TAG, 'mkdir %{public}s: %{public}s', path, JSON.stringify(error));
  }
  return path;
}

export class PlatformShims {
  private static context: common.UIAbilityContext | null = null;

  static attach(context: common.UIAbilityContext, messenger: BinaryMessenger): void {
    PlatformShims.context = context;
    PlatformShims.registerPathProvider(messenger);
    PlatformShims.registerPackageInfo(messenger);
    PlatformShims.registerSharedPreferences(messenger);
  }

  private static registerPathProvider(messenger: BinaryMessenger): void {
    const channel = new MethodChannel(messenger, PATH_PROVIDER);
    channel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult) => {
        const context = PlatformShims.context;
        if (context === null) {
          result.error('unavailable', 'no ability context', null);
          return;
        }
        switch (call.method) {
          case 'getTemporaryDirectory':
            result.success(context.cacheDir);
            break;
          case 'getApplicationSupportDirectory':
            result.success(ensureDirectory(`${context.filesDir}/support`));
            break;
          case 'getApplicationDocumentsDirectory':
            result.success(ensureDirectory(`${context.filesDir}/documents`));
            break;
          case 'getLibraryDirectory':
            result.success(ensureDirectory(`${context.filesDir}/lib`));
            break;
          case 'getDownloadsDirectory':
            // Not a per-app concept on HarmonyOS; the app treats null as "unavailable".
            result.success(null);
            break;
          case 'getExternalStorageDirectory':
          case 'getExternalCacheDirectories':
          case 'getExternalStorageDirectories':
            result.success(null);
            break;
          default:
            result.notImplemented();
            break;
        }
      },
    });
  }

  private static registerPackageInfo(messenger: BinaryMessenger): void {
    const channel = new MethodChannel(messenger, PACKAGE_INFO);
    channel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult) => {
        hilog.info(DOMAIN, TAG, 'package_info.%{public}s', call.method);
        if (call.method !== 'getAll') {
          result.notImplemented();
          return;
        }
        try {
          const flags = bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT |
            bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION;
          const info = bundleManager.getBundleInfoForSelfSync(flags);
          const name = info.name;
          const appInfo = info.appInfo;
          const label = appInfo === undefined ? undefined : appInfo.label;
          const appName = typeof label === 'string' && label.length > 0 ? label : name;
          const payload: Map<string, Object> = new Map<string, Object>();
          payload.set('appName', appName as Object);
          payload.set('packageName', name as Object);
          payload.set('version', info.versionName as Object);
          payload.set('buildNumber', String(info.versionCode) as Object);
          payload.set('buildSignature', '' as Object);
          payload.set('installerStore', '' as Object);
          result.success(payload);
          hilog.info(DOMAIN, TAG, 'package_info answered');
        } catch (error) {
          const failure = error as BusinessError;
          hilog.error(DOMAIN, TAG, 'package_info failed: %{public}s %{public}s',
            String(failure.code), failure.message ?? String(error));
          result.error('package_info', JSON.stringify(error), null);
        }
      },
    });
  }

  private static registerSharedPreferences(messenger: BinaryMessenger): void {
    const channel = new MethodChannel(messenger, SHARED_PREFERENCES);
    channel.setMethodCallHandler({
      onMethodCall: (call: MethodCall, result: MethodResult) => {
        const context = PlatformShims.context;
        if (context === null) {
          result.error('unavailable', 'no ability context', null);
          return;
        }
        PlatformShims.handlePreferences(context, call, result);
      },
    });
  }

  private static async handlePreferences(context: common.UIAbilityContext, call: MethodCall, result: MethodResult): Promise<void> {
    // ArkTS forbids indexing an object by a runtime key, so the store keeps its own key list under
    // KEY_INDEX and every value is read through preferences.get(key).
    const KEY_INDEX = '__hiddify_keys';
    try {
      const store = await preferences.getPreferences(context, PREFS_NAME);
      const readIndex = async (): Promise<string[]> => {
        const raw = await store.get(KEY_INDEX, '[]');
        try {
          return JSON.parse(raw as string) as string[];
        } catch (error) {
          return [];
        }
      };
      const writeIndex = async (keys: string[]): Promise<void> => {
        await store.put(KEY_INDEX, JSON.stringify(keys));
      };

      switch (call.method) {
        case 'getAll':
        case 'getAllWithParameters':
        case 'getAllWithPrefix': {
          // The arguments of the *WithParameters variants carry a prefix filter; the app keeps one
          // store, so every key is returned and Dart applies its own filtering.
          const keys = await readIndex();
          const payload: Map<string, Object> = new Map<string, Object>();
          for (const key of keys) {
            const value = await store.get(key, '');
            payload.set(key, value as Object);
          }
          result.success(payload);
          break;
        }
        case 'setBool':
        case 'setString':
        case 'setInt':
        case 'setDouble':
        case 'setStringList': {
          const key = call.argument('key') as string;
          const value = call.argument('value') as Object;
          const keys = await readIndex();
          if (!keys.includes(key)) {
            keys.push(key);
            await writeIndex(keys);
          }
          await store.put(key, value);
          await store.flush();
          result.success(true);
          break;
        }
        case 'remove': {
          const key = call.argument('key') as string;
          try {
            await store.delete(key);
          } catch (error) {
            hilog.warn(DOMAIN, TAG, 'prefs remove %{public}s: %{public}s', key, JSON.stringify(error));
          }
          const keys = await readIndex();
          await writeIndex(keys.filter((it: string) => it !== key));
          await store.flush();
          result.success(true);
          break;
        }
        case 'clear':
        case 'clearWithParameters':
        case 'clearWithPrefix': {
          const keys = await readIndex();
          for (const key of keys) {
            await store.delete(key);
          }
          await writeIndex([]);
          await store.flush();
          result.success(true);
          break;
        }
        default:
          result.notImplemented();
          break;
      }
    } catch (error) {
      hilog.error(DOMAIN, TAG, 'prefs %{public}s: %{public}s', call.method, JSON.stringify(error));
      result.error('shared_preferences', JSON.stringify(error), null);
    }
  }
}
