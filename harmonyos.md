# Hiddify on HarmonyOS

Hiddify runs on HarmonyOS NEXT: the app installs, the profile from `s3.bigt.ai` is seeded, the VPN
extension creates the tunnel and traffic leaves through the node. Verified on a Huawei MatePad Mini
(HarmonyOS 7.0.0.130, API 26) — the tablet's browser reports `43.162.83.138 / Santa Clara / US`
(`dai-vpn-us1002`) while the home connection is a German address.

**Status**

| | |
|---|---|
| Build (`flutter build hap`) | works |
| Install (`hdc install`) | works, with a debug profile bound to the device |
| UI, onboarding, home, settings, logs | works |
| Free profile list, `bigt.ai` subscription | works |
| VPN tunnel, VLESS/REALITY, DNS, browsing | works |
| Android / iOS / desktop | unaffected — see [Keeping the other platforms building](#keeping-the-other-platforms-building) |

There is no always-on VPN and no boot start on HarmonyOS; see [Limitations](#limitations).

## Requirements

* **HarmonyOS NEXT 5/6/7, API 12+, arm64.** The VPN extension needs API 12 (a few calls used here,
  like `protectProcessNet`, need API 22+ and degrade quietly).
* **DevEco Studio 26.x, or its command-line tools** — they bring `ohpm`, `hvigorw`, `hap-sign-tool`
  and the HarmonyOS SDK (the OpenHarmony SDK alone is not enough: `hvigor` wants the `hms` components
  and a version its `HosVersionMapper` accepts).
* **The OpenHarmony Flutter fork**, branch `oh-3.35.7-dev` (`3.35.8-ohos-0.0.1-canary1`, Dart 3.9.2).
  Stock Flutter has no `ohos` platform.
* **A Go toolchain that emits TLSDESC** — stock Go cannot produce a library that HarmonyOS will
  `dlopen`. The recipe is in [docs/ohos/PORT.md §5.1](docs/ohos/PORT.md).
* **A Huawei ID** for a debug signing certificate and profile bound to the device's udid. Nothing
  installs on a retail HarmonyOS device without one.

## Build

```bash
# 1. toolchain (once)
export CLT=$HOME/ohos-sdk/command-line-tools        # DevEco command-line tools
export DEVECO_SDK_HOME=$CLT/sdk HOS_SDK_HOME=$CLT/sdk OHOS_SDK_HOME=$CLT/sdk
export OHPM_HOME=$CLT/ohpm NODE_HOME=$CLT/tool/node
export PATH=$HOME/flutter_ohos/bin:$CLT/bin:$CLT/tool/node/bin:$PATH

# 2. native pieces (once per core change)
GOROOT=/path/to/go1273-tlsdesc ./scripts/ohos/build_core_ohos.sh --napi
OHOS_SDK=$DEVECO_SDK_HOME       ./scripts/ohos/build_sqlite_ohos.sh

# 3. the app
flutter pub get
flutter build hap --debug --target-platform ohos-arm64
```

`build_core_ohos.sh` refuses to package a core that still carries `R_AARCH64_TLS_TPREL64` — that
relocation is exactly what HarmonyOS's musl rejects at `dlopen`, so a silent regression is not
possible.

## Install

```bash
hap-sign-tool.jar sign-app -mode localSign \
  -keystoreFile hiddify.p12 -keyAlias hiddify -keyPwd "$PW" -keystorePwd "$PW" \
  -appCertFile hiddify-debug.cer -profileFile hiddify-debug.p7b \
  -inFile entry-default-unsigned.hap -outFile hiddify-signed.hap -signAlg SHA256withECDSA

hdc install -r hiddify-signed.hap
hdc shell aa start -a EntryAbility -b ai.bigt.hiddify
```

The certificate and profile come from AppGallery Connect (*Certificates → Debug* with a CSR, then
*Profiles → Debug* with the device udid); they expire and must be renewed. `scripts/ohos/dev.sh`
wraps the `hdc` commands, and [docs/ohos/HDC.md](docs/ohos/HDC.md) has the device side (developer
mode, wireless `hdc`, hilog).

## How it is put together

The app is unchanged Dart; only the platform shell is new.

```
Flutter UI ──gRPC 127.0.0.1:17078─────────────────┐
     │                                             │  fg core (UI process)
     │ MethodChannel "com.hiddify.app/method"      │
     ▼                                             │
HiddifyPlugin.ets ──startVpnExtensionAbility──► HiddifyVpnExtensionAbility.ets
     │                                             │  (process :vpn)
     │ EventChannels (JSON, cross-process)         │
     ◄──────────── common event ───────────────────┤
                                                   ▼
                                   VpnConnection.create() → TUN fd
                                                   │
                                   libhiddify_napi.so → libhiddifycore.so
                                                   │  bg core, 127.0.0.1:17079
                                                   ▼
                                        sing-box → VLESS/REALITY
```

| Android | HarmonyOS |
|---|---|
| `MainActivity : FlutterFragmentActivity` | `EntryAbility extends FlutterAbility` |
| `MethodHandler.kt`, `EventHandler.kt` | `ohos/entry/src/main/ets/plugins/HiddifyPlugin.ets` |
| `VpnService` + `VPNService.kt` | `HiddifyVpnExtensionAbility.ets` + `TunConfig.ets` |
| `VpnService.Builder` | `vpnExtension.VpnConfig` (`addresses`, `routes`, `dnsAddresses`, `mtu`, app lists) |
| `VpnService.protect` | `VpnConnection.protect` (async — see limitations) |
| `ConnectivityManager` | `@ohos.net.connection` (`getDefaultNetSync`, `getConnectionProperties`) |
| `gomobile bind` | Go `c-shared` + `napi_init.cpp` |
| foreground service notification | `@ohos.notificationManager` (not wired yet) |

Repo layout: `ohos/` (generated project + shell), `hiddify-core/platform/ohos/` (the Go platform
interface, in the submodule), `scripts/ohos/`, `docs/ohos/` (plan, hdc workflow, module.json5 notes,
the TLS write-up).

## Limitations

* **No always-on VPN, no boot start.** HarmonyOS stops the VPN when the process that started the
  extension exits, so the UI has to stay alive (and there is no boot receiver to re-start it).
* **Per-app proxy is a package list**, not per-connection uid matching: there is no
  `getConnectionOwnerUid` equivalent.
* **Naive (cronet)** is not compiled in — Chromium's network stack has no ohos build
  (`with_naive_outbound` is dropped, the core's own `NAIVE=0`).
* **The core's own sockets can lose a race.** `protect(fd)` is a Promise on HarmonyOS, so a dial can
  leave before it lands and show a failed health check. The app package is excluded from the tunnel,
  which covers the normal path; a blocking hand-off is the next step.
* **Plugins without an ohos implementation** still fall back to no-ops: `mobile_scanner`,
  `file_picker`, `battery_plus`, `app_links`, `in_app_review`. Nothing else blocks the core flow.
* **Developer signing only.** A retail device installs HAPs signed with a Huawei-issued profile for
  its udid; distribution is a separate product decision.

## Troubleshooting

| symptom | cause |
|---|---|
| `hdc list targets` empty with USB debugging on | too-old `hdc`, or the USB node is not writable (udev) |
| `start ability` → `10106102` | device locked in developer mode; unlock it |
| blank white screen | a startup channel had no answer (paths, package info, preferences) |
| `Unsupported platform: ohos` | `package:sqlite3` loader — `lib/core/db/sqlite_ohos.dart` |
| `initial-exec TLS resolves to dynamic definition` | core built with stock Go; use the TLSDESC toolchain |
| `no available network interface` | Go cannot enumerate interfaces in the extension; ArkTS reports them |
| `query tun name: permission denied` | `TUNGETIFF` is denied; the platform states the name |
| UI stuck on "Disconnecting…" | a stop that never returned; the plugin races it with a timer |
| `hdc install` hangs while connected | the broken tunnel captures `hdc`; stop the app first |

## Keeping the other platforms building

Nothing in `lib/` may reference a fork-only symbol. `TargetPlatform.ohos` does not exist in stock
Flutter, so platform switches in shared code use `if`s (see `rules_notifier.dart`) and the vendored
`accessibility_tools` uses a `default` arm. `environment.flutter` is a range that both SDKs satisfy;
the exact version CI checks out lives on its own `# flutter-version:` line, which the `Makefile`
greps.

Checked with both toolchains: `flutter pub get`, `flutter analyze` (0 errors, 0 warnings) and
`flutter test` (549 passing) on Flutter 3.38.5 / Dart 3.10.4, and the same analysis clean on
`3.35.8-ohos` / Dart 3.9.2.

## References

* Plan, milestones and every wall hit: [docs/ohos/PORT.md](docs/ohos/PORT.md)
* Device workflow (`hdc`, signing, hilog): [docs/ohos/HDC.md](docs/ohos/HDC.md)
* `module.json5` / `app.json5` blocks: [docs/ohos/MODULE.md](docs/ohos/MODULE.md)
* VPN extension guide:
  `https://raw.githubusercontent.com/openharmony/docs/master/zh-cn/application-dev/network/net-vpnExtension.md`
* Flutter OHOS fork: `https://gitcode.com/openharmony-tpc/flutter_flutter`
* Upstream TLS limitation: `https://github.com/golang/go/issues/54805`
