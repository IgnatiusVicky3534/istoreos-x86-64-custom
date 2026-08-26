#!/usr/bin/env bash
# =====================================================================
# 预检：解析目标包，缺失则按优先级兜底，输出最终 PACKAGES 到 $GITHUB_OUTPUT
# 运行环境：GitHub Actions (ubuntu-22.04)，IB_DIR 已导出到 $GITHUB_ENV。
# 关键事实：iStoreOS 的 ImageBuilder repositories.conf 默认只含
#   "src imagebuilder file:packages"（本地打包目录），没有任何网络 src/gz 源。
#   因此必须显式追加官方 OpenWrt 24.10.0 x86_64 源才能解析 smartdns/adguardhome 等。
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

REPO_CONF="$IB_DIR/repositories.conf"
if [ ! -f "$REPO_CONF" ]; then echo "ERROR: $REPO_CONF missing"; exit 1; fi

# 关闭签名校验，避免混合官方源时密钥环不匹配导致 make image 失败
sed -i 's/^option check_signature/#option check_signature/' "$REPO_CONF"

# ---- 追加官方 OpenWrt 24.10.0 x86_64 源（已验证含 firewall4/smartdns/adguardhome/luci-app-*）----
OFF="https://downloads.openwrt.org/releases/24.10.0/packages/x86_64"
add_repo() { local n="$1" u="$2"; grep -q "$u" "$REPO_CONF" || echo "src/gz $n $u" >> "$REPO_CONF"; }
add_repo openwrt_base      "$OFF/base"
add_repo openwrt_luci      "$OFF/luci"
add_repo openwrt_packages  "$OFF/packages"

mkdir -p /tmp/idx
: > /tmp/idx/all

# 1) IB 自带本地打包索引（可能含 firewall4 等，作为信息参考 & 兜底）
if [ -f "$IB_DIR/packages/Packages.gz" ]; then gzip -dc "$IB_DIR/packages/Packages.gz" >> /tmp/idx/all 2>/dev/null || true; fi
if [ -f "$IB_DIR/packages/Packages" ]; then cat "$IB_DIR/packages/Packages" >> /tmp/idx/all 2>/dev/null || true; fi

# 2) 抓取官方源索引
fetch_index() {
  local url="$1" out="$2" ok=0
  for f in Packages.gz Packages; do
    if curl -fsSL --max-time 150 "$url/$f" -o "$out.$f" 2>/dev/null && [ -s "$out.$f" ]; then
      if [ "$f" = "Packages.gz" ]; then gzip -dc "$out.$f" >> "$out" 2>/dev/null; else cat "$out.$f" >> "$out"; fi
      ok=1
    fi
  done
  return $ok
}
for r in base luci packages; do fetch_index "$OFF/$r" /tmp/idx/all || echo "WARN: failed to index $r"; done
echo "==> Indexed $(grep -c '^Package:' /tmp/idx/all 2>/dev/null || echo 0) packages from configured repos."

pkg_present() { grep -qxE "Package: $1" /tmp/idx/all; }

resolve() {
  RESOLVED=(); MISSING=()
  for p in $TARGETS; do
    if pkg_present "$p"; then RESOLVED+=("$p"); else MISSING+=("$p"); fi
  done
}

resolve
echo "==> Resolved : ${RESOLVED[*]:-none}"
echo "==> Missing  : ${MISSING[*]:-none}"

# ---- 本地 ipk 兜底：nikki / luci-app-nikki / luci-app-openclash ----
# 重要：必须放进独立子目录 packages/custom，绝不能覆盖 IB 自带的 packages/ 索引！
CUSTOM="$IB_DIR/packages/custom"
mkdir -p "$CUSTOM"

gen_index() {
  local d="$1"
  # 优先用 python3 从 ipk 的 control 段生成合法 Packages 索引（runner 自带 python3，最稳）
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$d" <<'PYEOF'
import sys, os, tarfile, hashlib
d = sys.argv[1]
entries = []
for fn in sorted(os.listdir(d)):
    if not fn.endswith('.ipk'):
        continue
    path = os.path.join(d, fn)
    try:
        with tarfile.open(path) as t:
            cm = None
            for m in t.getmembers():
                if m.name.endswith('control.tar.gz') or m.name.endswith('control.tar.xz'):
                    cm = m; break
            if cm is None:
                continue
            mode = 'r:gz' if cm.name.endswith('.gz') else 'r:xz'
            with tarfile.open(fileobj=t.extractfile(cm), mode=mode) as cf:
                cname = None
                for x in cf.getmembers():
                    if x.name.endswith('/control') or x.name == 'control':
                        cname = x.name; break
                if cname is None:
                    continue
                data = cf.extractfile(cname).read().decode('utf-8', 'replace')
    except Exception as e:
        sys.stderr.write('skip %s: %s\n' % (fn, e)); continue
    cur = {}; lastk = None
    for line in data.splitlines():
        if line.startswith(' '):
            if lastk: cur[lastk] += '\n' + line
            continue
        if ':' in line:
            k, v = line.split(':', 1); cur[k.strip()] = v.strip(); lastk = k.strip()
    if 'Package' not in cur:
        continue
    raw = open(path, 'rb').read()
    lines = []
    for k in ('Package', 'Version', 'Depends', 'Provides', 'Section', 'Architecture', 'Installed-Size', 'Description'):
        if cur.get(k): lines.append('%s: %s' % (k, cur[k]))
    lines.append('Filename: %s' % fn)
    lines.append('Size: %d' % len(raw))
    lines.append('MD5Sum: %s' % hashlib.md5(raw).hexdigest())
    lines.append('SHA256sum: %s' % hashlib.sha256(raw).hexdigest())
    entries.append('\n'.join(lines))
if entries:
    with open(os.path.join(d, 'Packages'), 'w') as f:
        f.write('\n'.join(entries) + '\n')
    sys.stderr.write('gen_index: wrote %d entries\n' % len(entries))
    sys.exit(0)
else:
    sys.stderr.write('gen_index: no ipk entries found\n')
    sys.exit(1)
PYEOF
    [ -s "$d/Packages" ] && return 0
  fi
  # 兜底：尝试系统/IB 自带 opkg-make-index
  if [ -x "$IB_DIR/staging_dir/host/bin/opkg-make-index" ]; then
    ( cd "$d" && "$IB_DIR/staging_dir/host/bin/opkg-make-index" . > Packages 2>/dev/null ) && [ -s "$d/Packages" ] && return 0
  fi
  if [ -x "$IB_DIR/scripts/ipkg-make-index.sh" ]; then
    ( cd "$d" && "$IB_DIR/scripts/ipkg-make-index.sh" . > Packages 2>/dev/null ) && [ -s "$d/Packages" ] && return 0
  fi
  if command -v opkg-make-index >/dev/null 2>&1; then
    ( cd "$d" && opkg-make-index . > Packages 2>/dev/null ) && [ -s "$d/Packages" ] && return 0
  fi
  return 1
}
add_custom_repo() {
  grep -q "file://$CUSTOM" "$REPO_CONF" || echo "src custom file://$CUSTOM" >> "$REPO_CONF"
}

# nikki + luci-app-nikki （dl.openwrt.ai kiddin9）
if ! pkg_present "nikki" || ! pkg_present "luci-app-nikki"; then
  echo "==> Fetching nikki + luci-app-nikki ipks from dl.openwrt.ai kiddin9."
  HTML="$(curl -fsSL --max-time 90 "https://dl.openwrt.ai/packages-24.10/x86_64/kiddin9/" || true)"
  NIKKI_IPK="$(printf '%s' "$HTML" | grep -oE 'nikki_[A-Za-z0-9._-]+\.ipk' | head -1)"
  NIKKILUC_IPK="$(printf '%s' "$HTML" | grep -oE 'luci-app-nikki_[A-Za-z0-9._-]+\.ipk' | head -1)"
  [ -n "$NIKKI_IPK" ]    && curl -fsSL --max-time 180 "https://dl.openwrt.ai/packages-24.10/x86_64/kiddin9/$NIKKI_IPK"    -o "$CUSTOM/$NIKKI_IPK"    || true
  [ -n "$NIKKILUC_IPK" ] && curl -fsSL --max-time 180 "https://dl.openwrt.ai/packages-24.10/x86_64/kiddin9/$NIKKILUC_IPK" -o "$CUSTOM/$NIKKILUC_IPK" || true
  if ls "$CUSTOM"/*.ipk >/dev/null 2>&1; then
    add_custom_repo
    if gen_index "$CUSTOM"; then echo "    custom index OK ($(grep -c '^Package:' "$CUSTOM/Packages" 2>/dev/null) entries)"; else echo "    WARN: custom index gen failed"; fi
  fi
fi
[ -f "$CUSTOM"/nikki_*.ipk ]          && RESOLVED+=(nikki)
[ -f "$CUSTOM"/luci-app-nikki_*.ipk ] && RESOLVED+=(luci-app-nikki)

# luci-app-openclash （GitHub releases 兜底）
if ! pkg_present "luci-app-openclash"; then
  echo "==> Fetching latest luci-app-openclash ipk from GitHub releases."
  ASSET="$(curl -fsSL --max-time 90 "https://api.github.com/repos/vernesong/OpenClash/releases/latest" \
            | jq -r '.assets[] | select(.name|test("luci-app-openclash.*\\.ipk$")) | .browser_download_url' | head -1 || true)"
  if [ -n "$ASSET" ]; then
    curl -fsSL --max-time 240 "$ASSET" -o "$CUSTOM/$(basename "$ASSET")" || true
    add_custom_repo
    gen_index "$CUSTOM" || true
  else
    echo "    WARNING: could not fetch openclash ipk; it will be skipped this run."
  fi
fi
[ -f "$CUSTOM"/luci-app-openclash*.ipk ] && RESOLVED+=(luci-app-openclash)

# 去重
RESOLVED=($(printf '%s\n' "${RESOLVED[@]}" | awk '!seen[$0]++'))

# luci-app-adguardhome 在官方 24.10.0 源缺失 -> 安装后由 iStore 商店补
if ! pkg_present "luci-app-adguardhome"; then
  echo "WARN: luci-app-adguardhome not in added repos (install via iStore store after first boot)."
fi

echo "=================================================="
echo "FINAL PACKAGES : ${RESOLVED[*]:-}"
echo "STILL MISSING  : ${MISSING[*]:-none}"
echo "=================================================="

# 关键 DNS 包必须存在，否则产出残废固件
CRIT="smartdns adguardhome"
for c in $CRIT; do
  if ! printf ' %s ' " ${RESOLVED[*]} " | grep -q " $c "; then
    echo "ERROR: critical package '$c' could not be resolved."; exit 1
  fi
done

{
  echo "packages=${RESOLVED[*]:-}"
  echo "missing=${MISSING[*]:-}"
} >> "$GITHUB_OUTPUT"
