# `module.json5` / `AppScope` additions for the VPN shell

`flutter create --platforms ohos` generates `ohos/` with a working `EntryAbility` and an empty
`module.json5`. These are the blocks that must be **merged into the generated files**; the scaffold
in `ohos/` does not replace them (see [README.md](../../ohos/README.md)).

Bundle name: use the same one as `android/app/build.gradle` (`applicationId`), currently
`ai.bigt.vpn` on this branch. It must match `bundleName` in `AppScope/app.json5` and the `want` the
app sends to `startVpnExtensionAbility`.

## `ohos/entry/src/main/module.json5`

```json5
{
  module: {
    name: 'entry',
    type: 'entry',
    // …

    // Everything the app needs. MANAGE_VPN is deliberately absent: it is a system-API permission
    // and requesting it makes the HAP fail to install.
    requestPermissions: [
      { name: 'ohos.permission.INTERNET' },
      { name: 'ohos.permission.GET_NETWORK_INFO' },
      { name: 'ohos.permission.KEEP_BACKGROUND_RUNNING' },
      {
        name: 'ohos.permission.CAMERA',
        reason: '$string:camera_reason',
        usedScene: { abilities: ['EntryAbility'], when: 'inuse' },
      },
    ],

    abilities: [
      {
        name: 'EntryAbility',
        srcEntry: './ets/entryability/EntryAbility.ets',
        exportName: 'EntryAbility',
        // deep links (hiddify:// / bigt://): keep in sync with app_links on the Dart side
        skills: [
          {
            entities: ['entity.system.browsable'],
            actions: ['ohos.want.action.viewData'],
            uris: [{ scheme: 'hiddify' }, { scheme: 'bigt' }],
          },
        ],
        // …
      },
    ],

    extensionAbilities: [
      {
        name: 'HiddifyVpnExtAbility',
        srcEntry: './ets/vpnext/HiddifyVpnExtensionAbility.ets',
        // the VPN type: if DevEco does not accept it, add "vpn" to the type enum in
        // <sdk>/toolchains/modulecheck/module.json and restart the IDE (known tooling gap)
        type: 'vpn',
        exported: false,
      },
    ],
  },
}
```

Notes:

* `type: 'vpn'` is what makes `startVpnExtensionAbility` able to find us. Without it the call is
  refused, and no permission change fixes that.
* The extension lives in the **entry** module so it shares the HAP's `libs/arm64-v8a` — the core
  `.so` must be loadable from the extension process (spike 2 in the plan).
* `exported: false`: only our app starts the extension.

## `ohos/AppScope/app.json5`

```json5
{
  app: {
    bundleName: 'ai.bigt.vpn',
    vendor: 'hiddify',
    versionCode: 50918,      // keep in step with pubspec.yaml "version: 5.9.18+50918"
    versionName: '5.9.18',
    icon: '$media:app_icon',
    label: '$string:app_name',
  },
}
```

## `ohos/build-profile.json5`

The one thing to watch is the ABI filter — HarmonyOS NEXT phones are `arm64-v8a` only:

```json5
{
  app: {
    signingConfigs: [],   // filled by DevEco's automatic signing; never committed
    products: [
      {
        name: 'default',
        signingConfig: 'default',
        compatibleSdkVersion: '5.0.0(12)',
        runtimeOS: 'HarmonyOS',
      },
    ],
  },
  modules: [
    { name: 'entry', srcPath: './entry', targets: [{ name: 'default', applyToProducts: ['default'] }] },
  ],
}
```

## Resource strings the code references

`ohos/entry/src/main/resources/base/element/string.json`:

```json
{
  "string": [
    { "name": "app_name", "value": "Hiddify" },
    { "name": "camera_reason", "value": "Scan QR codes to add a profile" },
    { "name": "vpn_notification_title", "value": "Hiddify is connected" },
    { "name": "vpn_notification_connecting", "value": "Connecting…" },
    { "name": "vpn_notification_stopped", "value": "Disconnected" }
  ]
}
```

## NAPI module registration (for `libhiddify_napi.so`)

`ohos/entry/src/main/module.json5` does **not** need anything for NAPI; the library is plain
`libs/arm64-v8a/libhiddify_napi.so` plus its `.d.ts` under `src/main/cpp/types/`, and ArkTS imports
it with `import hiddify from 'libhiddify_napi.so'`. CMake is wired from
`entry/build-profile.json5`:

```json5
{
  module: {
    name: 'entry',
    // …
    buildOption: {
      externalNativeOptions: {
        path: './src/main/cpp/CMakeLists.txt',
        arguments: '',
        cppFlags: '',
      },
      nativeLib: { filter: { selects: [{ name: 'arm64-v8a' }] } },
    },
  },
}
```
