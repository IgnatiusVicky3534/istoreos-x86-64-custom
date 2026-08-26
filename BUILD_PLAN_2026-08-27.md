# iStoreOS x86-64 定制固件：云端构建方案（2026-08-27）

## 目标
优化固件并预装 nikki / OpenClash / smartdns / AdGuardHome，防火墙改为 firewall4；
用官方 iStoreOS x86-64 ImageBuilder 在 GitHub Actions 云端重建（不动本机）。

## 已确认事实
- 原始固件 `istoreos-lede-x86-64-ST.img` 为 GPT+EFI+squashfs（分区#0 vfat/EFI ~127MB，分区#1 squashfs v4.0/xz ~1.04GB）。
- 官方 ImageBuilder：`https://fw.koolcenter.com/iStoreOS/ib/x86_64/istoreos-imagebuilder-x86-64.Linux-x86_64.tar.zst`（OpenWrt 24.10 线，内核 6.6.144，firewall4 默认）。
- PROFILE=generic（manifest 名 `istoreos-x86-64-generic.manifest`）。
- 包名核对：smartdns / luci-app-smartdns / adguardhome 在 OpenWrt 24.10 官方源与 openwrt.ai 24.10 源均存在（adguardhome_0.107.57-r1 已见）；nikki_2025.12.01-r65 在 openwrt.ai kiddin9 源；luci-app-openclash 不在二进制源，走 iStoreOS 自带源或 GitHub 发布兜底。

## 产出文件（D:\360极速浏览器X下载\istoreos-lede-x86-64-ST\ib-build\）
- `.github/workflows/build.yml`：下载解包 ImageBuilder → 预检解析包 → make image → 上传产物。
- `scripts/preflight.sh`：读 repositories.conf，逐级兜底解析包（自带源 → openwrt.ai 24.10 → 本地 ipk），输出 FINAL PACKAGES / STILL MISSING；smartdns/adguardhome 缺失直接失败。
- `packages.txt`：目标包清单（firewall4/luci-app-firewall/smartdns/luci-app-smartdns/adguardhome/luci-app-adguardhome/nikki/luci-app-nikki/luci-app-openclash）。
- `files/etc/uci-defaults/zzz-istore-custom`：首次启动默认——firewall4 默认；smartdns 监听 6666 作 dnsmasq 上游；AdGuardHome/OpenClash 仅预装不自动接管 53 口（防 DNS 崩）。
- `README.md`：新建 GitHub 仓库 → 开 Actions 写权限 → Run workflow → 下载 combined-efi.img.gz → 写盘/虚拟机。

## 关键设计
- “一次跑通”靠预检：优先用 ImageBuilder 自带源（最匹配本内核），缺的补 openwrt.ai，再不行下 ipk 进本地包目录并生成索引。
- OpenClash 经预编译 ipk 的可能风险：kmod 与内核版本不匹配导致 make image 失败。兜底层已处理；若真失败，README 提供安全阀（去掉 luci-app-openclash 重构建，装好后用 iStore 商店装匹配版）。

## 待办 / 诚实边界
- 本机无法运行 Linux 编译链与 GitHub Actions，未能实跑验证；预检逻辑已在云端自校验，日志会打印实际解析结果。
- 首次云端运行后：看 Actions 日志的 FINAL PACKAGES / STILL MISSING，若 OpenClash 因依赖失败则按 README 安全阀处理，必要时我再据此微调 feed。
- 写盘后进 LuCI 一键扩容 overlay；OpenClash 订阅、AdGuardHome 上游（127.0.0.1#6666）在 LuCI 里配置。
