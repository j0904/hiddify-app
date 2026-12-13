# Getting the build onto the phone (`hdc`)

`hdc` (HarmonyOS Device Connector) is the `adb` of HarmonyOS. It comes with the DevEco Studio
command-line tools or the standalone `hdc` in the SDK's `toolchains/`.

```bash
# where it usually lives after installing DevEco / command-line tools
export PATH="$HOME/ohos-sdk/sdk/toolchains:$PATH"   # what is installed on this machine
hdc -v
```

If `hdc list targets` prints `[Empty]` while the phone is plugged in, the phone is in
photo/file-transfer USB mode (`lsusb` shows Imaging/Mass Storage interfaces) — no HDC endpoint
exists until **USB debugging** is on in Developer options.

After USB debugging is on, the tablet/phone re-enumerates with `idProduct 0x5000` and a
Vendor Specific interface. **A too-old `hdc` then still prints `[Empty]`, with no error and no
warning** — it does not recognise that product id. Observed here: `hdc` 3.1.0b (OpenHarmony 5.0 SDK)
against a HarmonyOS 7.0 device. Use the `hdc` that ships with the SDK matching the device's major
version (7.0-Release SDK for HarmonyOS 7); check with:

```bash
lsusb -d 12d1: -v | grep -E 'idProduct|iProduct'   # 0x5000 + "HDC Device" = endpoint is there
hdc -v                                             # must be recent enough for the ROM
```


## 1. One-time device setup

On the phone:

1. Settings → About phone → tap **Version number** 7 times → developer mode on.
2. Settings → System & updates → Developer options → **USB debugging** on.
3. Connect USB, accept the "Allow debugging" prompt (the dialog shows the host key).

```bash
hdc list targets                 # expect the udid, not "Empty"
hdc shell param get const.product.model
hdc shell bm get --udid          # this udid goes into the signing profile
```

If `list targets` stays empty: `hdc kill -r`, replug, and check `hdc list targets -v`.

## 2. Signing (unavoidable, and it is per-device)

An unsigned `.hap` cannot be installed. Two ways, both need a Huawei account:

**DevEco Studio** — open `ohos/`, *File → Project Structure → Signing Configs → Automatically
generate signature* (logs in, registers the device udid, writes the debug `.p12`/`.cer`/`.p7b` into
`~/.ohos/config` and puts them in `build-profile.json5`). Then *Build → Build Hap(s)*.

**Command line** — with a debug profile already generated:

```bash
hap-sign-tool.jar sign-app \
  -mode localSign -keyAlias "$ALIAS" -keyPwd "$KEYPWD" \
  -appCertFile debug.cer -profileFile debug.p7b -keystoreFile debug.p12 \
  -keystorePwd "$STOREPWD" -signAlg SHA256withECDSA \
  -inFile entry-default-unsigned.hap -outFile entry-default-signed.hap
```

Never commit the `.p12`/`.cer`/`.p7b` (already covered by `.gitignore`'s `*.p12`, `*.cer`).

## 3. Build and install

```bash
export PATH=$HOME/flutter_flutter/bin:$PATH      # the OpenHarmony fork, not upstream flutter
flutter build hap --debug --target-platform ohos-arm64
# → ohos/entry/build/default/outputs/default/entry-default-signed.hap

hdc install -r ohos/entry/build/default/outputs/default/entry-default-signed.hap
hdc shell aa start -a EntryAbility -b ai.hiddify  # bundle name once chosen
hdc shell aa force-stop ai.hiddify
```

`flutter run` on a connected device works too (`flutter devices` should list `… • ohos-arm64 • Ohos
OpenHarmony-…`) and gives hot reload.

## 4. Logs

```bash
hdc hilog | grep -iE 'hiddify|flutter|vpn'
hdc shell hilog -r                      # clear
hdc hilog -b D -T 'HiddifyVpn'          # filter by tag, debug level
```

Native/core stderr is not in hilog: the core writes `stderr.log` in its working dir, which the app
shows in the log screen. For a crash, `hdc shell ls /data/log/faultlog/faultlogger/` (needs root or
a debug build).

## 5. Inspect / poke the install

```bash
hdc shell bm dump -n ai.hiddify                 # bundle info, abilities, extensionAbilities
hdc shell aa dump -a                            # running abilities
hdc shell hidumper -s WindowManagerService -a '-a'   # windows
hdc file recv /data/app/el2/100/base/ai.hiddify/haps/entry/files/ .  # app private files (debug builds)
hdc shell kill -9 $(hdc shell pidof ai.hiddify)
```

## 6. VPN-specific checks

```bash
# is the extension registered?
hdc shell bm dump -n ai.hiddify | grep -A5 extensionAbilities

# did the system start it?
hdc hilog | grep -iE 'VpnExt|vpn-tun|createVpnConnection'

# is there a vpn-tun interface while connected?
hdc shell ifconfig | grep -A3 vpn-tun
```

If `startVpnExtensionAbility` is rejected with `801`/permission errors, the `type: "vpn"` entry is
missing from `module.json5` (see `docs/ohos/MODULE.md`) — not a missing permission.

The trust dialog appears once per install+user; denying it makes every later start fail until the
app is uninstalled/reinstalled.

## 7. Things that will save hours

* **Uninstall between signing changes.** A HAP signed with a different certificate than the
  installed one is refused unless `-r` is dropped and the old app removed first.
* **Only one VPN at a time.** If a different VPN app is connected, `startVpnExtensionAbility`
  fails; stop it first.
* **The tunnel dies with the UI process.** After `hdc shell aa force-stop`, expect *disconnected*;
  if the UI says otherwise, that is the reconciliation bug from the plan, not a device quirk.
* `hdc` has no port forwarding for loopback — and none is needed: the app and the extension talk
  over `127.0.0.1` inside the device.
