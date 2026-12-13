# Publishing to AppGallery

Two things gate a store release, and neither is technical. Read them first; the step-by-step is
below.

## 1. Huawei's rules for VPN/proxy apps

* **Chinese mainland**: distributing a VPN/proxy app needs a licence from the regulator (工信部) and
  the app filing (备案) that every mainland app needs. Without them the app cannot be listed there —
  this is not a review preference, it is a licensing regime. Do not select the mainland in the
  release regions unless you hold those.
* **Elsewhere**: AppGallery reviews network-tunnel apps strictly, and an app whose advertised value
  is reaching blocked services or changing country is routinely rejected. Read the current
  *AppGallery Review Guidelines* before spending time on assets, and never submit a build whose
  listed function differs from what it does — §4.4 of the guidelines forbids concealing function,
  and the consequences reach the developer account.

The port in this repo was verified by sideloading a debug-signed HAP; that path works today without
the store. Publishing is a commercial/regulatory decision, not a `hdc install`.

## 2. The licence this app is under

`LICENSE.md` is GPLv3 **plus additional conditions**, and three of them touch a store release:

| condition | what it means here |
|---|---|
| 1. source availability | the source must be published as a **fork of `hiddify/hiddify-app`** and kept up to date with every release |
| 2. automated release | releases must be produced by **GitHub Actions**, not from a laptop |
| 5. naming | the app may **not be published on any store under a name or UI that resembles Hiddify** (`Hiddify`, `Hidy*`, `Hiddy*`, `*Ify`, …) |
| 6. non-commercial | no selling or advertising without written consent |
| 7. share-alike | your changes stay under the same licence |

So before an AppGallery listing: rename the app and its UI (the bundle already says `ai.bigt.hiddify`
and the Android applicationId `ai.bigt.vpn`, but the HarmonyOS label and the in-app name are still
"Hiddify"), keep the fork relationship visible, and build the store package in CI.

---

## 3. What the repository still needs

| item | where | now |
|---|---|---|
| version | `ohos/AppScope/app.json5` | `versionCode: 1000000`, `versionName: 1.0.0` — every upload must raise the code |
| release signing | `ohos/build-profile.json5` → `app.signingConfigs` | empty; the product points at `"default"` |
| permissions | `ohos/entry/src/main/module.json5` | `INTERNET`, `GET_NETWORK_INFO`, `KEEP_BACKGROUND_RUNNING` — all normal, no `reason` needed. A later `CAMERA` (QR) needs a localized `reason` |
| privacy policy URL | AGC listing | required; the app talks to `s3.bigt.ai`, `bigt.ai` and `raw.githubusercontent.com` |
| name/UI | `AppScope/resources/base/element/string.json` (`app_name`), in-app title | still Hiddify — see §2 |

Set the version from `pubspec.yaml` so the two cannot drift:

```bash
v=$(sed -n 's/^version: *\([0-9.]*\)+\([0-9]*\).*/\1 \2/p' pubspec.yaml)
# versionName $v[1], versionCode $v[2]  →  ohos/AppScope/app.json5
```

## 4. Release signing (certificate and profile, both *Release*)

A debug certificate/profile cannot be uploaded — the package fails parsing with
**error 999 (wrong profile type)**; a certificate that differs from the profile's is **1001**, an
expired one **1002**.

In AppGallery Connect, on the app you already have (`ai.bigt.hiddify`, App ID
`6917624364448487347`):

1. **Certificates, app IDs, and profiles → Certificates → New certificate**, type **Release**, upload
   the CSR (same `keytool -genkeypair -keyalg EC -groupname secp256r1` flow as the debug one), download
   the `.cer`.
2. **→ Profiles → Add**, type **Release**, pick that certificate and the app; no device udid is
   needed for a release profile. Download the `.p7b`.
3. Put the release material in `ohos/build-profile.json5` (never commit it — use CI secrets):

```json5
{
  "app": {
    "signingConfigs": [{
      "name": "release",
      "type": "HarmonyOS",
      "material": {
        "storeFile": "<path>/release.p12",
        "storePassword": "<from CI secret>",
        "keyAlias": "<alias>",
        "keyPassword": "<from CI secret>",
        "certpath": "<path>/release.cer",
        "profile": "<path>/release.p7b",
        "signAlg": "SHA256withECDSA"
      }
    }],
    "products": [{ "name": "default", "signingConfig": "release", /* … */ }]
  }
}
```

## 5. Build the package AppGallery accepts

AppGallery takes the **App Pack (`.app`)**, not a HAP. The HAP is a module inside it.

```bash
export PATH=$HOME/flutter_ohos/bin:$CLT/bin:$CLT/tool/node/bin:$PATH
export DEVECO_SDK_HOME=$CLT/sdk HOS_SDK_HOME=$CLT/sdk OHOS_SDK_HOME=$CLT/sdk
export OHPM_HOME=$CLT/ohpm NODE_HOME=$CLT/tool/node

flutter build hap --release --target-platform ohos-arm64     # Dart AOT + flutter assets into the module
cd ohos && hvigorw assembleApp -p product=default -p buildMode=release --no-daemon
# → ohos/entry/build/default/outputs/default/entry-default-signed.app
```

Check the package before uploading — bundle name, version code, and the release profile:

```bash
unzip -p entry-default-signed.app pack.info | python3 -m json.tool | head -30
# bundleName must be ai.bigt.hiddify, versionCode above the last uploaded one,
# and "type": "release" in the signature block
```

`flutter build hap --release` also strips the dev-only bits: no `driver` extension, no
`accessibility_tools` overlay, and Sentry uploads symbols if `SENTRY_AUTH_TOKEN` is set.

## 6. In AppGallery Connect

On the app record (the link in the request points at its *Profiles* page):

1. **Package management** → upload the `.app` → wait for *Parse successful*.
2. **App information**: name, icon, category (network tools), tags, contact.
3. **Localized information**: description, what's new, screenshots (phone + tablet, 3–8), feature
   graphic. The tablet matters here — the app was verified on a MatePad.
4. **Privacy**: privacy policy URL, the data-safety declaration (`s3.bigt.ai` subscription fetch,
   crash reports if Sentry is enabled, no account, no ads).
5. **Content rating** questionnaire → age rating.
6. **Countries/regions** → exclude Chinese mainland unless licensed (§1).
7. **Pricing**: free (the licence forbids selling).
8. **Submit for review**.

Review questions to expect, and the only honest answers: what the tunnel does, why it needs
`vpn.extension`, where traffic goes (the `s3.bigt.ai` nodes), and who operates them. If the app is
rejected, that is the store's decision — do not resubmit with a disguised description.

## 7. What still works without the store

Debug-signed sideloading, as used through this port: `scripts/ohos/dev.sh install` with a profile
bound to the device udid. That is how this app runs on the tablet today, and it needs no review — only
a certificate that expires and gets renewed.
