# kr 项目 Phase 1 测试报告（TEST_REPORT_phase1.md）

> **测试人**：kr-agent3（测试工程师）
> **测试时间**：2026-12-18 15:00 ~ 15:55（Round 1：15:00~15:25 / Round 2 复测：15:40~15:55）
> **被测版本**：
> - Round 1：`feat/phase1` @ `0646aa6`（feat(phase1): 局域网三人房间同步与配置锁定）→ **FAIL，Round 1 打回**
> - Round 2：`feat/phase1` @ `c91e293`（fix(phase1): 修复暂停门禁、满员拒绝、join 超时与房间校验）→ **PASS**
> **验收依据**：PRD v1.1（F1.1 / F1.2 / F1.3 / F2.1 / F2.2 / F2.3 / F3.2）与 TRD v1.0 Phase 1 目标
> **最终结论**：**PASS（Round 2 通过）** —— Round 1 提出的 P1-1 / P2-1 / P2-2 / P3-1 / P3-2 五项缺陷全部修复并经独立复测确认；已按 WORKFLOW 3.4 handoff kr-agent1 做 Phase Gate 架构审查。

---

## 一、测试环境（缺失项如实标注，未伪造通过）

| 检查项 | 状态 | 说明 |
| :--- | :--- | :--- |
| LÖVE 11.5（lovec.exe） | ✅ 可用 | `C:\Users\A\AppData\Local\Programs\LOVE\lovec.exe`，无头 `-test` 模式正常 |
| luacheck | ⚠️ SKIP | 未安装，静态检查未执行（提测说明已如实标注） |
| lua / luajit CLI | ⚠️ SKIP | 未安装，纯 Lua 单元测试未执行 |
| 美术资源 DDS | ⚠️ 占位 | 仓库未分发 DDS；`phase1_handshake.ps1` 依 `.bin` 清单生成本地占位 DDS（gitignore），仅支撑 `render=false` 无头加载 |
| 测试脚本 | ✅ | `tests/coop/phase1_handshake.ps1`（开发提供，Round 2 已扩展断言）+ 测试方独立边界/异常用例 E1~E10（驱动脚本与 JSONL 存于 `%TEMP%\kr_test_edge\`，可随报告索取） |

## 二、正常流程验证（独立重跑）

- Round 1（@0646aa6）：`verify.ps1 -Phase 1` → PASS（退出码 0）。
- Round 2（@c91e293）：`verify.ps1 -Phase 1` → **PASS（退出码 0）**，开发新增断言全部通过：非房主 pause-UI 门禁（`pause_blocked`）、第 4 客户端 `room_full`、join 超时 `connect_failed`、默认配置建房、非法英雄房间层拒绝。
- 三端真实进程握手全链路确认：建房 → 双客户端加入 → 房间配置（倍率）下发 → 锁定 → 三人同关进入 IN_GAME → `configer` 全局生效且 `enemy_gold_multiplier` 强制保持 1（提测用例故意传 `enemy_gold_multiplier:3`，拦截有效）→ 全员英雄模板预加载 → 作弊键（F6/F7/回溯）屏蔽 → 房主 2x/暂停广播同步 → P3 离开后双端席位同步。
- 代码抽查（两轮）：仅 P1 出怪门禁（`wave_spawn`/`wave_spawn_tsv:init` 对 `seat ~= 1` 返回 false）、`time_rewind` 入口联机屏蔽、director 全员英雄资源预加载、终点不加钱（Phase 2 范围未动 `enemy.lua`，符合分期计划）。

## 三、独立边界 / 异常用例结果

### Round 1（@0646aa6，10 组）

| # | 用例 | 期望 | 实际 | 判定 |
| :--- | :--- | :--- | :--- | :--- |
| E1 | 房主开局传 `enemy_count_multiplier=0` | 拒绝建房 | `invalid enemy_count_multiplier` | ✅ |
| E2 | LOBBY 内 `initial_killer_ratio=1.5` | 拒绝修改 | `invalid initial_killer_ratio` | ✅ |
| E2b | `initial_killer_ratio=0`（边界） | 接受 | 接受，ratio=0 | ✅ |
| E2c | `enemy_count_multiplier=10.5` | 拒绝 | 拒绝 | ✅ |
| E2d | `enemy_count_multiplier=10`（边界） | 接受 | 接受 | ✅ |
| E2e | 房主篡改 `enemy_gold_multiplier=5` | 字段丢弃、掉钱保持原版 | 字段剔除；configer 强制 1 | ✅ |
| E3 | LOBBY 阶段 `coop_set_speed(2)` | 拒绝 | `speed only allowed in game` | ✅ |
| E4 | 满员后第 4 客户端加入 | 拒绝并告知 `room_full` | 客户端被断开进 ENDED，但 reject 消息丢失，`ended_reason=host_disconnected` | ⚠️ → P2-1 |
| E5 | 客户端进程硬杀（无 bye） | Host 约 6s 检出 | Host 6s 内标记席位断开，connected 2→1 | ✅ |
| E6 | Host 进程硬杀 | 客户端约 6s 后 ENDED | `ended_reason=heartbeat_timeout` | ✅ |
| E7 | 客户端调用 `coop_set_config` / `coop_set_speed` | 非 host 拒绝 | `only host can change ...` | ✅ |
| E8 | 加入不可达 host/IP/端口 | 有超时与失败反馈 | 永久卡 CONNECTING，无限 2.5s 重连 | ❌ → P2-2 |
| E9 | 客户端携带不存在英雄名加入进关 | 入房/开局前校验拒绝 | 不崩溃但资源加载持续报错、英雄不可用 | ⚠️ → P3-2 |
| E10 | `coop_host` 不传 `config` | 走默认配置建房 | `config must be a table` 建房失败 | ⚠️ → P3-1 |

> Round 1 另发现 P1-1（暂停菜单未对非房主屏蔽，代码审查 + CHANGELOG 声明比对确认）。

### Round 2 复测（@c91e293，修复验证）

| 项 | 复测方式 | 结果 |
| :--- | :--- | :--- |
| **P1-1** 暂停门禁 | 代码审查（`game_gui.lua`：HUD 暂停按钮非房主 `hidden=true` 且 `on_click` 拦截、`PauseView:show/hide` 非 host 直接 return、`game_gui:focus` 加门禁、随机塔按钮同封）+ 独立三开运行时验证（P2 端 `pause_blocked=true`、`hud_pause_hidden=true`、作弊仍屏蔽、命令零失败） | ✅ 已修复 |
| **P2-1** reject 丢失 | 独立复测 E4：满员后 P4 → `state=ENDED, ended_reason=room_full`（`coop_expect` 断言通过，reason 不再被断开覆盖）；host 侧席位仍为 3 人 | ✅ 已修复 |
| **P2-2** join 无超时 | 独立复测 E8（显式 1s 超时）：ENDED `connect_failed`，无命令失败；默认超时（15s）实测 ~16.3s 转 `connect_failed`；另确认 `reconnect_client` 失败不再留下 `_net=nil` 卡死 | ✅ 已修复 |
| **P3-1** 默认配置建房 | 独立复测 E10：不传 config → LOBBY 成功，默认配置正确 | ✅ 已修复 |
| **P3-2** 英雄名校验 | 独立复测 E9：join 层即拒绝 `unknown hero: hero_not_exist`；代码确认 `host_start`/`join`/`set_local_heroes`/`handle_hello`（reject invalid_hero + 延迟断开）/hero 消息五处校验 | ✅ 已修复 |
| 回归保护 | E1/E2/E3 配置校验、E5/E6 双向硬杀心跳检出、E7 非 host 权限、握手全链路在 c91e293 上全部复跑通过 | ✅ 无回归 |

## 四、问题清单

### Round 1 缺陷（本轮已全部关闭）

| 编号 | 严重程度 | 描述 | 状态 |
| :--- | :--- | :--- | :--- |
| P1-1 | P1 | 联机模式下 P2/P3 仍可通过 HUD 暂停按钮自行暂停/恢复（`HudPauseButton.on_click`/`PauseView:show/hide` 无 coop 门禁），本地仿真冻结与全队节奏脱节，违反 F3.2 | ✅ c91e293 已修复并复测 |
| P2-1 | P2 | 满员拒绝 `reject(room_full)` 因立即 `enet_peer_disconnect` 不可达，客户端只能得到 `host_disconnected` | ✅ 已修复（延迟 0.5s 断开 + 客户端 ENDED 原因保护），复测通过 |
| P2-2 | P2 | 客户端加入不可达 host 永久 CONNECTING：无 join 总超时、`reconnect_client` 失败时 `_net=nil` 静默卡死 | ✅ 已修复（默认 15s 超时/可覆盖，重连失败转 `connect_failed`），复测通过 |
| P3-1 | P3 | `host_start` 强制要求 `opts.config`，默认配置不可用 | ✅ 已修复（nil 按默认配置处理），复测通过 |
| P3-2 | P3 | 英雄名未在房间层校验，无效英雄静默入房、加载期持续报错 | ✅ 已修复（五处校验），复测通过 |

### 观察项（非本期缺陷，Phase 2 提醒）
- O-1：P2/P3 的"全局波次进度 / 下波提示"（F3.1 后半句）本期未实现，属 Phase 2 主从出怪范围，建议随 Phase 2 用例覆盖。
- O-2：客户端 `WaveFlag:on_click` 仍会写 `store.send_next_wave=true`（当前客户端 wave_spawn 已禁用故无实效）；Phase 2 接管波次控制时请勿遗漏对该入口的 coop 门禁。
- O-3：建议在 Phase 2 回归中补充显式断言：IN_GAME 运行数秒后 P2/P3 `enemy` 实体数为 0（"仅 P1 出怪"目前为代码层保证 + 握手间接覆盖）。
- O-4：`find_invalid_hero` 依赖 `heroes.registry` 初始化（会按需 `pcall(HEROES.init)`），Phase 2 若英雄注册表延迟初始化需关注首包校验时机。

## 五、验收标准核对表（TRD Phase 1，最终状态）

| TRD Phase 1 交付项 | 结果 |
| :--- | :--- |
| `coop/net.lua` + `coop/session.lua` 骨架：建房/IP 加入/心跳/3 席位状态 | ✅（含硬杀断线双向检出 E5/E6、join 超时 E8、满员拒绝 E4） |
| 开局参数同步与锁定（关卡/难度/倍率，掉钱保持原版） | ✅（含 6 项配置校验边界 E1~E2e、默认配置 E10） |
| 3 人 `selected_hero` 交换与预加载 | ✅（含无效英雄校验 P3-2） |
| 联机屏蔽 `time_rewind` 与作弊热键 | ✅（含随机塔按钮） |
| 统一 1x/2x 倍速与暂停控制（P1 广播，P2/P3 入口封禁） | ✅（P1-1 修复后复测通过） |
| 阶段验收：本地三开同步进关、不同英雄、不崩溃 | ✅ |

## 六、最终判定与流转

- **Round 2 判定：PASS。** 无未关闭的 P0/P1/P2/P3 缺陷。
- 按 WORKFLOW 3.4：已 handoff `kr-agent1` 做 Phase Gate 架构审查（msg_76b84bda738e）。
- **Gate 审查结果（2026-12-18）：PASS。** kr-agent1 确认 c91e293 遵守 TRD 三条红线（本地权威仿真非锁步、联机逻辑收敛 coop/ 钩子注入、enemy.lua 无 Phase 2+ 越界），并已独立复跑 verify.ps1 -Phase 1 退出码 0；Phase 2 已由 kr-agent1 派发 kr-agent2（含本报告 O-1~O-4 观察项）。Phase 1 闭环。
- 环境缺失项（luacheck、lua/luajit CLI、DDS 占位资源）已如实标注，不影响本轮判定口径（与提测声明一致）。
