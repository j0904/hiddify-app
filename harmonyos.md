# Hiddify on HarmonyOS

Hiddify runs on HarmonyOS NEXT. The app installs, the `s3.bigt.ai` profile is seeded, the VPN
extension creates the tunnel and traffic leaves through the node.

Verified on a Huawei MatePad Mini (HarmonyOS 7.0.0.130, API 26, arm64): the tablet's browser reports
`43.162.83.138 / Santa Clara / US` (`dai-vpn-us1002`) while the home connection is a German address,
and the app shows **Connected** with a latency.

| | |
|---|---|
| Build (`flutter build hap`) | works |
| Install (`hdc install`) | works, with a debug profile bound to the device |
| UI, onboarding, home, settings, logs | works |
| Free profile list, `bigt.ai` subscription | works |
| VPN tunnel, VLESS/REALITY, DNS, browsing | works |
| Android / iOS / desktop | unaffected — see [Keeping the other platforms building](#keeping-the-other-platforms-building) |

There is no always-on VPN and no boot start; see [Limitations](#limitations).

---

## 1. What you need

| | |
|---|---|
| A HarmonyOS NEXT device | HarmonyOS 5/6/7, **API 12+**, arm64. A few calls (`protectProcessNet`) need API 22+ and degrade quietly below it. |
| DevEco Studio 26.x **or** its command-line tools | brings `ohpm`, `hvigorw`, `hap-sign-tool` and the HarmonyOS SDK. The OpenHarmony SDK alone is not enough — `hvigor` wants the `hms` components and a version its `HosVersionMapper` accepts. |
| The OpenHarmony Flutter fork | branch `oh-3.35.7-dev` (`3.35.8-ohos-0.0.1-canary1`, Dart 3.9.2). Stock Flutter has no `ohos` platform. |
| A TLSDESC Go toolchain | Go 1.27.3 with the patch from [golang/go#75048](https://github.com/golang/go/pull/75048). Stock Go cannot produce a library HarmonyOS will `dlopen` (§5). |
| A Huawei ID | for a debug certificate + profile bound to the device udid. Nothing installs on a retail device without one. |
| `hdc` | ships in the SDK (`toolchains/hdc`) or the DevEco tools. |

Sizes, for planning: the HarmonyOS SDK + CLI tools are ~3 GB, the Flutter fork ~1 GB plus ~1 GB of
engine artifacts, the built HAP ~280 MB in debug.

## 2. Toolchain, from a bare machine

```bash
# 2.1 HarmonyOS SDK and command-line tools (Huawei ID required for the download)
#     Unzip so that <CLT>/bin/{ohpm,hvigorw,hdc} and <CLT>/sdk/default/{openharmony,hms} exist.
export CLT=$HOME/ohos-sdk/command-line-tools
export DEVECO_SDK_HOME=$CLT/sdk HOS_SDK_HOME=$CLT/sdk OHOS_SDK_HOME=$CLT/sdk
export OHPM_HOME=$CLT/ohpm NODE_HOME=$CLT/tool/node
$CLT/bin/ohpm -v && $CLT/bin/hvigorw -v && $CLT/bin/hdc -v

# 2.2 Flutter fork
git clone -b oh-3.35.7-dev https://gitcode.com/openharmony-tpc/flutter_flutter.git ~/flutter_ohos
#    A shallow clone has no tags, so `flutter` reports 0.0.0-unknown and pub refuses the SDK range.
#    Give HEAD a version tag and drop the cached version file:
git -C ~/flutter_ohos tag -f 3.35.8-ohos-0.0.1-canary1 HEAD
rm -f ~/flutter_ohos/bin/cache/flutter.version.json
~/flutter_ohos/bin/flutter --version      # → 3.35.8-ohos-0.0.1-canary1, Dart 3.9.2
```

Both of those are one-time steps per machine. `flutter doctor` should then list the HarmonyOS SDK and
`hdc`; `ohpm` is only reported missing until `$CLT/bin` is on `PATH`.

## 3. Device and signing

**3.1 Device**

Settings → About tablet → tap **Software version** 7 times → reboot → Settings → System →
**Developer options** → **USB debugging**. If `hdc list targets` stays empty while the device is
plugged in, the desktop cannot open the USB node (read-only `root:root`); either add a udev rule for
`12d1` or use **wireless debugging**:

```bash
hdc tconn <ip>:<port>      # the address the tablet shows in Developer options
hdc list targets -v        # → "<ip>:<port>  TCP  Connected"
```

**3.2 Certificate and profile (AppGallery Connect, no IDE needed)**

```bash
# key + request
keytool -genkeypair -alias hiddify -keyalg EC -groupname secp256r1 \
  -dname "C=DE, O=Hiddify, CN=Hiddify HarmonyOS Debug" \
  -keystore ~/hiddify-sign/hiddify.p12 -storetype PKCS12 -storepass "$PW" -keypass "$PW" -validity 3650
keytool -certreq -alias hiddify -keystore ~/hiddify-sign/hiddify.p12 \
  -storetype PKCS12 -storepass "$PW" -file ~/hiddify-sign/hiddify.csr
```

In AppGallery Connect: create a project → add the app with package name **`ai.bigt.hiddify`** →
*Certificates → New certificate → Debug*, upload the `.csr`, download the `.cer` →
*Profiles → Add → Debug*, pick the certificate, add the device udid
(`hdc shell bm get --udid`), download the `.p7b`.

Keep `hiddify.p12`, `hiddify-debug.cer`, `hiddify-debugDebug.p7b` and the password together; they are
the whole signing identity and they expire (renew the profile in AGC and re-sign, no rebuild needed).

## 4. Build

```bash
export PATH=$HOME/flutter_ohos/bin:$CLT/bin:$CLT/tool/node/bin:$PATH
cd hiddify-app

# 4.1 the app's packages (the range in pubspec accepts both this fork and stable Flutter)
flutter pub get

# 4.2 the VPN core, as a dlopen-able c-shared library, plus the NAPI module
GOROOT=$HOME/go1273-tlsdesc ./scripts/ohos/build_core_ohos.sh --napi

# 4.3 SQLite (nothing provides it for ohos; drift loads the bundled one)
OHOS_SDK=$DEVECO_SDK_HOME ./scripts/ohos/build_sqlite_ohos.sh

# 4.4 the HAP
flutter build hap --debug --target-platform ohos-arm64
# → ohos/entry/build/default/outputs/default/entry-default-unsigned.hap
```

`build_core_ohos.sh` fails on purpose if the core still carries a `R_AARCH64_TLS_TPREL64`
relocation — that is exactly the relocation HarmonyOS's musl refuses at `dlopen`, so it cannot
regress silently. Both scripts want the OHOS native SDK; they find it under `$OHOS_SDK/native`,
`$OHOS_SDK/linux/native` or `$OHOS_SDK/default/openharmony/native`.

The `ohos/` project is generated by `flutter create --platforms ohos` and the shell lives on top of
it; [ohos/README.md](ohos/README.md) explains which files are ours, and [docs/ohos/MODULE.md](docs/ohos/MODULE.md)
has the `module.json5` blocks to merge (`type: "vpn"` extension, permissions, NAPI build option).

## 5. The Go core, when you have to rebuild the toolchain

Stock Go emits **initial-exec TLS** for c-shared/c-archive builds, and HarmonyOS's musl refuses to
`dlopen` that (`initial-exec TLS resolves to dynamic definition`). The fix is TLSDESC, which the Go
PR above adds but which is not released. Build a patched Go 1.27.3:

```bash
# the patch, from the PR branch
git clone --depth 2 -b non-glibc https://github.com/jgowdy/go.git ~/go-pr
git -C ~/go-pr diff HEAD~1 HEAD > /tmp/tls.patch

# apply it to a real 1.27.3 tree and rebuild. Ask the module for its toolchain, so the auto-selected
# 1.27.3 is what gets patched rather than whatever `go` is on PATH:
GOROOT_1273=$(cd hiddify-core && GOTOOLCHAIN=auto go env GOROOT)
cp -r "$GOROOT_1273" ~/go1273-tlsdesc && chmod -R u+w ~/go1273-tlsdesc
cd ~/go1273-tlsdesc && patch -p1 --forward --fuzz=3 < /tmp/tls.patch
echo go1.27.3 > VERSION            # so go.mod's `go 1.27.3` and dependencies stay satisfied
cd src && GOROOT_BOOTSTRAP=$(dirname "$(dirname "$(command -v go)")") GOTOOLCHAIN=local ./make.bash
~/go1273-tlsdesc/bin/go version    # → go1.27.3

# check the result: TPREL must be 0 for the core to load on the device
llvm-readelf -r libhiddifycore.so | grep -c TPREL     # 0
llvm-readelf -r libhiddifycore.so | grep -c TLSDESC   # ≥ 1
```

`platform/ohos` also carries HarmonyOS-specific behaviour that the logs made necessary: the tun name
is supplied by the platform (`TUNGETIFF` is denied), the default interface comes from
`@ohos.net.connection` (Go cannot enumerate interfaces in the extension — netlink is denied), and the
tunnel is excluded from the app's own package. See [docs/ohos/PORT.md](docs/ohos/PORT.md) §5.

## 6. Sign and install

```bash
S=$CLT/sdk/default/openharmony/toolchains/lib
HAP=ohos/entry/build/default/outputs/default/entry-default-unsigned.hap

java -jar $S/hap-sign-tool.jar sign-app -mode localSign \
  -keystoreFile ~/hiddify-sign/hiddify.p12 -keyAlias hiddify \
  -keyPwd "$PW" -keystorePwd "$PW" \
  -appCertFile ~/hiddify-sign/hiddify-debug.cer \
  -profileFile ~/hiddify-sign/hiddify-debugDebug.p7b \
  -inFile "$HAP" -outFile ~/hiddify-signed.hap -signAlg SHA256withECDSA

hdc install -r ~/hiddify-signed.hap
hdc shell aa start -a EntryAbility -b ai.bigt.hiddify
hdc shell pidof ai.bigt.hiddify
```

`scripts/ohos/dev.sh` wraps the rest: `devices`, `install`, `start`, `stop`, `logs`, `vpn`, `net`,
`uninstall`. [docs/ohos/HDC.md](docs/ohos/HDC.md) covers the device side in more detail.

### Deploy script (HarmonyStore)

`./deploy.happ.sh` packages the same flow for CI/local use: it reads the version from
`pubspec.yaml`, patches `ohos/AppScope/app.json5` for the build, runs
`flutter build hap --debug|--release --no-codesign --target-platform ohos-arm64`, signs with
`~/hiddify-sign/` defaults (overridable via `KEYSTORE`, `KEY_ALIAS`, `KEY_PASSWORD`,
`STORE_PASSWORD`, `APP_CERT`, `PROFILE`), verifies with `hap-sign-tool`, writes the HAP, provenance
metadata and HarmonyStore manifest to `out/`, then imports it into `../harmonystore` with
`npm --prefix server run import:app`. Use `--no-publish` to stop after the manifest, `--skip-build`
to re-sign/reuse the existing unsigned HAP, `--harmonystore=DIR` for another store checkout, and
`--install` to `hdc install` + launch on the connected device. Native libraries
(`libhiddifycore.so`, `libhiddify_napi.so`, `libsqlite3.so`) must already be built in `ohos/`;
`--release` requires a clean tree at the tag `v5.9.18`-style version unless
`ALLOW_DIRTY_HAP=1` (local-only).

## 7. Verify it actually works

The meaningful check is a request made **by another app** (the browser), because the app's own
process owns the tunnel:

```
browser → https://ipinfo.io/json
{"ip":"43.162.83.138","city":"Santa Clara","country":"US", ...}
```

That address is one of the `s3.bigt.ai` nodes (`dai-vpn-us1002`); the home connection is a different,
local one. In the app itself the home screen should read **Connected** with a latency and
`dai-vpn-us1002 · VLESS · TCP · REALITY` in the outbound card.

Useful device-side checks:

```bash
hdc shell ifconfig | grep -A3 vpn-tun        # 172.19.0.1/30 UP RUNNING while connected
hdc shell cat /proc/net/route                # vpn-tun present
hdc shell hilog -x | grep -iE 'Hiddify/Tun|Hiddify/VpnExt'
# the core's own log, on the device:
hdc file recv /data/app/el2/100/base/ai.bigt.hiddify/haps/entry/files/support/data/box.log .
```

## 8. How it is put together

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
| `path_provider`, `package_info_plus`, `shared_preferences` | `PlatformShims.ets` answers the same channels |
| foreground service notification | `@ohos.notificationManager` (not wired yet) |

Repo layout: `ohos/` (generated project + shell), `hiddify-core/platform/ohos/` (Go platform
interface, inside the submodule), `scripts/ohos/`, `docs/ohos/` (plan, hdc workflow, module.json5
notes, the TLS write-up), `lib/core/db/sqlite_ohos.dart` (SQLite loader override).

## 9. Limitations

* **No always-on VPN, no boot start.** HarmonyOS stops the VPN when the process that started the
  extension exits, so the UI has to stay alive; there is no boot receiver to re-start it.
* **Per-app proxy is a package list**, not per-connection uid matching — there is no
  `getConnectionOwnerUid` equivalent.
* **Naive (cronet)** is not compiled in: Chromium's network stack has no ohos build
  (`with_naive_outbound` is dropped, the core's own `NAIVE=0`).
* **The core's own sockets can lose a race.** `protect(fd)` is a Promise, so a dial can leave before
  it lands and show a failed health check. The app package is excluded from the tunnel, which covers
  the normal path; a blocking hand-off is the next step.
* **Plugins without an ohos implementation** fall back to no-ops: `mobile_scanner`, `file_picker`,
  `battery_plus`, `app_links`, `in_app_review`.
* **Developer signing only.** A retail device installs HAPs signed with a Huawei-issued profile for
  its udid.

## 10. Troubleshooting

| symptom | cause |
|---|---|
| `hdc list targets` empty with USB debugging on | too-old `hdc`, or the USB node is not writable (udev) — use wireless debugging |
| `aa start` → `10106102` | the device is locked; developer mode refuses to unlock it for you |
| blank white screen | a startup channel had no answer (paths, package info, preferences) |
| `Unsupported platform: ohos` | `package:sqlite3` loader — see `lib/core/db/sqlite_ohos.dart` |
| `initial-exec TLS resolves to dynamic definition` | the core was built with stock Go; use the TLSDESC toolchain (§5) |
| `missing outbound options registry in context` | the core was started with a bare `context.Background()` |
| `no available network interface` | Go cannot enumerate interfaces in the extension; ArkTS reports them |
| `query tun name: permission denied` | `TUNGETIFF` is denied; the platform states the name |
| dial from `172.19.0.1` / connection reset | the core's sockets entered its own tunnel |
| UI stuck on "Disconnecting…" | a stop that never returned; the plugin races it with a timer |
| `hdc install` hangs while connected | the tunnel captures `hdc`; stop the app first (`aa force-stop`) |
| `No Hmos SDK found` | `HOS_SDK_HOME`/`DEVECO_SDK_HOME` not set, or the SDK lacks `hms` |

## 11. Keeping the other platforms building

Nothing in `lib/` may reference a fork-only symbol. `TargetPlatform.ohos` does not exist in stock
Flutter, so platform switches in shared code use `if`s (`lib/features/route_rules/notifier/rules_notifier.dart`)
and the vendored `third_party/accessibility_tools` uses a `default` arm. `environment.flutter` is a
range both SDKs satisfy; the exact version CI checks out lives on its own `# flutter-version:` line,
which the `Makefile` greps.

Checked with both toolchains: `flutter pub get`, `flutter analyze` (0 errors, 0 warnings) and
`flutter test` (549 passing) on Flutter 3.38.5 / Dart 3.10.4, and the same analysis clean on
`3.35.8-ohos` / Dart 3.9.2.

## 12. Publishing to AppGallery

Not just a build: Huawei restricts VPN/proxy distribution (the Chinese mainland requires a licence and
app filing), and this app's licence forbids store publication under a Hiddify-like name. The
step-by-step — release certificate and profile, the `.app` package AppGallery accepts, the listing —
is in [docs/ohos/PUBLISH.md](docs/ohos/PUBLISH.md).

## 13. References

* Plan, milestones and every wall hit: [docs/ohos/PORT.md](docs/ohos/PORT.md)
* Device workflow (`hdc`, signing, hilog): [docs/ohos/HDC.md](docs/ohos/HDC.md)
* `module.json5` / `app.json5` blocks: [docs/ohos/MODULE.md](docs/ohos/MODULE.md)
* Shell files and how they assemble: [ohos/README.md](ohos/README.md)
* VPN extension guide:
  `https://raw.githubusercontent.com/openharmony/docs/master/zh-cn/application-dev/network/net-vpnExtension.md`
* Flutter OHOS fork: `https://gitcode.com/openharmony-tpc/flutter_flutter`
* Upstream TLS limitation: `https://github.com/golang/go/issues/54805`
