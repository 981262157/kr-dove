# kr 项目 Phase 2 测试报告（TEST_REPORT_phase2.md）

> **测试人**：kr-agent3（测试工程师）
> **测试时间**：2026-12-18 16:10 ~ 2026-12-19 11:40（Round 1：12-18 / Round 2 复测：12-19）
> **被测版本**：
> - Round 1：`feat/phase2` @ `fe6cd5c`（feat(phase2): 主从出怪与三级残血漏怪接力闭环）→ **FAIL，Round 1 打回**
> - Round 2：`feat/phase2` @ `a0fb58f`（fix(phase2): 修复验收脚本竞态与断线在途漏怪卡死）→ **PASS**
> **验收依据**：PRD v1.1（F3.1 / F3.3 / F4 / F5 / F6.1）与 TRD v1.0 Phase 2 目标；Phase 1 报告观察项 O-1~O-4
> **最终结论**：**PASS（Round 2 通过）** —— Round 1 提出的 P1-2 / P2-3 两项缺陷全部修复并经独立复测确认：验收脚本竞态消除（verify.ps1 -Phase 2 在 Round 1 同一测试机上从 3/3 FAIL 变为 **5/5 PASS**），断线在途改道/终局处理/超时兑底与 net:send 状态校验落地（含新增断线竞态回归阶段）。已按 WORKFLOW 3.4 handoff kr-agent1 做 Phase Gate 架构审查。

---

## 一、测试环境（缺失项如实标注，未伪造通过）

| 检查项 | 状态 | 说明 |
| :--- | :--- | :--- |
| LÖVE 11.5（lovec.exe） | ✅ | 无头 `-test` 正常 |
| luacheck | ⚠️ SKIP | 未安装 |
| lua / luajit CLI | ⚠️ SKIP | 未安装 |
| 美术资源 DDS | ⚠️ 占位 | 同 Phase 1，按 `.bin` 清单生成占位（gitignore） |
| 测试脚本 | ✅ | `tests/coop/phase2_relay.ps1`（开发提供，Round 2 新增屏障与断线竞态回归阶段）+ 测试方独立验证脚本（波次同步轮询、真实进程硬杀注入在途 leak，存于 `%TEMP%\kr_test_edge\`） |

## 二、独立复跑结果（verify.ps1）

### Round 1（@fe6cd5c，FAIL）

| 运行 | 结果 | 失败点 |
| :--- | :--- | :--- |
| 第 1 次（重启前） | **FAIL (exit 1)** | P2/P3 id6.1 `wave_group_number mismatch: got 0`；host id19 `coop_wait timeout {in_flight_count:0} connected=1` |
| 第 2 次（重启前） | **FAIL (exit 1)** | 同上 wave_group_number mismatch |
| 第 3 次（重启后） | **FAIL (exit 1)** | 同上；host id19 `coop_wait timeout ... connected=2` |
| 回归 `verify.ps1 -Phase 1` | ✅ PASS | Phase 1 无回归 |

### Round 2（@a0fb58f，PASS）

| 运行 | 结果 |
| :--- | :--- |
| `verify.ps1 -Phase 2` 连续 5 轮 | ✅ **5/5 PASS（exit 0，确定性恢复）** |
| 回归 `verify.ps1 -Phase 1` | ✅ PASS（Phase 1 无回归） |

## 三、失败定位与独立验证

### Round 1 失败链路还原（3/3 相同模式）
1. 客户端 `tick 300` 后**立即** `coop_expect wave_group_number=1`（P2/P3 id6.1）→ 此时 Host 尚未开始第 1 波（或 match_state 广播尚未到达）→ 客户端断言失败退出；
2. 客户端退出后 Host 侧连锁：`in_flight_count` 等待超时（id19）、`missing victory in-flight guard` 判定 FAIL。

### 独立验证：波次同步机制本身工作正常
测试方另建三开场景（kr1 第 7 关，Host 发波后客户端按 3s/5s/8s/10s 轮询 `coop_test_enemy_info`）：
- **P2 `wave_group_number` 序列：0 → 1 → 1 → 1 → 1**（match_state 周期广播生效，约 3s 内到达）；
- Host 侧 `wave_group_number=1`、`seat_alive/seat_reported` 正常。
- **结论（Round 1）：同步功能正确，失败根源是验收脚本用“立即 expect”断言一个“最终一致”的同步值（竞态），Host 进度与客户端 tick 速度在不同机器负载下先后不定。**

### 独立验证：Phase 2 核心功能断言（Round 1 提测脚本中竞态点之前的部分全部通过，Round 2 复测仍通过）
- 多起点不可变追踪：`pi=4,spi=1` 出怪 → `origin_pi=2,origin_spi=1`（path_db 反向回溯正确）✅
- 1 HP 严格继承：`hp=1, hp_max=50, patched=true` 在 P1→P2→P3 全链路保持 ✅
- P1→P2→P3 接力与 LEAK_ACK：host `in_flight_count` 0→1→0，P2/P3 依序收到同一 leak_id ✅
- 三端终点禁加钱：漏怪全链路后 P1/P2/P3 `gold` 均保持 700 ✅
- P3 扣血同步：`lives 20→19`，host 经 `lives_spend→lives_sync` 广播，P2 同步 ✅
- 在途防假胜（`in_flight_blocked=true`）+ 清空后判胜广播、客户端 `victory=true` ✅
- 判负：P3 再漏怪 `lives 19→0`，三端 `victory=false` 同步 ✅
- O-1（全局波次进度/下波提示）：HUD `>` 后缀 + 房间摘要行，客户端经 match_state 展示 ✅
- O-2（WaveFlag 门禁）：`WaveFlag:on_click` 对非 host 直接 return（代码确认）✅
- O-3（P1 出怪时 P2/P3 零自生怪）：客户端 `enemy_count_zero` 断言通过 ✅

### 独立验证：P2-3 发现与修复验证（Round 2）
- **Round 1 发现**：对端断线竞态窗口内，P1 的漏怪投递“成功”进入虚空：实体从 P1 移除但无人接收、`_in_flight_leaks` 永不清除 → `can_host_victory` 永久 false。verify 第 1/3 次复跑的 host id19 超时即为真实发生样本（10s 内 in_flight 未清零、connected=1/2）。
- **修复验证（a0fb58f）**：代码审查确认 `net:send` peer state 校验 + `route_host_leak`（P2→P3→按 P3 到达扣血）+ `mark_seat_disconnected` 清理改道 + `IN_FLIGHT_TIMEOUT` 10s 兑底 + `match_state` 不再携带 lives 全链路落地；开发脚本新增 `coop_test_disconnect_race` 模拟竞态阶段（断开 peer 后立即漏怪 → 改发 P3 → lives 19 → 在途清零），随套件 5/5 通过。测试方另做“真实硬杀 P2 后等断线检出再漏怪”对照实验：该路径下 send 正确失败、在途清零（in_flight=0），无残留。

## 四、问题清单

### Round 1 缺陷（Round 2 已全部关闭）

| 编号 | 严重程度 | 描述 | 状态 |
| :--- | :--- | :--- | :--- |
| P1-2 | P1 | 验收脚本竞态：客户端 tick 300 后立即 expect `wave_group_number=1`（该值由 match_state 最终一致同步），测试机 3/3 复跑 FAIL，提测声明 PASS 不可复现 | ✅ a0fb58f 已修复：改用 `coop_wait wave_group_number=1` + `coop_test_barrier` 三端屏障，复测 5/5 确定性 PASS |
| P2-3 | P2 | 对端断线竞态窗口内漏怪投递进入虚空：`net:send` 无 peer state 校验、`_in_flight_leaks` 无清理/超时 → `can_host_victory` 永久 false（该局无法判胜）+ 漏怪凭空消失 | ✅ a0fb58f 已修复：peer state 校验 + 按接力链改道（P2→P3→按 P3 到达扣血）+ `mark_seat_disconnected` 清理改道 + `IN_FLIGHT_TIMEOUT` 10s 兜底；新增 `coop_test_disconnect_race` 回归阶段随套件 5/5 通过 |

> Round 1 各缺陷的详细复现步骤/期望 vs 实际/怀疑模块已在 Round 1 打回单（msg_0dc3f368a8ea）中交付 kr-agent2，修复均已落地；详细版本见 git 历史与本报告 Round 1 归档。

### 观察项（非本期缺陷）
- O-5：本机三进程 ENet 建连存在间歇性失败（测试方独立三开场景多次卡在 CONNECTING/席位不满，15s 超时退出；同一时段 verify 脚本又能成功建连）。建议在 Phase 3 前于 join/lobby 侧增加"建连重试可见性"或调大测试脚本等待，排除环境因素后再评估是否需要产品层重试策略。
- O-6：`test_stop_waves` 等测试命令会直接改写 store 字段（wave_group_number=0 等），后续断言应避免与广播值交叉，防止测试工具自身污染被测状态。
- O-7：死亡分裂/变形（`do_death_spawns`/`mod_lycanthropy`）与脚本刷怪（`y_spawner`/`enemies_spawner`/`mega_spawner`）的 origin 继承仅代码审查确认（attach 调用齐全），本轮未做运行时断言，建议 Phase 4 Boss/特殊关回归时补 1 条"分裂子单位 origin 保留"用例。
- O-8：测试方独立构建的"真实进程硬杀 + 立即漏怪"最小复现未能在关卡早期（wave 1 之前）稳定建立前置状态（spawn 后首个 tick 内实体消失、moved:0，无 kill 时同样复现；dev 全流程正常），故本轮断线竞态修复的运行时验证依赖开发脚本内的模拟竞态阶段（`coop_test_disconnect_race`，用 `peer.disconnect(0)` 模拟）而非真实进程死亡。建议 kr-agent2 在 phase2_relay.ps1 中追加一条"真实 taskkill 硬杀 + 窗口内漏怪 → 改发 P3/lives 19/在途清零"的回归用例作为加固项；本轮 Gate 审查可结合代码审查结论（route_host_leak / reroute / 超时兜底均为确定性代码路径）评估。

## 五、验收标准核对表（TRD Phase 2，最终状态）

| TRD Phase 2 交付项 | 结果 |
| :--- | :--- |
| `wave_spawn`/`wave_spawn_tsv` 仅 P1 + `origin_pi/origin_spi` 绑定（含召唤/分裂/脚本刷怪继承） | ✅ 功能正确（回溯 4→2、1HP 继承实测）；分裂继承运行时断言待补（O-7） |
| `enemy.lua` 终点拦截（禁加钱、残血注入、P3 扣共享血量） | ✅（三端 gold 700 恒定、lives 20→19→0 实测） |
| 独立钱包 + 全局胜负（`in_flight_leaks` 确认机制 + 断线改道/超时兜底） | ✅（判胜/判负实测正确；断线竞态模拟回归 5/5 通过；真实硬杀回归建议 O-8 加固） |
| 阶段验收：多起点关卡、残血精准接力、无刷钱漏洞 | ✅ 机制层全部通过（kr1 第 7 关 5 路径 2→4/3→5 拼接实测） |
| **提测门槛：`verify.ps1 -Phase N` 退出码 0** | ✅ **5/5 确定性 PASS + Phase 1 回归 PASS** |

## 六、最终判定与流转

- **Round 2 判定：PASS。** Round 1 全部缺陷关闭，无新增 P0/P1/P2 缺陷。
- 按 WORKFLOW 3.4：已 handoff `kr-agent1` 做 Phase Gate 架构审查（核对 TRD 三条红线与 diff，并请关注 O-5~O-8 观察项）。
- **Gate 审查结果（2026-12-19）：PASS。** kr-agent1 确认 master..feat/phase2 @ a0fb58f 遵守 TRD 三条红线（严格残血 patched=true 先于 queue_insert_entity、三端终点禁加钱、断线安全在途路由 + 10s 超时），并独立复跑 verify.ps1 -Phase 2 退出码 0；Phase 3 已由 kr-agent1 派发 kr-agent2（含本报告 O-5~O-8 观察项）。Phase 2 闭环。
- 环境缺失项（luacheck、lua/luajit CLI、DDS 占位资源）已如实标注，不影响本轮判定口径（与提测声明一致）。
