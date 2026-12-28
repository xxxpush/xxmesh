# 漫游后终端的拓扑归属 / Client ownership after roaming

**先判断能否使用这项修复。** 在运行 LuCI 的设备上查看 `zmesh-ctl nodes`。若远端节点没有上报该客户端，或只有节点级时间戳，通用版无法据此把终端移到远端。若手机尚未关联到目标 AP，请先查无线关联过程，此处只处理面板上两份记录的冲突。

**Check applicability first.** Inspect `zmesh-ctl nodes` on the device running LuCI. Without a remote client record and a client-level timestamp, this generic fix cannot move the client to that remote node. If the phone has not associated with the target AP, investigate association first. This change resolves conflicting dashboard records.

### 一条记录如何走到界面 / From a report to a dashboard row

| 步骤 / Step | 代码 / Code | 输入与输出 / Input and output |
|---|---|---|
| 1 | [host_report_client](../zmesh/src/daemon/zmeshd_main.c#L1714) · [metrics](../zmesh/src/daemon/zmeshd_main.c#L3651) | 守护进程接收客户端信息或更新指标，记录本机时间 / Daemon receives a client report or metrics update and stamps local time |
| 2 | [append_node_clients_json](../zmesh/src/daemon/zmeshd_main.c#L4793) | `clients[c].last_seen_ms` → `nodes[].clients[].last_seen_ms` |
| 3 | [get_dashboard](../luci-app-zmesh/root/usr/share/rpcd/ucode/luci.zmesh#L2710) | `call_ctl(['nodes'])` → `raw_nodes` → `build_topology_nodes()` |
| 4 | [read_bridge_fdb](../luci-app-zmesh/root/usr/share/rpcd/ucode/luci.zmesh#L784) · [candidates](../luci-app-zmesh/root/usr/share/rpcd/ucode/luci.zmesh#L1976) | 分别查客户端地址和节点 AL 地址；排除 `self`、`permanent` / Look up client and node AL addresses separately; ignore `self` and `permanent` |
| 5 | [station_activity](../luci-app-zmesh/root/usr/share/rpcd/ucode/luci.zmesh#L1846) · [prefer_remote_wifi](../luci-app-zmesh/root/usr/share/rpcd/ucode/luci.zmesh#L1838) | 解析本地活动时间，决定是否跳过本地插入 / Parse local activity and decide whether to skip local insertion |
| 6 | [remote insertion](../luci-app-zmesh/root/usr/share/rpcd/ucode/luci.zmesh#L2025) | 对已裁决的冲突只接受选中的在线节点一次 / For a resolved conflict, accept the selected online node once |

### 手算一个样本 / Worked example

**现场观察 / Field observation.** 同一终端在远端报告为 −55 dBm、双向 2402 Mbps，本地旧关联仍显示 −89 dBm、6 Mbps。约 19 秒内本地 RX 包数停在 532，空闲时间从 31.68 秒升至 50.35 秒，FDB 已指向上联。这解释了为何仅凭本地关联表会误判。信号、速率和 RX 包数用于诊断，代码没有用它们做阈值。

The same client appeared at −55 dBm and 2402 Mbps in both directions remotely, while the old local entry showed −89 dBm and 6 Mbps. Over roughly 19 seconds the local RX count stayed at 532, idle time grew from 31.68 to 50.35 seconds and the FDB pointed upstream. Signal, rates and RX counts helped diagnose the conflict; none is a decision threshold.

**下方为人为构造的输入，便于重复计算。/ The following inputs are synthetic and reproducible.** `C` denotes one client, `R` a remote node's AL address. Symbols replace real addresses; they are not literal parser input.

```text
now_ms = 100000
R.online = true
R.last_seen_ms = 99990
R.clients = [{ mac: C, conn_type: "wifi", last_seen_ms: 98700 }]
FDB[R] = lan1      FDB[C] = lan1
local[C] = { ifname: "phy1-ap0", connected: 72, idle: 50350 }
```

1. `100000 − 98700 = 1300 ms`，使用客户端时间。用节点时间会错误得到 `10 ms`。/ Client age is 1300 ms. Using node liveness would incorrectly give 10 ms.
2. `lan1 == lan1` 且为有线端口。`72 s >= 10 s`，`50350 ms >= 5000 ms`。/ Both FDB entries point to the same wired port and both local thresholds pass.
3. `owner[C] = R`，本地循环跳过 `known_macs[C]` 和 `ctrl_wifi_macs[C]` 的写入。远端循环接受 `R` 的记录，再标记 `known_macs[C]`。预期本地 0 条、远端 1 条。/ The local pass leaves both deduplication maps unset. The remote pass accepts R, then marks the client known. Expect zero local rows and one under R.
4. 若两秒后回切，即使 FDB 仍指向 `lan1`，新的 `connected=2` 也会使远端判定失败。本地标记地址，远端记录被过滤。/ On a return with `connected=2`, the local row wins even if the FDB still points upstream. The local pass marks the address and suppresses the remote row.

### 边界与反例 / Boundaries and counterexamples

每行只修改示例中的指定字段。下表是代码推导结果；已实际运行的断言见 [test-ownership.uc](../luci-app-zmesh/tests/test-ownership.uc)。/ Change only the fields shown. These are predictions from the code. The linked test lists the assertions actually run.

| 改动 / Change | 显示 / Owner | 原因 / Reason |
|---|---|---|
| `connected=10`, `idle=5000`, `age_ms=7999` | R | 两个下界含等号 / Both lower bounds are inclusive |
| `age_ms=8000` 或 / or `-1` | Local | 过期或时钟异常 / Stale or future timestamp |
| `R.last_seen_ms=99999`, `C.last_seen_ms=90000` | Local | 节点心跳不能刷新客户端 / A node heartbeat cannot refresh the client |
| `connected=9` 或 / or `idle=4999` | Local | 刚回切或仍活跃 / Recent return or local activity |
| `FDB[R]` 缺失 / missing | Local | 仅见上联端口无法确定所属 AP / Uplink alone cannot identify an AP |
| `FDB[C]=FDB[R]=phy1-ap0` | Local | 无线桥端口不参与 / Wireless bridge port excluded |
| 两个远端共用上联且都报告 C / Two remote reports share an uplink | 最新合格报告 / Freshest qualifying report | 同龄时保留先遍历的候选；共享端口不能证明物理归属 / Ties keep the first candidate; a shared port cannot prove physical ownership |

### 在设备上逐层排查 / On-device checks

```sh
# On the LuCI host, outside rpcd. Substitute the actual bridge and local AP interface.
cat /proc/uptime
/usr/bin/zmesh-ctl --sock /var/run/zmesh/zmeshd.sock nodes
bridge fdb show br br-lan
iw dev phy1-ap0 station dump
ubus call luci.zmesh get_dashboard
```

在实验网络做一次本地 → 远端 → 本地往返，切换前、切换后约 2 秒和 10 秒后各取一组快照。按同一个终端地址对齐，记录每次读取时刻。命令依次执行，快照并非原子。只在本地查看原始输出，分享时用 C、R 等代号代替真实标识。

In a lab, walk local → remote → local. Sample before each transition, about two seconds after it and again after ten seconds. Correlate one client and timestamp each read. Commands run sequentially, so snapshots are not atomic. Keep raw output private and replace identifiers with aliases before sharing.

| 现象 / Symptom | 排查 / Next check |
|---|---|
| `nodes` 缺失客户端时间 / No per-client timestamp | 检查守护进程版本和数据源。仅更新 LuCI 不够 / Check daemon version and report source. Updating LuCI alone is insufficient |
| `iw` 没有两个时间字段 / Missing timing fields | 检查实际 AP 接口名和驱动输出；缺失值保留 `-1` / Check AP interface and driver output; missing values remain `-1` |
| 远端报告新鲜但仍显示本地 / Fresh report but local wins | 核对 FDB 中的节点 AL 地址，不能随便代入 BSSID；检查当前是否处于关联保护期 / Check the node AL address rather than substituting a BSSID; check association grace |
| RPC 正确、网页仍旧 / RPC correct but UI stale | 比较同一时刻页面刷新和 RPC 返回，排查前端缓存 / Compare UI refresh time with the RPC response and inspect frontend caching |

**测试范围 / Test boundary.** `test-ownership.uc` 加载两个生产函数，替换命令执行与无线端口判断。它不启动守护进程，也不执行整个 `build_topology_nodes()`。远端之间互相冲突但没有本地记录、无线回程路径推断、以及实际漫游质量均不在该判定的覆盖范围内。

The test loads two production functions and substitutes command execution and wireless-port detection. It does not launch the daemon or exercise all of `build_topology_nodes()`. Remote-only conflicts without a local row, wireless-backhaul inference and actual roaming quality remain outside this rule.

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
