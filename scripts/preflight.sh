#!/usr/bin/env bash
# =====================================================================
# 预检：解析目标包，缺失则按优先级兜底，输出最终 PACKAGES 到 $GITHUB_OUTPUT
# 运行环境：GitHub Actions (ubuntu-22.04)，且 IB_DIR 已导出到环境变量。
# =====================================================================
set -uo pipefail

IB_DIR="${IB_DIR:?IB_DIR not set}"
TARGETS_FILE="${TARGETS_FILE:-packages.txt}"

if [ -f "$TARGETS_FILE" ]; then
  TARGETS="$(grep -vE '^\s*#|^\s*$' "$TARGETS_FILE")"
fi
if [ -z "${TARGETS:-}" ]; then
  TARGETS="firewall4 luci-app-firewall smartdns luci-app-smartdns adguardhome luci-app-adguardhome nikki luci-app-nikki luci-app-openclash"
fi

echo "==> Target packages:"
echo "    $TARGETS"

mkdir -p /tmp/idx

# 读取 ImageBuilder 自带源里的所有 src/gz 仓库地址
mapfile -t REPOS < <(grep -oE 'src/gz[[:space:]]+[^[:space:]]+[[:space:]]+[^[:space:]]+' "$IB_DIR/repositories.conf" | awk '{print $3}')
echo "==> Default repos in ImageBuilder:"
printf '    %s\n' "${REPOS[@]:-<none>}"

fetch_index() {
  local url="$1" out="$2" ok=0
  for f in Packages.gz Packages; do
    if curl -fsSL --max-time 60 "$url/$f" -o "$out.$f" 2>/dev/null && [ -s "$out.$f" ]; then
      if [ "$f" = "Packages.gz" ]; then gzip -dc "$out.$f" >> "$out" 2>/dev/null; else cat "$out.$f" >> "$out"; fi
      ok=1
    fi
  done
  return $ok
}

: > /tmp/idx/all
for r in "${REPOS[@]:-}"; do fetch_index "$r" /tmp/idx/all || true; done
echo "==> Indexed $(grep -c '^Package:' /tmp/idx/all 2>/dev/null || echo 0) packages from default repos."

pkg_present() { grep -qxE "Package: $1" /tmp/idx/all; }

resolve() {
  RESOLVED=(); MISSING=()
  for p in $TARGETS; do
    if pkg_present "$p"; then RESOLVED+=("$p"); else MISSING+=("$p"); fi
  done
}

resolve
echo "==> Resolved from default repos : ${RESOLVED[*]:-none}"
echo "==> Missing from default repos  : ${MISSING[*]:-none}"

# ---- 兜底源：openwrt.ai 的 24.10 标准二进制源（含 smartdns/adguardhome 等）----
NEED_FALLBACK=0
for p in "${MISSING[@]:-}"; do
  case "$p" in
    smartdns|luci-app-smartdns|adguardhome|luci-app-adguardhome|luci-app-nikki) NEED_FALLBACK=1 ;;
  esac
done
if [ "$NEED_FALLBACK" = "1" ]; then
  echo "==> Adding openwrt.ai 24.10 fallback repos (packages + luci)."
  for u in packages luci; do
    echo "src/gz openwrtai_$u https://dl.openwrt.ai/packages-24.10/x86_64/$u" >> "$IB_DIR/repositories.conf"
  done
  for u in packages luci; do fetch_index "https://dl.openwrt.ai/packages-24.10/x86_64/$u" /tmp/idx/all || true; done
  resolve
  echo "==> After fallback repos -> Resolved: ${RESOLVED[*]:-none} | Missing: ${MISSING[*]:-none}"
fi

# ---- 本地 ipk：nikki / luci-app-nikki（若仍缺失）----
if ! pkg_present "nikki" || ! pkg_present "luci-app-nikki"; then
  echo "==> Fetching nikki + luci-app-nikki ipks from dl.openwrt.ai kiddin9."
  HTML="$(curl -fsSL --max-time 60 "https://dl.openwrt.ai/packages-24.10/x86_64/kiddin9/" || true)"
  NIKKI_IPK="$(echo "$HTML" | grep -oE 'nikki_[^"]+\.ipk' | head -1)"
  NIKKILUC_IPK="$(echo "$HTML" | grep -oE 'luci-app-nikki_[^"]+\.ipk' | head -1)"
  mkdir -p "$IB_DIR/packages"
  [ -n "$NIKKI_IPK" ]   && curl -fsSL --max-time 180 "https://dl.openwrt.ai/packages-24.10/x86_64/kiddin9/$NIKKI_IPK"   -o "$IB_DIR/packages/$NIKKI_IPK"   || true
  [ -n "$NIKKILUC_IPK" ] && curl -fsSL --max-time 180 "https://dl.openwrt.ai/packages-24.10/x86_64/kiddin9/$NIKKILUC_IPK" -o "$IB_DIR/packages/$NIKKILUC_IPK" || true
  if ls "$IB_DIR/packages"/*.ipk >/dev/null 2>&1; then
    ( cd "$IB_DIR/packages" && ../../scripts/ipkg-make-index.sh . > Packages 2>/dev/null || true )
    grep -q "src custom file://$IB_DIR/packages" "$IB_DIR/repositories.conf" || echo "src custom file://$IB_DIR/packages" >> "$IB_DIR/repositories.conf"
    [ -f "$IB_DIR/packages/Packages" ] && cat "$IB_DIR/packages/Packages" >> /tmp/idx/all
    resolve
    echo "==> After nikki local ipk -> Resolved: ${RESOLVED[*]:-none} | Missing: ${MISSING[*]:-none}"
  fi
fi

# ---- 本地 ipk：luci-app-openclash（若仍缺失，从 GitHub 发布兜底）----
if ! pkg_present "luci-app-openclash"; then
  echo "==> Fetching latest luci-app-openclash ipk from GitHub releases."
  ASSET="$(curl -fsSL --max-time 60 "https://api.github.com/repos/vernesong/OpenClash/releases/latest" \
            | jq -r '.assets[] | select(.name|test("luci-app-openclash.*\\.ipk$")) | .browser_download_url' | head -1 || true)"
  if [ -n "$ASSET" ]; then
    mkdir -p "$IB_DIR/packages"
    curl -fsSL --max-time 240 "$ASSET" -o "$IB_DIR/packages/$(basename "$ASSET")" || true
    if ls "$IB_DIR/packages"/*.ipk >/dev/null 2>&1; then
      ( cd "$IB_DIR/packages" && ../../scripts/ipkg-make-index.sh . > Packages 2>/dev/null || true )
      grep -q "src custom file://$IB_DIR/packages" "$IB_DIR/repositories.conf" || echo "src custom file://$IB_DIR/packages" >> "$IB_DIR/repositories.conf"
      [ -f "$IB_DIR/packages/Packages" ] && cat "$IB_DIR/packages/Packages" >> /tmp/idx/all
      resolve
      echo "==> After openclash local ipk -> Resolved: ${RESOLVED[*]:-none} | Missing: ${MISSING[*]:-none}"
    fi
  else
    echo "    WARNING: could not fetch openclash ipk; it will be skipped this run."
  fi
fi

# ---- 汇总 ----
PACKAGES="${RESOLVED[*]:-}"
echo "=================================================="
echo "FINAL PACKAGES : $PACKAGES"
echo "STILL MISSING  : ${MISSING[*]:-none}"
echo "=================================================="

# 关键包缺失直接失败，避免产出残废固件
CRIT="smartdns adguardhome"
for c in $CRIT; do
  if ! printf ' %s ' " $PACKAGES " | grep -q " $c "; then
    echo "ERROR: critical package '$c' could not be resolved."; exit 1
  fi
done

{
  echo "packages=$PACKAGES"
  echo "missing=${MISSING[*]:-}"
} >> "$GITHUB_OUTPUT"
