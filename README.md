# iStoreOS x86-64 定制固件（云端构建）

基于官方 **iStoreOS x86-64 ImageBuilder**（OpenWrt 24.10 线，内核 6.6.144，默认 firewall4 / nftables）
在 **GitHub Actions** 云端重新编译，预装：

- `nikki` + `luci-app-nikki`
- `luci-app-openclash`（占位，订阅自行在 LuCI 填）
- `smartdns` + `luci-app-smartdns`
- `adguardhome`（luci-app-adguardhome 不在官方 24.10.0 源，需首次启动后用 iStore 商店装）
- `firewall4`（24.10 默认即为 nftables 防火墙）

产出为 **GPT + EFI + combined-efi** 形态的 `.img.gz`，与你原始镜像形态一致，可直接写盘 / 进虚拟机。

---

## 一、怎么跑（你只需点几下）

1. 在 GitHub 新建一个**公开**仓库（如 `istoreos-x86-64-custom`），把本目录全部文件按原结构上传
   （`.github/`、`scripts/`、`packages.txt`、`files/`、`README.md`）。
2. 仓库 **Settings → Actions → General → Workflow permissions** 选
   **Read and write permissions**（否则无法上传构建产物）。
3. 打开 **Actions → “Build iStoreOS x86-64 …” → Run workflow**。
4. 等 ~10–20 分钟，构建完成后在 **Artifacts** 里下载 `istoreos-x86-64-custom`，
   里面是 `istoreos-*-combined-efi.img.gz`。
5. 写盘：balenaEtcher / `physdiskwrite` / `dd` 写到目标盘或虚拟机磁盘。
   首次启动后在 LuCI **系统 → 磁盘管理** 一键扩容 overlay 分区。

> 本机（Windows）完全不需要 WSL / Docker / 编译链；所有编译在 GitHub 云端完成。

---

## 二、默认行为（文件 `files/etc/uci-defaults/zzz-istore-custom`）

- **firewall4**：24.10 默认就是 nftables，已锁定。
- **smartdns**：启用，监听 `127.0.0.1#6666`，`dnsmasq` 转发到它做国内外分流/加速。
- **adguardhome**：二进制已预装但**不自动接管 53 口**（避免与 dnsmasq 冲突）。
  想用时：LuCI → 服务 → AdGuardHome 启用，上游 DNS 填 `127.0.0.1#6666`。
  （luci-app-adguardhome 不在官方 24.10.0 源，需在 iStore 商店额外安装其 LuCI 界面。）
- **nikki / OpenClash**：尽力预装；若预编译 ipk 与本次内核 kmod 不匹配导致 `make image` 失败，
  安全网会自动去掉它们重构建，装好系统后用 iStore 商店安装（商店版与本内核匹配，最稳）。
  订阅/配置在 LuCI → 服务里填。

> 这样设计是为了**首次启动 DNS 不崩**。等你在 LuCI 里确认拓扑后再微调。

---

## 三、包解析是怎么保证“一次跑通”的

`scripts/preflight.sh` 在构建前执行，按优先级解析 `packages.txt` 里的每个包：

1. **先用 ImageBuilder 自带源**（iStoreOS 官方源，最匹配本次内核）。
2. 缺的从 **OpenWrt 24.10.0 官方 x86_64 源**补（`smartdns` / `adguardhome` 等）。
3. `nikki` / `luci-app-nikki` 仍缺失则直接下载对应 ipk 进本地包目录。
4. `luci-app-openclash` 仍缺失则从 **vernesong/OpenClash GitHub 发布**下载 ipk 兜底。

日志会打印 `FINAL PACKAGES` 和 `STILL MISSING`，一眼看清装了哪些。
`smartdns` / `adguardhome` 属于关键包，解析不到会直接报错，不会产出残废固件。

---

## 四、常见调整 / 排错

- **想加 / 减包**：改 `packages.txt`（每行一个包名，井号开头为注释），重新 Run workflow。
- **构建在 OpenClash 依赖上失败**（预编译 ipk 的 kmod 与内核版本不匹配）：
  从 `packages.txt` 删掉 `luci-app-openclash` 重新构建；固件装好后用 LuCI / iStore 商店
  安装 OpenClash（商店版与本内核匹配，最稳）。iStoreOS 自带源若能解析 openclash，则无需此步。
- **固件启动后没有 IPv6 / 网络不对**：iStoreOS 默认 LAN/DHANCP 合理，按需去 LuCI 改。
- **镜像写盘后进不去**：确认目标机器是 **EFI 启动**（`combined-efi` 仅支持 EFI）。

---

## 五、目录结构

```
.
├── .github/workflows/build.yml   # GitHub Actions 构建流程
├── scripts/preflight.sh          # 包解析与兜底
├── packages.txt                  # 目标预装包清单
├── files/etc/uci-defaults/       # 首次启动默认设置（firewall4 / smartdns 等）
└── README.md
```
