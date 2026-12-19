# kr 项目 Phase 4 测试报告（TEST_REPORT_phase4.md）

> **测试人**：kr-agent3（测试工程师）
> **测试时间**：2026-12-19 13:30 ~ 14:30
> **被测版本**：`feat/phase4` @ `b9647a42588ff8db2793c6f7f3071c8598b1dad0`（feat(phase4): Boss特殊关验证、UDP搜房与断线硬杀收尾），基于 Phase 3 已闭环的 6a534eb
> **验收依据**：PRD v1.1（F3.3 / P2 优先级项）与 TRD v1.0 Phase 4 目标；Phase 2/3 报告观察项 O-7 / O-8 / O-9
> **结论**：**PASS（Round 1 一次通过，含 2 项 P3 记录）** —— Boss 特殊关三端同步与 20 血代价接力判负、死亡分裂 origin 继承运行时断言（O-7 闭环）、UDP 搜房一键加入、真实 taskkill 硬杀窗口内漏怪改道（O-8 闭环）、房主退出优雅提示与冻结均已验证；`verify.ps1 -Phase 4` 独立复跑 3/3 确定性 PASS，-Phase 3/2/1 全回归 PASS。2 项 P3（房间名元数据丢失、发现 IP 取自首个网卡）不阻塞验收，已记录供维护期修复。已按 WORKFLOW 3.4 handoff kr-agent1 做 Phase Gate 架构审查。

---

## 一、测试环境（缺失项如实标注，未伪造通过）

| 检查项 | 状态 | 说明 |
| :--- | :--- | :--- |
| LÖVE 11.5（lovec.exe） | ✅ | 无头 `-test` + `--unit-test` 正常 |
| luacheck | ⚠️ SKIP | 未安装（提测说明如实标注） |
| 美术资源 DDS | ⚠️ 占位 | 同前三期（gitignore） |
| 测试脚本 | ✅ | `tests/coop/phase4_polish.ps1`（双场景：A=Boss关+分裂继承，B=UDP搜房+真实硬杀+优雅退出）+ 测试方独立用例（发现元数据、双客户端房主退出通知，存于 `%TEMP%\kr_test_edge\`） |

## 二、独立复跑结果（verify.ps1）

| 运行 | 结果 |
| :--- | :--- |
| `verify.ps1 -Phase 4` 连续 3 轮 | ✅ **3/3 PASS（exit 0，确定性）** |
| 回归 `-Phase 3 / -Phase 2 / -Phase 1` | ✅ 全部 PASS（各 1 轮，含单元测试） |

## 三、验收覆盖与独立验证

### 3.1 开发套件覆盖（逐项确认通过）
- **Scenario A（kr1 第 12 关 Veznan Boss 关，三端）**：
  - 三端 `store.level.boss` 同步创建：`level_boss_template=eb_veznan`、`lives_cost=20`（F3.3 V1 最简策略：关卡脚本三端同步运行）✅
  - **O-7 闭环**：`enemy_orc_rider` 死亡分裂 → `enemy_orc_armored_mad` 继承母体 `origin_pi=2 / origin_spi=1`（运行时断言）✅
  - **Boss 接力边界**：`eb_veznan`（lives_cost=20）残血 1HP 经 P1→P2→P3 接力 → P3 终点扣 20 → 三端 `lives=0` 判负同步、`victory=false`、`gold=1300` 恒定（无刷钱）、`in_flight=0` ✅
- **Scenario B（kr1 第 7 关）**：
  - **O-8 闭环**：真实 `taskkill /F /T` 硬杀 P2，标记文件触发 Host 在心跳检出窗口内漏怪 → 改发 P3（P3 收到 origin 1/2 hp=1 patched）→ P3 移至终点 `lives 20→19`、`in_flight=0`、Host 收到 "P2 disconnected" 通知 ✅
  - 房主 `host_announce_leave` → 幸存客户端 `ENDED(host_left)` + 提示 + `store_paused=true` ✅
  - UDP 发现：`coop_discovery_start` → `discovery_wait` 收到广播 → `coop_join_discovered` 免手输 IP 加入 ✅
- **文档沉淀**：`docs/COOP_GUIDE.md`（104 行：三开启动/建房/发现加入/改分红/100G 转账/观战/断线说明）✅

### 3.2 测试方独立新增验证（本轮补充）
- **UDP 搜房全流程独立复现**：独立三开（发现端口 25225），P2/P3 均经 `discovery_wait` 收到广播并通过 `join_discovered` 入房（Host 端 connected=3），全程无命令失败 ✅
- **房主退出通知覆盖双客户端**：三端均存活时 Host 宣布退出 → **P2 与 P3 均为 `ENDED(host_left)` 且 `store_paused=true`**（开发套件仅断言幸存的 P3；P2 路径本轮补测通过）✅
- **发现问题（P3，不阻塞）**：
  - **P4-1**：Host 以 `room_name="LAN-Test-Room"` 建房，但客户端发现列表条目 `"name":""`——房间名未随广播载荷传播（列表仍含 `host_name`/`port`/`level_idx`，加入功能不受影响）。
  - **O-10（观察）**：发现条目 `ip=198.18.0.1`（本机虚拟网卡地址，非物理局域网 IP）——`discovery.lua` 的 IP 选择未优先物理网卡；单机自测可达，真实多机局域网环境下可能广播出对端不可达的地址。建议维护期改为枚举网卡取默认路由出口地址，或发现列表保留 IP 直连兜底（已保留）。

### 3.3 代码审查要点（配合渲染/网络层结论）
- `coop/discovery.lua`：luasocket UDP 广播（`setoption("broadcast")`、非阻塞、1s 周期发布），LOBBY 限定广播、过期条目清理（`last_seen` 超时移除）逻辑完整。
- `session.notify` / `handle_host_lost`：ENDED 分支按原因（host_left / heartbeat_timeout / disconnected）区分文案并 `store.paused=true` 冻结本地，与断言一致。

## 四、验收标准核对表（TRD Phase 4 / PRD P2）

| TRD Phase 4 交付项 | 结果 |
| :--- | :--- |
| V1 最简 Boss/特殊剧情关：三端同步触发、胜负与异常边界 | ✅（level 12 三端 boss 同步 + 20 血代价接力判负实测） |
| 局域网 UDP 广播自动搜房（免手输 IP 一键加入） | ✅（独立复现；P4-1 房间名缺失 / O-10 网卡选择为 P3 记录） |
| 漏怪危急提示与 HUD（Phase 3 已含摘要/告警/静音） | ✅（Phase 3 已验，本期无回归） |
| 断线/房主退出优雅提示与回归脚本沉淀 | ✅（真实 taskkill 窗口改道 + host_left 双端提示 + COOP_GUIDE.md） |
| O-7 / O-8 前期观察项 | ✅ 均已闭环（运行时断言入套件） |
| **提测门槛：`verify.ps1 -Phase N` 退出码 0** | ✅ 3/3 确定性 PASS |
| **全量回归：Phase 1/2/3** | ✅ PASS |

## 五、最终判定与流转

- **Round 1 判定：PASS。** 无 P0/P1/P2 缺陷；P4-1（P3）与 O-10 记录在案，建议维护期处理。
- 按 WORKFLOW 3.4：已 handoff `kr-agent1` 做 Phase Gate 架构审查。
- **Gate 终审结果（2026-12-19）：PASS。** kr-agent1 确认 master..feat/phase4 @ b9647a4 遵守 TRD 三条红线（all/game.lua 仅 1 行侵入、UDP 发现隔离于 coop/discovery.lua、COOP_GUIDE.md 完整、O-7/O-8 闭环），并独立复跑 verify.ps1 -Phase 4 退出码 0（单元测试与双场景通过）；P4-1/O-10 记为非阻塞 P3 待办。收尾合并（提交 TEST_REPORT_phase4.md 并将 feat/phase4 合入 master）已由 kr-agent1 派发 kr-agent2 执行。**PRD v1.1 四期（P0/P1/P2）验收至此全部闭环，项目进入交付阶段。**
