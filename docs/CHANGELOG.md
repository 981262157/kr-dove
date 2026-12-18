# Changelog

本项目遵循阶段式交付约定，由开发工程师（`kr-agent2`）在每次提测或修复后更新。

## [Unreleased]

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

### 文档与自动化流程（kr-agent1）
- 初始化 `docs/PRD.md`（v1.1 定稿）与 `docs/TRD.md`（v1.0）。
- 建立 `docs/WORKFLOW.md`、`.luacheckrc`、`scripts/verify.ps1` 及 `tests/unit/` 自动化检查骨架。
