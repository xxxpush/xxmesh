# 漫游后终端的拓扑归属 / Client ownership after roaming

## 中文

### 复现与原因

让终端从本地 AP 漫游到有线连接的远端 AP。若本地 hostapd 仍保留旧关联，远端已经报告该无线终端，而且网桥转发表（FDB）已指向远端端口，原先的拓扑仍可能显示本地 AP 的旧信号和速率。原因是本地记录先写入 `known_macs` 与 `ctrl_wifi_macs`，远端记录随后被过滤。节点在线时间也不能证明某个终端刚刚被观察到。

### 判断规则

`zmeshd` 在每个远端客户端 JSON 对象中新增 `last_seen_ms`，取自该客户端在本机守护进程中的单调时钟记录。LuCI 使用 `/proc/uptime` 换算毫秒。无需比较两台设备的墙上时钟。只有下面条件同时成立才让远端显示该终端：

| 条件 | 判定 |
|---|---|
| 远端来源 | 其他在线节点明确上报 Wi-Fi 终端，排除 Mesh 基础设施地址 |
| 新鲜度 | `0 <= 当前时间 - last_seen_ms < 8000 ms`；多个候选优先最近的记录 |
| 路径 | 终端和远端节点的 FDB 端口相同、非空，且不是无线端口 |
| 本地关联 | `connected time >= 10 s`，`inactive time >= 5000 ms` |

在标记已知地址前完成判断。冲突时才运行 `iw dev <ifname> station dump`，每次构建拓扑每个接口最多一次；接口名经过校验及 shell 转义。避免从 rpcd 内递归调用 rpcd 托管的 iwinfo。缺少 `iw`、字段缺失、时间异常、旧守护进程没有终端时间戳或证据不充分时保留原本的本地优先行为。只改变显示，不踢终端、不写 FDB、不触发 BTM，也不调整漫游阈值。

### 验证

在仓库根目录运行以下命令；ucode 用例需要 OpenWrt 的 `fs` 模块。第二条构建命令为本次缺少 Clang ASan 运行库时采用的替代方案。

```sh
make -C zmesh -f Makefile.standalone clean all
# Alternative native run:
make -C zmesh -f Makefile.standalone clean all CC=clang SAN_FLAGS=
(cd luci-app-zmesh && ucode tests/test-ownership.uc)
```

本次控制端套件输出 64 行 PASS；OpenWrt 上 rpcd 脚本编译成功，10 项归属判断通过。用例直接加载生产函数，模拟 `iw`，覆盖旧关联、刚回切、本地活跃、端口不符、无线端口、过期和未来时间、缺失证据以及远端有线终端。

实机复核时，在两个方向漫游，分别记录两个 AP 的关联、FDB、`iw` 与仪表盘快照。核对每个冲突终端仅出现一次；回切后最初十秒应优先显示本地关联。实机观察所用的商用控制器数据来自额外的只读探针，本补丁只使用上游守护进程已有的客户端数据。没有完成通用版双向实机漫游对照。共享交换机端口、休眠终端或过慢的上报周期可能降低准确度；阈值为保守经验值。回退时恢复原 LuCI 包和守护进程，重启 rpcd 与相关服务即可。

## English

### Reproduction and cause

Roam from a local AP to a wired remote AP. The local hostapd may retain an old association while the remote AP already reports the client and the bridge forwarding database (FDB) points to the remote port. The dashboard can still show stale local signal and rates because local entries enter `known_macs` and `ctrl_wifi_macs` before remote clients are processed. Node liveness alone does not establish client freshness.

### Decision rule

`zmeshd` exports `last_seen_ms` on each remote client JSON object, using the local daemon's monotonic observation timestamp. LuCI converts `/proc/uptime` to milliseconds. No cross-device wall-clock comparison is required. A remote record wins only if all conditions hold:

| Evidence | Required value |
|---|---|
| Remote source | Another online node explicitly reports a Wi-Fi client; mesh infrastructure addresses are excluded |
| Freshness | `0 <= now - last_seen_ms < 8000 ms`; prefer the most recent eligible report |
| Path | Client and remote node share a nonempty, non-wireless FDB port |
| Local association | Connected for at least 10 seconds and inactive for at least 5000 ms |

The decision precedes MAC deduplication. Only conflicting interfaces require `iw dev <ifname> station dump`, at most once per interface per topology build. Interface names are validated and shell-quoted. This avoids calling rpcd-hosted iwinfo recursively. Missing `iw`, missing fields, inconsistent time, older daemons without client timestamps or insufficient evidence preserve local precedence. This display-only change never disconnects clients, modifies the FDB, sends BTM requests or changes steering thresholds.

### Validation

Run the commands above from the repository root. The ucode test requires OpenWrt's `fs` module. The alternative native run produced 64 PASS lines with sanitizers disabled because the Clang ASan runtime was unavailable. The rpcd script compiled on OpenWrt and all ten ownership checks passed. The test loads the production functions with mocked `iw` output, covering stale local state, a recent return, local activity, mismatched and wireless ports, expired and future observations, missing evidence and a wired remote client.

For hardware validation, roam in both directions and correlate AP associations, FDB, `iw` and dashboard snapshots. Check that the conflicting client appears once and that local association takes precedence for the first ten seconds after return. The field observation used an additional read-only probe for a commercial controller. This patch relies on upstream daemon reports. A controlled bidirectional walk with the generic build remains outstanding. Shared switch ports, sleeping clients and slow reporting can reduce accuracy. These thresholds are conservative heuristics. Revert by restoring the previous LuCI and daemon packages and restarting rpcd and the relevant services.
