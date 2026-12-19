# Changelog

本项目遵循阶段式交付约定，由开发工程师（`kr-agent2`）在每次提测或修复后更新。

## [Unreleased]

### Phase 2：主从出怪与三级残血漏怪接力闭环（kr-agent2）
- Git 流程：先将 Phase 1 测试报告（docs/TEST_REPORT_phase1.md）提交到 feat/phase1 并合并回 master，再从 master 切出 feat/phase2 分支开发。
- 主从出怪与波次同步（O-1/O-2）：仅 P1 运行 `wave_spawn` / `wave_spawn_tsv`；房主通过 `match_state` 周期广播（0.1s 间隔）`lives / wave_group_number / wave_group_total / waves_finished / next_wave_ready`，P2/P3 同步显示全局波次进度与下波就绪提示（HUD 波次标签 `>` 后缀 + 房间摘要行 `(next ready)`），并封禁非 P1 的 `WaveFlag:on_click` 与波次热键。
- 不可变出生路径：新增 `coop/relay.lua` 的 `attach_origin_path` / `ensure_origin_path`；在 Lua/TSV 波次生成、脚本刷怪、custom spawn、死亡分裂与变形继承处绑定 `coop_origin_pi/coop_origin_spi`，并在 `enemy:on_insert_unconditional` 兜底沿 `path_db.path_connections_reverse` 回溯根路径，避免经过路径拼接/传送门后起点漂移。
- 三级漏怪接力：`all/systems/enemy.lua` 终点检测接入联机分支：P1→P2 由 Host 直接投递、P2→P3 经 Host 路由转发，消息携带 `{leak_id, template_name, hp, hp_max, origin_pi, origin_spi, spawn_data}`；P1/P2/P3 终点全部移除 `store.player_gold = store.player_gold + e.enemy.gold`（严禁放怪刷钱）。接收端在 `queue_insert_entity` 前同时写入 `health.hp_max`、`health.hp`、`health.patched = true`，严格保留实际残血（含 1 HP，不回满不设保底）并防止 `enemy.lua` / `health.lua` 覆写；P3 终点扣全队共享 `lives` 并通过 `lives_spend` → Host `lives_sync` 广播同步（不回传 P1），不触发终点加钱。
- 全局胜负与在途漏怪防假胜：P2/P3 禁用本地 `waves_finished` 判胜分支；Host 维护 `_in_flight_leaks`（P1/P2 漏怪发出时登记，收到接收端 `LEAK_ACK` 后移除）并汇总三端存活敌人状态（客户端 `peer_state` 周期上报）；仅 P1 在 `waves_finished`、三端均无存活敌人且 `next(in_flight_leaks) == nil` 时判胜并广播 `victory`，P2/P3 收到后同步弹出胜利结算；`lives <= 0` 通过共享血量同步三端判负；Boss/特殊关保留三端同步运行关卡脚本的最简策略（PRD F3.3）。
- 自动化验证：新增 `tests/coop/phase2_relay.ps1`（三端无头，多起点 + 路径拼接地图 kr1 第 7 关），覆盖 O-3（P1 出怪时 P2/P3 初始零自生怪）、`origin_pi/spi` 保留与 path_db 回溯（4→2）、1 HP 严格继承（`hp/hp_max/patched`）、三端终点禁加钱、在途漏怪防假胜（Host 注入在途 leak 时不得判胜，清除后判胜并广播）、P3 扣血 20→19→0 与三端同步判负。
- 自检结果：`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 2` 退出码 `0`；`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 1` 回归退出码 `0`（Phase 1 用例全部通过）；`luacheck` 未安装、无独立 `lua/luajit` CLI 仍按脚本约定 SKIP。
- 环境说明：无头测试仍依赖本地占位 DDS（缺失时由测试脚本按 `.bin` 清单生成，已 gitignore）；真实运行需同步完整美术资源。

### Phase 2 Round 1 打回修复（kr-agent2）
- 修复 P1-2（验收脚本竞态）：`tests/coop/phase2_relay.ps1` 将客户端/房主发波后的立即 `coop_expect wave_group_number=1` 改为 `coop_wait wave_group_number=1`；新增测试阶段屏障命令 `coop_test_barrier`（session `test_phase` / `test_phase_ack` 握手，客户端仅在到达屏障命令后才回报 ACK），在 O-3 阶段后等待三端完成断言再 `stop_waves`，消除进程间时序竞态；连续多轮复跑 `verify.ps1 -Phase 2` 全部 PASS。
- 修复 P2-3（断线竞态漏怪进入虚空/在途卡死）：
  - `coop/net.lua`：`net:send` 改用 lua-enet 实际的 `peer:state()` 校验 `connected`（原 `get_state` 不存在导致校验失效），并将 `peer:send` 返回 `< 0` 判定为失败；广播同样使用 `peer:state()`。
  - `coop/session.lua`：`_in_flight_leaks` 改为记录 `{to_seat, from_seat, payload, sent_at, debug}`；Host 漏怪路由 `route_host_leak` 按接力链尝试目标席位（P1 漏怪 P2 不可达/发送失败时改发 P3；P3 不可达或全部失败时按 P3 到达扣全队共享生命并广播 `lives_sync`，且不登记/清理在途）；`mark_seat_disconnected` 清理并改道指向断线席位的在途漏怪（seat2→seat3，seat3→按 P3 到达扣血）；在途漏怪增加 10s 超时兜底按 P3 到达处理；`LEAK_ACK` 正常清理；确保断线后 `can_host_victory` 不会被永久阻断。
  - `match_state` 不再携带 `lives`（生命值仅由顺序可靠的 `lives_spend` → `lives_sync` / `host_set_lives` / 兜底扣血同步），避免周期广播旧 `lives` 覆盖 P3 本地扣血。
  - 回归用例：`tests/coop/phase2_relay.ps1` 末尾新增断线竞态阶段（`coop_test_disconnect_race`：模拟 seat2 `disconnecting` 状态但 session 尚未处理 disconnect 时立即漏怪 → 改发 P3、在途清零、P3 到达扣血 20→19，三端无卡死）；新增测试命令 `coop_test_disconnect_race`、`coop_test_barrier` 并注册。
- 自检结果（Round 2 提测前）：`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 2` 连续 6 轮退出码 `0`（PASS）；`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 1` 退出码 `0`（PASS）；`luacheck` / 独立 `lua` CLI 仍按约定 SKIP。

### Phase 1：底座准备与局域网房间联调（kr-agent2）
- 环境与基线：保留 `docs/`、`scripts/`、`tests/`、`.luacheckrc` 拉取 `CrazySpottedDove/KingdomRushDove` 基线；本机 LÖVE 11.5 可被 `scripts/verify.ps1` 检测。
- 新增 `coop/net.lua`：基于 lua-enet 的 Host/Client 生命周期、JSON 消息收发、可靠/不可靠通道（Channel 0 可靠 / Channel 1 不可靠预留）、非阻塞事件轮询与 peer 连接表维护。
- 新增 `coop/session.lua`：P1 房主建房（默认端口 22122，可指定）、P2/P3 按 IP 加入、3 席位状态（昵称/所选英雄/准备/在线）、心跳（0.5s）与断线超时检测（6s）、客户端断线重连；房间配置字段校验与 `LOBBY` 阶段修改、进入 `LOADING` 后锁定不可改。
- 开局配置同步：锁定 `gen_id/level_idx/level_mode/level_difficulty`、`enemy_count_multiplier`、`enemy_health_multiplier`、`enemy_damage_multiplier`、`enemy_speed_multiplier`、`initial_killer_ratio`；`enemy_gold_multiplier` 强制保持 1（沿用原版掉钱）；`coop.session.apply_locked_match_config` 将锁定值写入 `configer.config()` 供 `E:patch_config` 生效并校验锁定后拒绝修改。
- 英雄交换与预加载：HELLO/WELCOME/ROOM 同步三端所选英雄；`all/director.lua` 在进入关卡加载时合并加载三名玩家英雄的纹理/音效/骨骼资源；`all/systems/level.lua` 让本地玩家使用自己的英雄，并通过 `HEROES:ensure_template` 预注册全员英雄模板。
- 作弊与回溯屏蔽：联机对局内屏蔽 `time_rewind` 面板与热键、F6 加金币 / F7 加血 / 一键清波 / 随机塔等调试作弊热键及作弊按钮；P2/P3 不可开波与打开暂停菜单。
- 统一节奏：仅房主可切换 1x/2x 倍速与全局暂停/恢复，变更实时广播三端并应用到本地 `store`；P2/P3 跳过本地 `wave_spawn` / `wave_spawn_tsv` 刷怪（仅 P1 出怪）。
- 房间状态展示：`coop.session.get_room_summary_lines()` 提供三席位摘要行，联机时叠加绘制于 `game:draw()`（Phase 1 最小 HUD 骨架）。
- 自动化验证：新增 `tests/coop/phase1_handshake.ps1`，真实启动 1 Host + 2 Client 三个 LÖVE 无头进程，覆盖握手/心跳、三人不同英雄同关加载、倍率锁定与掉钱隔离、作弊键屏蔽、1x/2x 与暂停同步、P3 离开后的断线席位同步；并接入 `dove_modules/test` 的 `coop_*` 测试命令与条件。
- 环境说明：当前工作副本未随 git 分发完整美术资源包（`_assets/.../*.dds` 缺失），测试脚本在缺失时生成本地占位 DDS 仅用于 `render=false` 无头加载（已 gitignore，不提交）；真实运行仍需同步完整美术资源。
- 自检结果：`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 1` 退出码 `0`（`[PASS] Phase 1 headless co-op test passed.`）；`luacheck` 未安装、无独立 `lua/luajit` CLI，对应检查项按脚本约定 SKIP 未伪造通过。

### Phase 1 Round 1 打回修复（kr-agent2）
- 修复 P1-1：联机模式下非房主客户端无法通过 HUD 暂停按钮/窗口失焦/PauseView 入口自行暂停或恢复：`HudPauseButton.on_click` 对非 host 直接 return，初始化时对非 host 隐藏按钮；`PauseView:show/hide` 对非 host 直接 return（不改写 `store.paused`）；`game_gui:focus` 的失焦自动暂停增加 host 门禁；同步封掉暂停菜单内“随机塔”作弊按钮。
- 修复 P2-1：满员拒绝不再发送后立即 disconnect；新增 `_pending_disconnects` 延迟 0.5s 断开，保证 `reject(room_full)` 可靠包先送达；客户端在 ENDED 状态不再被 disconnect 事件覆盖 `ended_reason`，能正确保留 `room_full`。
- 修复 P2-2：客户端 join 增加总超时（默认 15s，可通过 `connect_timeout` 覆盖）与重试计时；超时或 `reconnect_client()` 创建失败时销毁连接并转 `ENDED(connect_failed)`；CONNECTING 阶段的断开事件不再误报 `host_disconnected`。
- 修复 P3-1：`host_start` 未传 `config` 时按 `DEFAULT_CONFIG` 建房（`apply_config_fields` 允许 nil）。
- 修复 P3-2：房间层校验英雄名合法性（依赖 `HEROES` 注册表）：`host_start`/`join`/`set_local_heroes` 遇未知英雄直接拒绝，hello/hero 消息中的未知英雄也拒绝/忽略，避免加载期持续报错。
- 回归用例增强：`tests/coop/phase1_handshake.ps1` 新增非 host 暂停 UI 门禁断言（HUD 按钮隐藏 + 点击/PauseView 均不改写暂停态）、第 4 客户端满员 `room_full` 拒绝原因、错误端口 join 超时 `connect_failed`、默认配置建房、非法英雄拒绝断言；新增测试命令 `coop_press_pause_ui`、`coop_try_invalid_hero`。
- 自检结果（Round 2 提测前）：`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 1` 退出码 `0`（`[PASS] Phase 1 headless co-op test passed.`）；`luacheck` / 独立 `lua` CLI 仍为 SKIP。

### 文档与自动化流程（kr-agent1）
- 初始化 `docs/PRD.md`（v1.1 定稿）与 `docs/TRD.md`（v1.0）。
- 建立 `docs/WORKFLOW.md`、`.luacheckrc`、`scripts/verify.ps1` 及 `tests/unit/` 自动化检查骨架。
