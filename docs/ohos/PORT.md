# Hiddify on HarmonyOS NEXT — port plan

Status: **scaffold only**. Nothing here has been built or run on a device yet. The `ohos/` tree is
hand-written and is meant to be dropped into the project that `flutter create --platforms ohos`
generates with the OpenHarmony Flutter fork (see [README.md](README.md)).

Target: HarmonyOS NEXT (HarmonyOS 5/6/7), API 12+, `arm64-v8a` only.

---

## 0. Where the build actually stands (updated)

Done on the development machine, on branch `feat/harmonyos-ohos`:

| | |
|---|---|
| `hdc` 3.1.0b | `~/ohos-sdk/sdk/toolchains/hdc`, server on 127.0.0.1:8710, device seen on USB |
| OpenHarmony SDK 5.0.0 (API 12) | `~/ohos-sdk/sdk` (checksum verified), found by `flutter doctor` |
| Flutter OHOS fork | `~/flutter_ohos`, `oh-3.35.7-dev`, reports 3.35.8-ohos-0.0.1-canary1, Dart 3.9.2 |
| `flutter pub get` | **passes** on Dart 3.9.2 — 263 of 266 packages need no change |
| `flutter analyze` | **No issues found** after three compatibility edits (below) |
| `flutter create --platforms ohos` | `ohos/` generated, shell wired into `EntryAbility` + `module.json5` |
| **Go core for OHOS** | `hiddify-core/platform/ohos` written; `libhiddifycore.a` (AArch64) links, and `libhiddify_napi.so` exports `HiddifySetup/Start/Stop/SetTunFd/SetHost` and needs only `libace_napi.z.so`, `libhilog_ndk.z.so`, `libc.so` |
| `flutter build hap` | **builds**: Dart AOT → ohpm install → ArkTS compile → CMake/NAPI + the 109 MB core → `entry-default-unsigned.hap` (281 MB, debug). Only signing is refused |
| Device | HUAWEI MatePad Mini (MLR-AL00), HarmonyOS 7.0.0.130 (SP8C00E130R4P2), API 26, arm64-v8a, wireless `hdc` at 192.168.178.81:42195, udid `B411360B…B3D92` |
| Install | **rejected**: a HAP signed locally with the SDK's OpenHarmony debug material fails BMS verification — `9568257 fail to verify pkcs7 file` (the tablet trusts only Huawei-issued profiles) |
| Shell API | every call checked against the fork's sources and the SDK `.d.ts`: `EventChannel(messenger, name, codec)`, `JSONMethodCodec.INSTANCE`, `StreamHandler.onListen(args: Any, sink: EventSink)`, `getPlugins(): PluginRegistry \| null`, `startVpnExtensionAbility(want): Promise<void>`, `create(config): Promise<number>` |

Two things learned while building the core, worth keeping:

* `hiddify-core` needs Go **1.27.3** (`libxray` refuses anything older), and with 1.27.3 the linker rejects
  `runtime/pprof.parseProcSelfMaps` for the OOM profiler. The signatures are identical — it is the
  linkname policy — so the platform tag the core already carries (`tfogo_checklinkname0`) has to be
  turned into `-ldflags=-checklinkname=0`, which `build_core_ohos.sh` now does.
* The archive is 149 MB and the linked `.so` 110 MB; that is the Go core with every protocol, the same
  order of magnitude as the Android `libhiddify-core.so`.


The downgrade turned out to be three edits, not the feared rewrite:

1. `in_app_notification_controller.dart` — `persist: true` is 3.36+; on 3.35 the SnackBar's own
   timer is pushed past ours (`duration: 1 h`) so the hover behaviour is unchanged.
2. `rules_notifier.dart` — the fork adds `TargetPlatform.ohos`, so both `TargetPlatform` switches
   need it; it joins the android arm (there is no HarmonyOS geosite set to point at yet).
3. `adaptive_layout_semantics_test.dart` — `Tristate`/`Tristate.isTrue` is 3.36+; 3.35's
   `isSelected` is a `bool`.

What still blocks it running on the tablet:

* **Signing, and only signing.** The build is complete: `flutter build hap` produces
  `ohos/entry/build/default/outputs/default/entry-default-unsigned.hap` with the Dart AOT, the ArkTS
  shell, the VPN extension and the 109 MB Go core inside. A HAP signed locally with the SDK's
  OpenHarmony debug material (`hap-sign-tool` + `OpenHarmony.p12` + a profile carrying this udid) is
  built successfully and then **rejected by the tablet's bundle manager**:
  `9568257 error: fail to verify pkcs7 file`. HarmonyOS 7 trusts only Huawei-issued profiles, so the
  signature has to come from a Huawei ID: DevEco's "automatic signing" (Project Structure → Signing
  Configs) or an AppGallery Connect debug profile for udid
  `B411360B19114E5DFF4634474D04EB313944C44621C80F09B4AF3283A89B3D92`.
* Note that no `ohos.permission.MANAGE_VPN` is requested anywhere: the extension route needs no
  permission, and asking for that one would make the HAP un-installable even with a valid signature.

---


## 1. What the app already is, and why that helps

The app is not a thin wrapper around a platform VPN API. It is:

```
Flutter UI ──gRPC (127.0.0.1:17078 fg, 127.0.0.1:17079 bg)──> hiddify-core (Go, libbox)
     │                                                              ▲
     └── MethodChannel "com.hiddify.app/method" ──> native shell ───┘
         EventChannels "…/service.status", "…/service.alerts"      (TUN fd, protect, interfaces)
```

* `lib/hiddifycore/core_interface/core_interface_mobile.dart` is the whole mobile contract:
  `setup`, `start`, `stop`, `reset`, `get_grpc_server_public_key`, plus two JSON event streams.
* The native shell only has to (a) start the core with the right paths and ports, (b) create a TUN
  and hand the fd to the core, (c) report `Started`/`Stopping`/`Stopped` + alerts.

All of that is reproducible in ArkTS. The VPN part maps almost one-to-one onto
`VpnExtensionAbility` + `@ohos.net.vpnExtension`; the hard part is the *binding* between ArkTS and
the Go core, not the app.

## 2. Two platform constraints that shape the design

**a) Third-party VPN is the extension route, not `ohos.permission.MANAGE_VPN`.**
`@ohos.net.vpn` (the `setUp`/`protect`/`destroy` API that needs `ohos.permission.MANAGE_VPN`) is a
**system API** — an ordinary app cannot be granted that permission, and installing an app that
requests it fails. The sanctioned path is:

* declare `extensionAbilities` entry with `"type": "vpn"`,
* `vpnExtension.startVpnExtensionAbility(want)` → the system shows a **trust dialog** on first use,
* inside `VpnExtensionAbility.onCreate` call `vpnExtension.createVpnConnection(this.context)`, then
  `create(VpnConfig): Promise<number>` which returns the **TUN fd**,
* `protect(socketFd)` for sockets that must bypass the tunnel,
* `stopVpnExtensionAbility(want)` → `onDestroy` → `destroy()`.

Only **one** VPN can be active at a time, and the app must stop its own extension
(`stopVpnExtensionAbility`) — it cannot stop another app's.

**b) The VPN dies with the process that started it.**
The docs are explicit: the VPN is stopped when the process that called
`startVpnExtensionAbility` exits. There is **no always-on VPN at boot** equivalent to Android's,
and no boot receiver path. Consequences:

* Do not port `BootReceiver`/`AlwaysOn`/`TileService` behaviour. Remove the setting for HarmonyOS.
* The UI process must stay alive while connected. Plan for
  `backgroundTaskManager.startBackgroundRunning` + a notification, and treat "UI killed → tunnel
  down" as a documented product limit, not a bug.
* On resume the app must reconcile: the extension may be gone while the UI state says *connected*.

Everything else in the app (profiles, routing rules, core logs, stats, subscriptions) is
platform-neutral Dart and should work once the core runs.

## 3. Component mapping

| Android | HarmonyOS |
|---|---|
| `MainActivity : FlutterFragmentActivity` | `EntryAbility extends FlutterAbility` |
| `MethodHandler.kt` (`com.hiddify.app/method`) | `ohos/entry/src/main/ets/plugins/HiddifyPlugin.ets` |
| `EventHandler.kt` (`…/service.status`, `…/service.alerts`, `JSONMethodCodec`) | same channels, same names, `JSONMethodCodec` |
| `BoxService` (foreground service, owns the core) | core runs in the **UI process** (fg) and in the **VPN extension process** (bg) — see §6 |
| `VPNService.kt : VpnService` + `builder.establish()` | `HiddifyVpnExtensionAbility` + `vpnConnection.create(VpnConfig)` |
| `VpnService.Builder.addAddress/addRoute` | `VpnConfig.addresses` / `.routes` |
| `addDnsServer` | `VpnConfig.dnsAddresses` |
| `setMtu` | `VpnConfig.mtu` |
| `addAllowedApplication` | `VpnConfig.trustedApplications` |
| `addDisallowedApplication` | `VpnConfig.blockedApplications` (mutually exclusive with trusted) |
| `protect(fd)` / `autoDetectInterfaceControl` | `vpnConnection.protect(fd)` |
| `ConnectivityManager` default-network callbacks | `@ohos.net.connection` `createNetConnection` + `netAvailable`/`netLost`/`netCapabilitiesChange` |
| `ConnectivityManager.getConnectionOwnerUid` (per-app by uid) | **no equivalent** — per-app becomes package-list only (`trusted`/`blocked`), not per-connection uid matching |
| `AndroidCAStore` (system certificates) | `@ohos.security.cert` / `certManager` — map later, `null` is acceptable at first |
| foreground-service notification | `@ohos.notificationManager` + `backgroundTaskManager` (continuous task) |
| `gomobile bind` → `com.hiddify.core.libbox` (Java) | Go `c-archive` + NAPI shim (C++) + `libhiddify_napi.so` — see §5 |

## 4. Flutter SDK: the downgrade is real work

`pubspec.yaml` requires `flutter: ^3.38.5` / `sdk: ^3.10.4`. The OpenHarmony fork ships:

| Branch | Flutter | Dart | Maturity |
|---|---|---|---|
| `oh-3.35.7-dev` (3.35.8-ohos-0.0.1-canary1) | 3.35.7 | 3.9 | canary, updated daily |
| `oh-3.27.x-release` | 3.27.4 | 3.6 | the branch community apps ship on |
| `oh-3.22.0-release`, `3.7.12-ohos` | older | older | legacy |

Plan: **3.35.7-ohos**, because 3.38→3.35 removes far less than 3.38→3.27. Fall back to 3.27.4 only
if 3.35.7 blocks us.

The branch, not `main`, carries this:

1. `environment: sdk: ^3.9.0` and `flutter: 3.35.7` (the `Makefile`/`Dockerfile` grep this line).
2. Remove 3.36+ API usage — Dart 3.9 has no `dart:js_interop` additions of 3.10, no new
   `Switch`/pattern features, and several `flutter` widgets/semantics APIs landed after 3.35.
   `dart analyze` on the fork finds these; expect a long but shallow list.
3. Pin plugins that resolved to versions requiring newer Flutter.
4. Keep `hiddify-core` as a submodule; add the OHOS build target next to `android:`/`ios:`.

## 5. The core: Go on OpenHarmony

Go has no `GOOS=ohos`, and `-buildmode=c-shared` is unsupported for such a target. What works, and
what porting projects (e.g. SSRVPN_Harmony with mihomo) actually use, is cross-compiling against
the OpenHarmony NDK as an ordinary `linux/arm64` target with the OHOS musl sysroot:

```
CC  = $OHOS_SDK/native/llvm/bin/clang --target=aarch64-linux-ohos --sysroot=$OHOS_SDK/native/sysroot -D__MUSL__=1
GOOS=linux GOARCH=arm64 CGO_ENABLED=1 go build -buildmode=c-archive …
```

`scripts/ohos/build_core_ohos.sh` does exactly this (and refuses to run without the SDK).

**Binding options**

| Option | Cost | Verdict |
|---|---|---|
| **A. gomobile fork with an `ohos` target** | none if it exists, unknown quality | verify in the M2 spike; if `gomobile bind -target=ohos` generates ArkTS wrappers, take it |
| **B. `c-archive` + hand-written NAPI shim** | medium; ~300 lines of C++ + a Go platform package | **recommended default** |
| C. run the core in the UI process, pass the fd from the extension over IPC | fd passing across abilities is fragile, extension fd ownership unclear | avoid |

Option B in detail:

* `hiddify-core/platform/ohos/` — a new `libbox.PlatformInterface` implementation in Go, mirroring
  `platform/mobile` but calling C function pointers the host registers instead of Java objects:
  `openTun`, `protect`/`autoDetectInterfaceControl`, `startDefaultInterfaceMonitor`, `getInterfaces`,
  `systemCertificates`, `findConnectionOwner` (return "unknown" — no uid lookup on OHOS).
* Exported C entry points: `HiddifySetup(json)`, `HiddifyStart(path,name)`, `HiddifyStop()`,
  `HiddifyGetServerPublicKey()`, `HiddifySetHost(callbacks)`.

### 5.1 The TLS wall (confirmed on device, 2026-12-13)

Both `-buildmode=c-archive` (linked into the NAPI `.so`) and `-buildmode=c-shared` fail on device:

```
Error relocating .../libhiddifycore.so: : initial-exec TLS resolves to dynamic definition
load module default/hiddify_napi failed
```

Cause: stock Go emits one `R_AARCH64_TLS_TPREL64` on `x_cgo_inittls` for c-shared/c-archive
(`llvm-readelf -r | grep TPREL`). HarmonyOS's libc is musl, and musl refuses to `dlopen` a library
that uses initial-exec TLS (`dynlink.c`: `tls_id > static_tls_cnt`). glibc tolerates it; musl does
not, and `-ftls-model=global-dynamic` on `CGO_CFLAGS` does not change the Go linker's own reloc.
`dlopen(RTLD_GLOBAL)` does not help either.

Upstream: golang/go#54805, fix in PR #75048 (`-tls=GD`, TLSDESC) — not in Go 1.27.

What does work, per projects that ship this (tailscale-harmony, `sysit/hey`, SSRVPN_Harmony):
**the OpenHarmony Go fork (`OpenHarmony-SIG/ohos_golang_go`) with `GOOS=openharmony`**, which emits
`R_AARCH64_TLSDESC` instead. Its ceiling is **go1.24.5**, while this core needs **go1.27.3**
(`libxray` requires it). So there are two honest ways out:

1. forward-port the fork's TLSDESC patches to go1.27 (compiler + runtime work, upstream-sized);
2. pin the core to versions buildable with go1.24 (what the hey project did: older `libxray`,
   older sing-box), losing whatever needs the newer deps.

Until one of those is done, the app runs with `stub.cpp` and every core call fails with
"hiddify-core has no HarmonyOS build yet" — visible in the UI, not silent.

**Resolved (2026-12-13):** option 1, without touching the core's dependencies. Stock go1.27.3 source
plus the patch from golang/go#75048 (branch `jgowdy/go` @ `1a087d05`) applies cleanly; the resulting
toolchain reports `go1.27.3`, so `go.mod` and `libxray` are satisfied unchanged.

```
cp -r <go1.27.3 tree> /tmp/go1273 && chmod -R u+w /tmp/go1273
patch -p1 --forward --fuzz=3 < tls.patch        # git diff HEAD~1 HEAD of the PR branch
cd /tmp/go1273/src && GOROOT_BOOTSTRAP=<any go1.24+> ./make.bash
GOROOT=/tmp/go1273 ./scripts/ohos/build_core_ohos.sh --napi
```

The resulting `libhiddifycore.so` has **0 `R_AARCH64_TLS_TPREL64`** and 1 `R_AARCH64_TLSDESC`, which
is what musl needs for `dlopen`. `build_core_ohos.sh` now refuses to package a core that still has
TPREL relocations, so this cannot silently regress.

### 5.2 Working (2026-12-13, on device)

Verified on a MatePad Mini (HarmonyOS 7.0.0.130, API 26):

* the module loads (TLSDESC, no `initial-exec` refusal) and the core answers on `127.0.0.1:17078`;
* the extension starts in `:vpn`, `vpnConnection.create()` returns an fd, `vpn-tun` comes up;
* sing-box starts on that fd (`tunnel up with profile bigt.ai VPN`), the UI reports **Connected**
  with a latency (214 ms) and the outbound `dai-vpn-us1002 · VLESS · TCP · REALITY`;
* **traffic actually leaves through the node**: the device browser's `ipinfo.io` answers
  `43.162.83.138 / Santa Clara / US`, which is that same server, while the home connection is
  `185.106.149.239 / DE`.

The pieces that mattered, each found from device logs:

| symptom | cause | fix |
|---|---|---|
| extension started without parameters | `want.parameters` arrives empty across processes | parameters travel in a file in the shared sandbox |
| UI stuck on "Connecting"/"Disconnecting" | `ServiceState` is per-process, extension runs in `:vpn` | status published as a common event |
| connect aborted | OHOS engine has no vibrator handler, `PlatformException` escaped `connect()` | haptics are best-effort |
| `missing outbound options registry` | started with `context.Background()` | `libbox.BaseContext()` |
| `query tun name: permission denied` | `TUNGETIFF` denied to the extension | platform states the name (`vpn-tun`) |
| `no available network interface` | Go cannot enumerate interfaces here (`netlinkrib: permission denied`) | ArkTS reports the default interface + addresses; libbox resolves by name |
| `connection reset` from `172.19.0.1` | the core's own sockets were captured by the tunnel | app package excluded (`blockedApplications`) + process protect |
| UI stuck on "Disconnecting…" with the tunnel still up | `stopVpnExtensionAbility` never settled when its Want omitted the start parameters, so `onDestroy` never ran; the plugin also published `Stopping` after the stop call | pass the same parameters in the stop Want and let the extension own `Stopping` → `Stopped` |

Next things to try, in order: check `ip rule`/per-uid tables through the `netmanager` dumps
(`hidumper -s NetConnManagerService`), confirm whether `isExcludedRoute` needs the gateway filled,
and as a last resort run the core in the UI process (whose traffic the VPN does not capture) and
pass the tun fd from the extension over RPC.
* `ohos/entry/src/main/cpp/napi_init.cpp` — NAPI module `libhiddify_napi.so`: registers the four
  functions, and delivers Go→ArkTS callbacks (`protect(fd)`, `log(line)`) through a
  `napi_threadsafe_function`.
* **TUN**: the host creates it, the core receives it. The extension builds `VpnConfig` from the
  tun options (carried in the want, or the defaults in `TunConfig.ets` until the core can hand them
  over — M4 decision), calls `create()` → fd, then starts the core with that fd already in place.
  This keeps the fd out of a Go→JS round trip, which is where cross-runtime handoffs usually break.
* Build: `go build -buildmode=c-archive` → `libhiddifycore.a` → linked by CMake into
  `libhiddify_napi.so`. One `.so` per ABI, packaged in the HAP's `libs/arm64-v8a`.

## 6. Where the core runs

Two processes, exactly like iOS today (`CoreInterfaceMobile` already supports fg+bg):

* **UI process** (`EntryAbility`): `setup` starts the fg core on `127.0.0.1:17078`. The UI talks to
  it for config, logs, stats. No TUN.
* **VPN extension process** (`HiddifyVpnExtensionAbility`): `start` → `startVpnExtensionAbility`
  → `onCreate` creates the TUN, then starts the bg core on `127.0.0.1:17079` with the fd.

`coreSharesProcess` stays `false`; both channels use mTLS or insecure the same way as iOS.

## 7. Plugins

| Plugin | OHOS story |
|---|---|
| `path_provider`, `shared_preferences`, `url_launcher`, `package_info_plus`, `file_picker`, `share_plus`, `battery_plus`, `app_links` | use the OpenHarmony-adapted forks from `openharmony-sig/flutter_packages` (`br_<pkg>-v<ver>_ohos` git dependencies, one per package) |
| `sqlite3_flutter_libs` | no OHOS package: build the sqlite3 amalgamation with the OHOS clang, ship `libsqlite3.so` in the HAP, and keep `sqlite3` (pure Dart FFI) unchanged |
| `mobile_scanner` | biggest shim: `@ohos.multimedia.camera` + `@ohos.multimedia.scanBarcode` (Scan Kit), with a PlatformView or a "scan → String" channel call; the app only needs the decoded text, so a native scanner page returning one string is enough |
| `installed_apps` | replace with `bundleManager.getAllBundleInfo` — **verify permission**; if unavailable, per-app proxy becomes manual package-name entry |
| `flutter_displaymode`, `dynamic_color` | no equivalents: no-op implementations |
| `in_app_review`, `upgrader` | no OHOS backend: stub / use the project's own manifest (`appcast.xml` equivalent) at first |
| `window_manager`, `tray_manager`, `screen_retriever`, `launch_at_startup`, `win32`, `vclibs` | desktop-only — exclude on ohos via conditional imports (the code is already split per platform) |
| `sentry_flutter`, `dio`, `drift`, `grpc`, `protobuf`, everything else pure Dart | unchanged |

## 8. Milestones

| # | Goal | Done when |
|---|---|---|
| M0 | Toolchain: DevEco + OHOS SDK + `hdc` + `flutter_flutter` fork + device | `flutter devices` lists the phone as `ohos-arm64` |
| M1 | Flutter UI runs, no core | `flutter build hap --debug` → `hdc install` → app opens on the phone, tabs render |
| M2 | Shell parity | `HiddifyPlugin` answers `setup`/`start`/`stop`, status events reach the UI, UI shows *Disconnected* and *Connecting* correctly; core binding spike (option A vs B) decided |
| M3 | Core in the UI process | gRPC hello over 17078, profiles/logs/stats work in the UI, proxy mode (no VPN) connects |
| M4 | VPN | extension creates TUN, core loads the fd, traffic goes through sing-box; `protect()` covers core's own sockets |
| M5 | Parity | per-app lists, DNS, notification/continuous task, routing rules, deep links, settings screen trimmed to what exists |
| M6 | Hardening | lifecycle reconciliation (tunnel gone ≠ UI state), release signing, memory limits, crash reporting |

M2 and M3 are the decision points; everything after is mechanical.

## 9. Spikes to run early (cheapest first)

1. Does `vpnExtension.create()`'s fd work for **blocking read/write from another thread** inside the
   extension process — i.e. can a Go TUN reader consume it? Test with a 50-line C/NAPI sample.
2. Can a **NAPI `.so` load inside a VpnExtensionAbility process**? (Extension abilities are in the
   module's `.so` set, but this must be proven, not assumed.)
3. Does the VPN survive the app going to background with a continuous task (`taskKeeping`)? For how
   long?
4. Is `gomobile bind -target=ohos` real (option A)?
5. `bundleManager` app listing for per-app proxy.
6. Which Flutter plugins the fork actually resolves — run `flutter pub get` and `flutter build hap`
   early to fail fast.

## 10. Risks

| Risk | Impact | Mitigation |
|---|---|---|
| 3.38 → 3.35 downgrade touches many files | weeks | do it on its own branch, keep upstream merges small; `dart analyze` as the gate |
| No always-on VPN, tunnel dies with the UI process | product expectation gap | document; continuous task; reconcile on resume |
| Flutter-OH 3.35.7 is a canary | random engine breakage | pin a tag; be ready to move to 3.27.4 release line |
| Go runtime on the HarmonyOS kernel | subtle failures (epoll, threads) | spike 1 before building anything else on it |
| VPN/AppGallery review | app can only be sideloaded with a debug cert bound to the device | debug signing now; store submission is a separate product decision |
| No per-connection uid | per-app proxy is coarser than Android | package lists only; UI must say so |

## 11. References

* VPN extension guide (config fields, lifecycle, start/stop):
  `https://raw.githubusercontent.com/openharmony/docs/master/zh-cn/application-dev/network/net-vpnExtension.md`
* `@ohos.net.vpnExtension` API, `VpnExtensionAbility` lifecycle:
  `https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-apis-vpnextensionability`
* Flutter OHOS fork: `https://atomgit.com/openharmony-tpc/flutter_flutter` (`oh-3.35.7-dev`),
  plugins: `https://gitcode.com/openharmony-sig/flutter_packages`
* OpenHarmony VPN sample:
  `https://gitcode.com/openharmony/applications_app_samples/tree/master/code/DocsSample/NetWork_Kit/NetWorkKit_NetManager/VPNControl_Case`
* A real third-party VPN on OHOS for comparison: `https://github.com/xiaoli8571/SSRVPN_Harmony`
