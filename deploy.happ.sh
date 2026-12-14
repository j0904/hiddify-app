#!/bin/bash
# deploy.happ.sh — build, sign and publish the Hiddify HarmonyOS HAP.
#
# Analog of the wallet repo's deploy.happ.sh for the Flutter/ArkTS HarmonyOS
# port in ohos/. Builds with the OpenHarmony Flutter fork, signs with
# hap-sign-tool, verifies the bundle/version/signature, writes the signed HAP,
# build metadata and a HarmonyStore manifest to out/, then imports the manifest
# into the sibling HarmonyStore (../harmonystore) unless --no-publish is given.
# HarmonyStore's import:app uploads to S3 when server/.env has S3 configured,
# otherwise it stores locally under server/data/packages.
#
#   ./deploy.happ.sh                          # preview debug HAP + store import
#   ./deploy.happ.sh --release                # release-mode HAP (clean tagged HEAD)
#   ./deploy.happ.sh --env=production --release
#   ./deploy.happ.sh --skip-build             # reuse existing unsigned HAP
#   ./deploy.happ.sh --no-publish             # build/sign/verify/manifest only
#   ./deploy.happ.sh --harmonystore=../path   # different HarmonyStore checkout
#   ./deploy.happ.sh --install                # also hdc install + launch
#
# Env:
#   APP_ENV          channel baked into artifact/metadata (default preview)
#   BUILD_TYPE       debug|release (default debug)
#   APP_VERSION      override versionName (default pubspec.yaml version name)
#   APP_VERSION_CODE override versionCode (default pubspec.yaml build number)
#   OUT_DIR          local artifact dir (default ./out)
#   FLUTTER          Flutter-ohos executable (default ~/flutter_ohos/bin/flutter)
#   CLT              HarmonyOS command-line tools root
#                    (default ~/ohos-sdk/hmos26/command-line-tools)
#   HVIGORW          hvigor wrapper (default ~/.local/bin/hvigorw when working,
#                    else $CLT/bin/hvigorw)
#   HC               hdc binary (default ~/ohos-sdk/sdk/toolchains/hdc)
#   BUNDLE           HarmonyOS bundleName (default ai.bigt.hiddify)
#   ABILITY          entry ability (default EntryAbility)
#   SIGN_DIR         local signing directory (default ~/hiddify-sign)
#   KEYSTORE         .p12 keystore (default $SIGN_DIR/hiddify.p12)
#   KEY_ALIAS        key alias (default hiddify)
#   KEY_PASSWORD     key password (default contents of $SIGN_DIR/pw.txt)
#   STORE_PASSWORD   keystore password (default $KEY_PASSWORD)
#   APP_CERT         AGC debug certificate (default $SIGN_DIR/hiddify-debug.cer)
#   PROFILE          AGC debug provisioning profile (default
#                    $SIGN_DIR/hiddify-debugDebug.p7b)
#   HARMONYSTORE_DIR HarmonyStore checkout (default ../harmonystore)
#   HARMONYSTORE_APP_ID  catalog app id (default hiddify)
#   HARMONYSTORE_NAME / _SUMMARY / _DESCRIPTION / _DEVELOPER / _CATEGORY
#                    catalog metadata overrides
#   CHANGELOG        release notes stored with the HarmonyStore version
#   MIN_API_LEVEL    minApiLevel in the store manifest (default 12)
#   FEATURED         true to feature the app in the store (default true)
#   STORE_ICON_SRC   icon source (default ./web/icon.png, else the HAP app icon)
#   ALLOW_DIRTY_HAP  1 allows a dirty release-mode build, local-only (never published)
#
# Native libraries are expected to be built already in
# ohos/entry/src/main/cpp/third_party and ohos/entry/src/main/libs/arm64-v8a;
# see docs/ohos/PORT.md / harmonyos.md for build_core_ohos.sh and
# build_sqlite_ohos.sh.
#
# Release builds require a clean tree at the tag v$APP_VERSION (the Hiddify
# version comes from pubspec.yaml "version: X.Y.Z+CODE"); tags are only
# required for --release.
set -euo pipefail

# Builds, signing and uploads must never stop for a keypress.
exec </dev/null

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

APP_ENV="${APP_ENV:-preview}"
BUILD_TYPE="${BUILD_TYPE:-debug}"
OUT_DIR="${OUT_DIR:-$ROOT/out}"
FLUTTER="${FLUTTER:-$HOME/flutter_ohos/bin/flutter}"
CLT="${CLT:-$HOME/ohos-sdk/hmos26/command-line-tools}"
HC="${HC:-$HOME/ohos-sdk/sdk/toolchains/hdc}"
OHOS_DIR="${OHOS_DIR:-$ROOT/ohos}"
BUNDLE="${BUNDLE:-ai.bigt.hiddify}"
ABILITY="${ABILITY:-EntryAbility}"
SIGN_DIR="${SIGN_DIR:-$HOME/hiddify-sign}"
HARMONYSTORE_DIR="${HARMONYSTORE_DIR:-$ROOT/../harmonystore}"
STORE_APP_ID="${HARMONYSTORE_APP_ID:-hiddify}"

SKIP_BUILD=0
PUBLISH=1
INSTALL=0

for a in "$@"; do
  case "$a" in
    --release) BUILD_TYPE=release ;;
    --env=*) APP_ENV="${a#--env=}" ;;
    --skip-build) SKIP_BUILD=1 ;;
    --no-publish) PUBLISH=0 ;;
    --publish) PUBLISH=1 ;;
    --harmonystore=*) HARMONYSTORE_DIR="${a#--harmonystore=}" ;;
    --install) INSTALL=1 ;;
    --help|-h) sed -n '2,/^set -euo pipefail/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "unknown arg: $a" >&2; exit 1 ;;
  esac
done

case "$BUILD_TYPE" in
  debug|release) ;;
  *) echo "BUILD_TYPE must be debug or release (got $BUILD_TYPE)" >&2; exit 1 ;;
esac

# Version comes from pubspec.yaml ("version: 5.9.18+50918"), the source of
# truth Flutter also bakes into the app. Explicit overrides must still be sane.
read -r PUB_VERSION PUB_VERSION_CODE < <(node -e '
const fs = require("fs");
const text = fs.readFileSync("pubspec.yaml", "utf8");
const m = text.match(/^version:\s*([0-9A-Za-z][0-9A-Za-z._+-]*?)\+([0-9]+)\s*(?:#.*)?$/m);
if (!m) {
  console.error("pubspec.yaml has no \"version: X.Y.Z+CODE\" line");
  process.exit(1);
}
console.log(`${m[1]} ${m[2]}`);
')
VERSION="${APP_VERSION:-$PUB_VERSION}"
VERSION_CODE="${APP_VERSION_CODE:-$PUB_VERSION_CODE}"
case "$VERSION" in
  *[!0-9A-Za-z._+-]*|'') echo "invalid versionName: $VERSION" >&2; exit 1 ;;
esac
case "$VERSION_CODE" in
  ''|*[!0-9]*) echo "invalid versionCode: $VERSION_CODE" >&2; exit 1 ;;
esac
[ "$VERSION_CODE" -gt 0 ] && [ "$VERSION_CODE" -le 2147483647 ] || {
  echo "versionCode out of range: $VERSION_CODE" >&2; exit 1
}

SOURCE_COMMIT="$(git rev-parse HEAD)"
SOURCE_DIRTY=0
[ -n "$(git status --porcelain)" ] && SOURCE_DIRTY=1
LOCAL_ONLY=0
if [ "$BUILD_TYPE" = "release" ]; then
  TAG_REF="refs/tags/v$VERSION^{commit}"
  if ! TAG_COMMIT="$(git rev-parse -q --verify "$TAG_REF" 2>/dev/null)"; then
    echo "refusing a release HAP: v$VERSION is not a tag (HEAD is $SOURCE_COMMIT)" >&2
    echo "    tag it first:  git tag -a v$VERSION -m \"Hiddify $VERSION\" && git push origin v$VERSION" >&2
    exit 1
  fi
  if [ "$TAG_COMMIT" != "$SOURCE_COMMIT" ]; then
    echo "refusing a release HAP: tag v$VERSION points at $TAG_COMMIT, HEAD is $SOURCE_COMMIT" >&2
    echo "    build the tagged commit (git checkout v$VERSION) or tag HEAD first" >&2
    exit 1
  fi
  if [ "$SOURCE_DIRTY" -eq 1 ]; then
    if [ "${ALLOW_DIRTY_HAP:-0}" != "1" ]; then
      echo "refusing a release HAP from a dirty tree — commit it, or set ALLOW_DIRTY_HAP=1 for a LOCAL-ONLY build" >&2
      exit 1
    fi
    LOCAL_ONLY=1
    echo "WARNING: dirty tree accepted with ALLOW_DIRTY_HAP=1 — this build will not be published" >&2
  fi
fi

KEYSTORE="${KEYSTORE:-$SIGN_DIR/hiddify.p12}"
KEY_ALIAS="${KEY_ALIAS:-hiddify}"
APP_CERT="${APP_CERT:-$SIGN_DIR/hiddify-debug.cer}"
PROFILE="${PROFILE:-}"
if [ -z "$PROFILE" ]; then
  for f in "$SIGN_DIR/hiddify-debugDebug.p7b" "$SIGN_DIR/debug.p7b"; do
    if [ -f "$f" ]; then PROFILE="$f"; break; fi
  done
  PROFILE="${PROFILE:-$SIGN_DIR/hiddify-debugDebug.p7b}"
fi
if [ -z "${KEY_PASSWORD:-}" ] && [ -f "$SIGN_DIR/pw.txt" ]; then
  KEY_PASSWORD="$(tr -d '\r\n' < "$SIGN_DIR/pw.txt")"
fi
STORE_PASSWORD="${STORE_PASSWORD:-${KEY_PASSWORD:-}}"

for var in KEYSTORE KEY_ALIAS KEY_PASSWORD STORE_PASSWORD APP_CERT PROFILE; do
  [ -n "${!var:-}" ] || { echo "missing $var (see header or $SIGN_DIR)" >&2; exit 1; }
done
for file in "$KEYSTORE" "$APP_CERT" "$PROFILE"; do
  [ -f "$file" ] || { echo "not found: $file" >&2; exit 1; }
done
SIGN_TOOL="$CLT/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar"
[ -f "$SIGN_TOOL" ] || { echo "missing hap-sign-tool: $SIGN_TOOL (set CLT)" >&2; exit 1; }

# Prefer an explicit HVIGORW, then the newer hvigor shim in ~/.local/bin (the
# CLT bundled with HarmonyOS 26.0.0 ships hvigor 6.26.4, which rejects the
# 26.0.1 SDK/compileSdkVersion this project uses), then the CLT wrapper.
HVIGORW="${HVIGORW:-}"
if [ -z "$HVIGORW" ]; then
  if [ -x "$HOME/.local/bin/hvigorw" ] && "$HOME/.local/bin/hvigorw" --version >/dev/null 2>&1; then
    HVIGORW="$HOME/.local/bin/hvigorw"
  elif [ -x "$CLT/bin/hvigorw" ]; then
    HVIGORW="$CLT/bin/hvigorw"
  else
    echo "missing hvigorw (set HVIGORW or CLT)" >&2
    exit 1
  fi
fi
[ -x "$HVIGORW" ] || { echo "hvigorw is not executable: $HVIGORW" >&2; exit 1; }
[ -x "$FLUTTER" ] || { echo "Flutter-ohos not found: $FLUTTER (set FLUTTER)" >&2; exit 1; }

mkdir -p "$OUT_DIR"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/hiddify-happ.XXXXXX")"
APP_JSON="$OHOS_DIR/AppScope/app.json5"
APP_JSON_BACKUP="$TMP_DIR/app.json5"
LOCAL_PROPS="$OHOS_DIR/local.properties"
cleanup() {
  if [ -f "$APP_JSON_BACKUP" ]; then
    cp -p "$APP_JSON_BACKUP" "$APP_JSON"
    rm -f "$APP_JSON_BACKUP"
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

restore_app_json() {
  if [ -f "$APP_JSON_BACKUP" ]; then
    cp -p "$APP_JSON_BACKUP" "$APP_JSON"
    rm -f "$APP_JSON_BACKUP"
  fi
}

if [ "$SKIP_BUILD" -eq 0 ]; then
  for f in \
    "$OHOS_DIR/entry/src/main/libs/arm64-v8a/libhiddify_napi.so" \
    "$OHOS_DIR/entry/src/main/cpp/third_party/libsqlite3.so" \
    "$OHOS_DIR/entry/src/main/cpp/third_party/libhiddifycore.so"; do
    [ -f "$f" ] || {
      echo "missing native library: $f" >&2
      echo "    run ./scripts/ohos/build_core_ohos.sh --napi and ./scripts/ohos/build_sqlite_ohos.sh first" >&2
      exit 1
    }
  done

  cp -p "$APP_JSON" "$APP_JSON_BACKUP"
  APP_VERSION_NAME="$VERSION" APP_VERSION_CODE="$VERSION_CODE" node - "$APP_JSON" <<'NODE'
const fs = require('fs');
const file = process.argv[2];
let text = fs.readFileSync(file, 'utf8');
const name = process.env.APP_VERSION_NAME;
const code = Number(process.env.APP_VERSION_CODE);
text = text.replace(/("versionCode"\s*:\s*)\d+/, `$1${code}`);
text = text.replace(/("versionName"\s*:\s*")[^"]*(")/, `$1${name}$2`);
fs.writeFileSync(file, text);
NODE
  if [ -f "$LOCAL_PROPS" ]; then
    node - "$LOCAL_PROPS" "$VERSION" "$VERSION_CODE" <<'NODE'
const fs = require('fs');
const [file, name, code] = process.argv.slice(2);
let text = fs.readFileSync(file, 'utf8');
const set = (key, value) => {
  const re = new RegExp(`^${key}=.*$`, 'm');
  text = re.test(text) ? text.replace(re, `${key}=${value}`) : `${text.trimEnd()}\n${key}=${value}\n`;
};
set('flutter.versionName', name);
set('flutter.versionCode', code);
fs.writeFileSync(file, text);
NODE
  fi

  export DEVECO_SDK_HOME="$CLT/sdk" HOS_SDK_HOME="$CLT/sdk" OHOS_SDK_HOME="$CLT/sdk"
  mkdir -p "$TMP_DIR/bin"
  ln -sf "$HVIGORW" "$TMP_DIR/bin/hvigorw"
  export PATH="$TMP_DIR/bin:$(dirname "$FLUTTER"):$HOME/.local/bin:$CLT/bin:$CLT/tool/node/bin:$PATH"

  echo "Building $BUNDLE $VERSION ($VERSION_CODE), buildMode=$BUILD_TYPE…"
  FLUTTER_BUILD_FLAG="--$BUILD_TYPE"
  ( cd "$ROOT" && "$FLUTTER" build hap "$FLUTTER_BUILD_FLAG" --no-codesign --target-platform ohos-arm64 )
  restore_app_json
fi

UNSIGNED_HAP="$OHOS_DIR/entry/build/default/outputs/default/entry-default-unsigned.hap"
SIGNED_HAP="$OHOS_DIR/entry/build/default/outputs/default/entry-default-signed.hap"
[ -f "$UNSIGNED_HAP" ] || { echo "missing built artifact $UNSIGNED_HAP (run without --skip-build first)" >&2; exit 1; }

rm -f "$SIGNED_HAP"
java -jar "$SIGN_TOOL" sign-app -mode localSign \
  -keystoreFile "$KEYSTORE" -keyAlias "$KEY_ALIAS" \
  -keyPwd "$KEY_PASSWORD" -keystorePwd "$STORE_PASSWORD" \
  -appCertFile "$APP_CERT" -profileFile "$PROFILE" \
  -inFile "$UNSIGNED_HAP" -outFile "$SIGNED_HAP" -signAlg SHA256withECDSA

# Verify the signature and embedded bundle/version before publishing.
java -jar "$SIGN_TOOL" verify-app -inFile "$SIGNED_HAP" \
  -outCertChain "$TMP_DIR/cert-chain.cer" -outProfile "$TMP_DIR/profile.p7b" >/dev/null
PACK_INFO="$(unzip -p "$SIGNED_HAP" pack.info)"
EMBEDDED="$(printf '%s' "$PACK_INFO" | node -e '
const fs = require("fs");
const pack = JSON.parse(fs.readFileSync(0, "utf8"));
const app = pack.summary && pack.summary.app;
if (!app) throw new Error("pack.info has no summary.app");
console.log(`${app.bundleName} ${app.version.code} ${app.version.name}`);
')"
[ "$EMBEDDED" = "$BUNDLE $VERSION_CODE $VERSION" ] || {
  echo "refusing: embedded HAP version '$EMBEDDED' != expected '$BUNDLE $VERSION_CODE $VERSION'" >&2
  exit 1
}

NAME="hiddify-$APP_ENV-$BUILD_TYPE-$VERSION.hap"
OUT_HAP="$OUT_DIR/$NAME"
cp -f "$SIGNED_HAP" "$OUT_HAP"
SHA="$(sha256sum "$OUT_HAP" | awk '{print $1}')"
echo "$SHA  $OUT_HAP"

# Provenance record, analogous to out/apk-build.json for the wallet.
SOURCE_COMMIT="$SOURCE_COMMIT" SOURCE_DIRTY="$SOURCE_DIRTY" VERSION="$VERSION" \
  VERSION_CODE="$VERSION_CODE" BUILD_TYPE="$BUILD_TYPE" APP_ENV="$APP_ENV" \
  BUNDLE="$BUNDLE" HAP="$NAME" SHA="$SHA" META="$OUT_DIR/hap-build.json" node -e '
const fs = require("fs");
const e = process.env;
fs.writeFileSync(e.META, JSON.stringify({
  sourceCommit: e.SOURCE_COMMIT,
  sourceDirty: e.SOURCE_DIRTY === "1",
  versionName: e.VERSION,
  versionCode: Number(e.VERSION_CODE),
  buildType: e.BUILD_TYPE,
  appEnv: e.APP_ENV,
  bundleName: e.BUNDLE,
  hap: e.HAP,
  sha256: e.SHA,
  builtAt: new Date().toISOString()
}, null, 2) + "\n");
'

if [ "$LOCAL_ONLY" -eq 1 ]; then
  echo "local-only build: $OUT_HAP (not published; ALLOW_DIRTY_HAP=1 never publishes)" >&2
  exit 0
fi

# HarmonyStore manifest. Generated even with --no-publish so it can be
# imported later with:
#   npm --prefix ../harmonystore/server run import:app -- <manifest>
ICON_SRC="${STORE_ICON_SRC:-$ROOT/web/icon.png}"
[ -f "$ICON_SRC" ] || ICON_SRC="$OHOS_DIR/AppScope/resources/base/media/app_icon.png"
STORE_ICON="hiddify-app-icon.png"
cp -f "$ICON_SRC" "$OUT_DIR/$STORE_ICON"
MANIFEST="$OUT_DIR/harmonystore-$STORE_APP_ID-$VERSION.json"
DEFAULT_DESC="Hiddify is a free, open-source multi-platform proxy client built on sing-box. On HarmonyOS it imports subscription profiles and runs VLESS/REALITY-style outbounds through a VPN extension.

Features:
- Subscription and profile management
- Latency-based proxy selection
- Per-app routing controls
- Connection logs and diagnostics

This catalog entry points at the HarmonyOS $VERSION $BUILD_TYPE build signed for the test device with the debug profile; production distribution requires an AppGallery release profile."
STORE_MANIFEST="$MANIFEST" STORE_APP_ID="$STORE_APP_ID" \
  STORE_NAME="${HARMONYSTORE_NAME:-Hiddify}" \
  STORE_SUMMARY="${HARMONYSTORE_SUMMARY:-Open-source proxy client with subscription profiles and a HarmonyOS VPN extension.}" \
  STORE_DESCRIPTION="${HARMONYSTORE_DESCRIPTION:-$DEFAULT_DESC}" \
  STORE_DEVELOPER="${HARMONYSTORE_DEVELOPER:-Hiddify}" \
  STORE_CATEGORY="${HARMONYSTORE_CATEGORY:-Network & Security}" \
  STORE_PACKAGE="$BUNDLE" STORE_ICON_FILE="./$STORE_ICON" \
  STORE_HAP_FILE="./$NAME" STORE_FILENAME="$STORE_APP_ID-$VERSION.hap" \
  STORE_VERSION_NAME="$VERSION" STORE_VERSION_CODE="$VERSION_CODE" \
  STORE_MIN_API="${MIN_API_LEVEL:-12}" \
  STORE_CHANGELOG="${CHANGELOG:-HarmonyOS $BUILD_TYPE build $VERSION (${SOURCE_COMMIT:0:12}).}" \
  STORE_FEATURED="${FEATURED:-true}" \
  STORE_SCREENSHOTS_DIR="$HARMONYSTORE_DIR/server/data/static/screenshots" node -e '
const fs = require("fs");
const path = require("path");
const e = process.env;
let screenshots = [];
try {
  const dir = e.STORE_SCREENSHOTS_DIR;
  const prefix = `${e.STORE_APP_ID}-`;
  screenshots = fs.readdirSync(dir)
    .filter((f) => f.startsWith(prefix) && /\.(png|jpe?g|webp|svg)$/i.test(f))
    .sort()
    .map((f) => `/static/screenshots/${f}`);
} catch {}
const manifest = {
  id: e.STORE_APP_ID,
  name: e.STORE_NAME,
  summary: e.STORE_SUMMARY,
  description: e.STORE_DESCRIPTION,
  developer: e.STORE_DEVELOPER,
  category: e.STORE_CATEGORY,
  packageName: e.STORE_PACKAGE,
  featured: e.STORE_FEATURED === "true",
  iconFile: e.STORE_ICON_FILE,
  screenshots,
  screenshotFiles: [],
  version: {
    versionName: e.STORE_VERSION_NAME,
    versionCode: Number(e.STORE_VERSION_CODE),
    minApiLevel: Number(e.STORE_MIN_API),
    changelog: e.STORE_CHANGELOG,
    file: e.STORE_HAP_FILE,
    fileName: e.STORE_FILENAME
  }
};
fs.writeFileSync(e.STORE_MANIFEST, JSON.stringify(manifest, null, 2) + "\n");
'
echo "manifest: $MANIFEST"

if [ "$PUBLISH" -eq 1 ]; then
  [ -d "$HARMONYSTORE_DIR/server" ] || {
    echo "HarmonyStore not found at $HARMONYSTORE_DIR — pass --harmonystore=DIR or --no-publish" >&2
    exit 1
  }
  echo "Publishing $STORE_APP_ID $VERSION to HarmonyStore ($HARMONYSTORE_DIR)…"
  ( cd "$HARMONYSTORE_DIR" && npm --prefix server run import:app -- "$MANIFEST" )
fi

if [ "$INSTALL" -eq 1 ]; then
  "$HC" install -r "$OUT_HAP"
  "$HC" shell aa start -a "$ABILITY" -b "$BUNDLE"
fi

echo "done: $OUT_HAP ($VERSION / $VERSION_CODE, $BUNDLE)"
