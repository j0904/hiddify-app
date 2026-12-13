#!/usr/bin/env bash
#
# hdc shorthands for the HarmonyOS device in docs/ohos/HDC.md.
#
#   scripts/ohos/dev.sh devices | install [hap] | start | stop | uninstall
#   scripts/ohos/dev.sh logs [pattern] | vpn | net | dump | clear
#
# Env: BUNDLE (default ai.bigt.vpn), ABILITY (default EntryAbility), DEVICE (optional udid),
#      HAP (optional path to a signed .hap).

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
BUNDLE=${BUNDLE:-ai.bigt.vpn}
ABILITY=${ABILITY:-EntryAbility}
HAP=${HAP:-$ROOT/ohos/entry/build/default/outputs/default/entry-default-signed.hap}

command -v hdc >/dev/null || {
  echo "hdc not found. Add the DevEco toolchains dir to PATH, e.g." >&2
  echo '  export PATH="$HOME/ohos-sdk/toolchains:$PATH"' >&2
  exit 1
}

# Every hdc call targets the chosen device when DEVICE is set.
hdc_() {
  if [[ -n ${DEVICE:-} ]]; then hdc -t "$DEVICE" "$@"; else hdc "$@"; fi
}

cmd=${1:-devices}
shift || true

case "$cmd" in
  devices | list)
    hdc_ list targets -v
    ;;
  info)
    echo "== identity =="
    for p in const.product.brand const.product.model const.product.name \
             const.ohos.apiversion const.ohos.fullname \
             const.product.software.version const.build.characteristics; do
      printf "%-38s %s\n" "$p" "$(hdc_ shell param get $p 2>/dev/null | tr -d '\r')"
    done
    echo "== udid (goes into the signing profile) =="
    hdc_ shell bm get --udid 2>/dev/null | tr -d '\r'
    ;;
  install)
    hap=${1:-$HAP}
    [[ -f $hap ]] || {
      echo "no hap at $hap — build it first: flutter build hap --debug" >&2
      exit 1
    }
    hdc_ install -r "$hap"
    ;;
  start)
    hdc_ shell aa start -a "$ABILITY" -b "$BUNDLE"
    ;;
  stop | force-stop)
    hdc_ shell aa force-stop "$BUNDLE"
    ;;
  uninstall)
    hdc_ uninstall "$BUNDLE"
    ;;
  logs)
    pattern=${1:-hiddify|flutter|vpn}
    hdc_ hilog | grep -iE "$pattern"
    ;;
  clear)
    hdc_ shell hilog -r
    ;;
  vpn)
    echo "== extension registration =="
    hdc_ shell bm dump -n "$BUNDLE" | grep -iA4 extensionAbilities || echo "(none found)"
    echo "== vpn-tun =="
    hdc_ shell ifconfig 2>/dev/null | grep -A3 'vpn-tun' || echo "(no vpn-tun: not connected)"
    echo "== recent vpn log =="
    hdc_ hilog | grep -iE 'VpnExt|vpn-tun|createVpnConnection' || true
    ;;
  net)
    hdc_ shell netstat -an 2>/dev/null | grep -E '1707[89]' || echo "(core ports not listening)"
    ;;
  dump)
    hdc_ shell bm dump -n "$BUNDLE" | head -60
    ;;
  pid)
    hdc_ shell pidof "$BUNDLE" || echo "(not running)"
    ;;
  shell)
    hdc_ shell "$@"
    ;;
  *)
    sed -n '2,12p' "$0"
    exit 2
    ;;
esac
