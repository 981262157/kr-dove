# Kingdom Rush 三人接力联机版 — 技术架构文档（TRD）

> **文档状态**：v1.0  
> **关联需求**：[PRD.md](./PRD.md)（v1.1 已定稿）  
> **代码底座**：`CrazySpottedDove/KingdomRushDove`（LÖVE 11.5 / LuaJIT）  
> **编写约束**：本文档仅包含技术选型、系统架构、接口契约（函数签名/消息结构示例）、分期计划与风险控制，不包含具体业务实现代码。

---

## 1. 技术选型与架构决策

### 1.1 底座与同步模型选型
| 维度 | 选型方案 | 核心依据 |
| :--- | :--- | :--- |
| **游戏引擎与代码库** | `CrazySpottedDove/KingdomRushDove`（LÖVE 11.5） | 源码完整（含 `main.lua` / `conf.lua` / `all/systems/*`），模块化程度高，原生自带 `configer` 倍率引擎与无头测试框架（`-test`），可直接本地多开或无头联调。 |
| **联机同步架构** | **本地权威仿真 + 漏怪事件接力 + 按需视觉快照** | **严禁走 Lockstep 帧同步**：Dove 版高度依赖模块级全局单例（`simulation`、`entity_db`、`path_db`、`seek`），且存在全局 `math.random` 与 LuaJIT `pairs()` 遍历非确定性；单进程维护三份独立 `store` 或跨端强帧同步改造成本极高且极易 Desync。 |
| **网络传输层** | **LÖVE 11.5 内置 `lua-enet`**（可选 `luasocket` UDP 局域网广播发现） | `enet` 提供基于 UDP 的多通道传输（可靠有序通道 + 不可靠通道），天然契合“关键游戏事件必须可靠、高频观战帧允许丢包”的混合流量模型，且免除第三方 C 扩展编译。 |
| **网络拓扑** | **星型拓扑（P1 兼任 Host + State Hub，P2/P3 为 Client）** | 局域网场景下零额外部署成本；所有跨端消息（如 P2→P3 漏怪、分红广播、互转金币、观战帧转发）统一经 P1 路由或直转，便于由 P1 维护全局一致状态（波次、生命值、分红占比 `x`、胜负裁决）。 |
| **观战压缩** | **LÖVE 内置 `love.data.compress("string", "lz4", ...)`** | 对 `store.render_frames` 中的非静态渲染帧表序列化后进行 LZ4 实时压缩，CPU 开销极低，20 Hz 推流带宽控制在几十 KB/s 量级。 |

### 1.2 逻辑架构总览

```text
+-----------------------------------------------------------------------------------+
|                               P1 (Host / 前排主控)                                 |
|  [wave_spawn (仅P1)] -> [local simulation] --(漏怪: Reliable)--> 路由转发给 P2      |
|  [房间配置 & 倍率锁定]   [分红比例 x 主控]    <-(状态/观战/转账)-- P2 / P3          |
+-------------------------------------+---------------------------------------------+
                                      | ENet (Ch0: 控制/经济/漏怪 Reliable, Ch1: 观战 Unreliable)
              +-----------------------+-----------------------+
              v                                               v
+-----------------------------------+           +-----------------------------------+
|         P2 (Client / 中继)        |           |         P3 (Client / 兜底)        |
| [local simulation (无wave_spawn)] |           | [local simulation (无wave_spawn)] |
| 接P1漏怪 -> 漏出经Host转P3        |           | 接P2漏怪 -> 终点扣全队lives并广播  |
+-----------------------------------+           +-----------------------------------+
```

### 1.3 ENet 通道规划
| 通道 ID | 可靠性模式 | 承载消息类型 |
| :--- | :--- | :--- |
| **Channel 0** | `reliable`（有序可靠） | 房间握手与英雄列表交换、开局配置下发、波次/倍速/暂停同步、**漏怪接力实体**、生命值扣除、**击杀分红批次**、**分红比例 `x` 变更**、**100G 转账**、胜负判定 |
| **Channel 1** | `unsequenced` / `unreliable` | **按需观战视觉帧快照**（15~20 Hz）、队友摘要心跳（2 Hz） |

---

## 2. 核心模块改造与接口契约（函数签名示例）

### 2.1 新增联机模块建议结构（`coop/`）
为最小化侵入 Dove 原版代码，所有联机逻辑收敛至新建目录 `coop/`，原版系统仅在关键钩子处注入调用：
- `coop/net.lua`：ENet Host/Client 生命周期、消息编解码、心跳与断线检测。
- `coop/session.lua`：房间状态机（`LOBBY` → `LOADING` → `IN_GAME` → `ENDED`）、席位分配（P1/P2/P3）、锁定开局配置、记录在途漏怪计数器（`in_flight_leaks`）。
- `coop/economy.lua`：动态分红比例 `x` 状态与整数拆分、tick 级分红批量聚合、100G 转账幂等去重。
- `coop/spectate.lua`：观战订阅状态、动态 `render_frames` 过滤打包/解压还原、只读输入锁。

### 2.2 模块接口与原版钩子映射

#### A. 房间握手、倍率锁定与全员英雄预加载
- **挂载点**：`all/director.lua`、`all/systems/level.lua`、`all/entity_db.lua`
- **关键约束**：
  1. 开局前在 `LOBBY` 阶段允许 P1 调整 `enemy_count_multiplier`、`enemy_health_multiplier`、`enemy_damage_multiplier`、`enemy_speed_multiplier`，进入 `LOADING` 阶段后**立即冻结**，通过 `E:patch_config(config)` 在三端统一下发应用，局内屏蔽配置变更。
  2. 怪物掉钱沿用原版配置，保持 `enemy_gold_multiplier = 1.0`（或原版默认难度系数）。
  3. 读取三名玩家的 `selected_hero` 列表，在关卡初始化加载时通过 `HEROES:get(...)` / `HEROES:ensure_template(...)` 预加载全部三人英雄的贴图集、骨骼（exoskeleton）与音效。
  4. 联机模式下强制禁用 `dove_modules/time_rewind.lua` 入口与调试作弊快捷键（F6 加钱 / F7 加血 / 强行切波）。
- **函数签名示例**：
  ```lua
  -- 应用房主下发的锁定开局配置并预加载全员英雄资源
  function coop_session.apply_locked_match_config(match_cfg, hero_list) -> boolean
  ```

#### B. 主从出怪与特殊关卡策略
- **挂载点**：`all/systems/wave_spawn.lua`、`all/systems/wave_spawn_tsv.lua`、`all/systems/level.lua`
- **关键约束**：
  1. `wave_spawn:init(store)` 与 `wave_spawn_tsv:init(store)` 仅在 `seat_id == 1`（P1）时创建并推进出怪协程；P2/P3 跳过波次协程，仅接收 P1 广播的波次编号、提示图标、统一倍速与暂停状态。
  2. **多起点不可变追踪**：在 P1 生成怪物时立即写入 `e.nav_path.origin_pi = pi` 与 `e.nav_path.origin_spi = spi`；在分裂/召唤子单位脚本中继承母体的 `origin_pi` / `origin_spi`（若缺失则通过 `path_db` 向上追溯源路径）。
  3. **Boss / 特殊剧情关（V1 极简策略）**：`store.level.update` 中的地形机关与 Boss 出场脚本在三端各自同步运行，不做跨端 Boss 脚本拆解；P1 波次产出的常规怪仍走接力链路。
- **函数签名示例**：
  ```lua
  -- 为新生成或召唤的敌方实体绑定不可变原始出怪口
  function coop_relay.attach_origin_path(entity, origin_pi, origin_spi) -> nil
  ```

#### C. 漏怪接力与残血继承（高危钩子）
- **挂载点**：`all/systems/enemy.lua`、`all/systems/health.lua`、`all/path_db.lua`
- **关键约束**：
  1. **严禁终点加钱**：在 `all/systems/enemy.lua` 的终点判定（`end_node <= node_index and not P.path_connections[pi] and e.enemy.remove_at_goal_line`）处，联机模式下**彻底屏蔽** `store.player_gold = store.player_gold + e.enemy.gold`。
  2. **接力路由**：
     - P1 / P2 漏怪：拦截 `store.lives` 扣减，序列化 `{ leak_id, template_name, hp, hp_max, origin_pi, origin_spi, spawn_data }` 发送至下家并移除本地实体。
     - P3 漏怪：扣减 `store.lives`，广播最新 `lives` 给 P1/P2，直接移除实体（不回传 P1）。
  3. **严格继承实际残血（源码双点防重置）**：
     - Dove 的 `enemy:on_insert_unconditional`（会检测 `not entity.health.patched` 并重置 `hp = hp_max` 且可能叠加高难度血量缩放）以及 `health:on_insert_unconditional`（会检测 `not entity.health.hp` 并重置 `hp = hp_max`）都会覆写血量。
     - 因此接收端注入漏怪实体前，**必须同时赋值** `e.health.hp_max`、`e.health.hp`（严格保留原值，哪怕为 `1`）以及 `e.health.patched = true`，然后再调用 `simulation:queue_insert_entity(e)`。
- **函数签名示例**：
  ```lua
  -- 打包本地漏怪并经由Host投递至下一位玩家
  function coop_relay.forward_leaked_enemy(store, entity, target_seat) -> leak_id

  -- 接收端按原出生路径与严格残血复活漏怪实体
  function coop_relay.spawn_leaked_enemy(store, leak_payload) -> entity
  ```

#### D. 经济系统（动态分红 `x` + 100G 互转）
- **挂载点**：`all/systems/enemy.lua`（击杀分支）、`all/wave_utils.lua`（`next_wave_reward`）、`all-desktop/game_gui.lua`（经济与转账 HUD）
- **核心算法与边界**：
  1. **击杀分红拆分（按击杀者占比 `x`）**：
     - 设原版掉落总金币为 `G = e.enemy.gold`，当前全局生效 `killer_ratio = x`（`0.0 ~ 1.0`，建议界面以 `0% ~ 100%` 整数滑块/步进 `5%` 呈现）。
     - 每位队友分红：`ally_gold = math.floor(G * (1 - x) / 2)`
     - 击杀者实得：`killer_gold = G - 2 * ally_gold`（余数归击杀者，严格保证 `killer_gold + 2 * ally_gold == G`）。
     - **Tick 级合并广播**：在 `simulation:on_update` 每个 tick 末将本帧所有击杀产生的队友分红汇总为一条 `NET_BOUNTY_BATCH` 广播，避免 AOE 清兵瞬间产生大量网络小包。
  2. **局内修改分红权限**：仅 `seat_id == 1`（P1 房主）面板开放调节入口，修改后携带递增 `ratio_seq` 广播三端，新 `x` 对后续新击杀生效并弹出全员 Toast 提示。
  3. **提前召波奖励**：P1 调用 `W.next_wave_reward(store, group, remaining_secs)` 时，奖励 `R` 同样按上述 `(x, (1-x)/2, (1-x)/2)` 拆分入账，并向 P2/P3 同步 `remaining_secs` 以推进其 `tower_miners` 等计时类建筑冷却。
  4. **局内 100G 互转（零手续费）**：
     - 发送端校验 `store.player_gold >= 100` 且处于防连点保护外，立即本地扣除 `100`，生成唯一 `tx_id = seat_id .. ":" .. seq` 发送 `NET_GOLD_TRANSFER`。
     - 接收端校验 `tx_id` 未处理过后增加 `store.player_gold = store.player_gold + 100` 并触发 HUD 到账浮字提示；Host 对已处理 `tx_id` 做幂等去重表。
- **函数签名示例**：
  ```lua
  -- 计算单次赏金分配结果（严格守恒）
  function coop_economy.split_bounty(total_gold, killer_ratio_x) -> killer_gold, ally_gold

  -- 房主修改局内击杀分红占比并全员同步
  function coop_economy.host_set_killer_ratio(new_x) -> boolean

  -- 向指定队友零手续费转账固定 100 金币
  function coop_economy.transfer_100_gold(store, target_seat) -> boolean
  ```

#### E. 按需只读观战与全局胜负裁决
- **挂载点**：`all/systems/render.lua`、`all/game.lua`（`game:draw_game`）、`all-desktop/game_gui.lua`、`all/systems/level.lua`
- **关键约束**：
  1. **后台仿真不断**：`spectating_seat ~= local_seat` 时，`simulation:update()` 照常全速推进本地防线。
  2. **按需快照推流**：仅当有人订阅 `spectate_subscribe(target_seat)` 时，目标端才在 `render` 系统后提取动态可见帧（剔除静态背景地形帧，压缩字段 `{img, pos, offset, r, scale, flip_x, alpha, z, sort_y, hp_ratio}`）并用 LZ4 压缩以 15~20 Hz 推流。
  3. **输入与音效隔离**：`game_gui` 在 `is_spectating == true` 时拦截所有世界点击、建塔/卖塔/技能快捷键；屏蔽远端渲染引发的重复战斗音效，仅保留危机/漏怪提示音。
  4. **全局胜负裁决（`level:on_update`）**：
     - P2/P3 禁用本地单机 `waves_finished` 判胜分支；
     - 仅由 P1 判定：`store.level.run_complete and store.waves_finished` 且三端心跳均报告 `alive_enemies == 0` 且 `in_flight_leaks == 0`（在途漏怪全部已被确认收到）时，统一广播全队胜利。
- **函数签名示例**：
  ```lua
  -- 提取并 LZ4 压缩当前帧的非静态渲染快照
  function coop_spectate.encode_dynamic_frames(store) -> compressed_bytes

  -- 切换本地观战视角并启用只读输入锁
  function coop_spectate.set_target_seat(seat_id_or_nil) -> nil
  ```

---

## 3. 分期开发与测试计划

### Phase 1：底座准备与局域网房间联调（预计 3~4 天）
- **目标**：在 `D:\vscode\kr` 拉取 `CrazySpottedDove/KingdomRushDove` 源码，跑通 LÖVE 11.5 本地启动与 `lua-enet` 多开连接。
- **核心交付**：
  1. `coop/net.lua` 与 `coop/session.lua` 骨架（P1 建房、P2/P3 IP 加入、心跳、3 席位状态显示）。
  2. 房间开局参数同步（关卡/难度/出怪量与数值倍率锁定 + 3 人 `selected_hero` 交换与预加载）。
  3. 联机模式下屏蔽 `time_rewind` 与作弊热键，统一 `1x/2x` 倍速与暂停控制。
- **阶段验收**：本地三开（或借用 Dove `-test` 无头端）可同步进入同一关卡且三人可带不同英雄不崩溃。

### Phase 2：主从出怪与三级漏怪残血接力闭环（预计 4~5 天，P0 MVP 里程碑）
- **目标**：跑通完整“仅 P1 出怪 → 漏怪传 P2 → 传 P3 → 扣血”与全局胜负结算。
- **核心交付**：
  1. `wave_spawn` / `wave_spawn_tsv` 仅 P1 运行及 `origin_pi` / `origin_spi` 绑定（含召唤/分裂继承）。
  2. `all/systems/enemy.lua` 终点拦截（禁用漏怪加钱、实现残血与 `patched = true` 注入、P3 扣共享血量）。
  3. 独立钱包运行 + 全局胜负条件（含 `in_flight_leaks` 确认机制）。
- **阶段验收**：打通一张多起点标准关卡，验证残血（含 1 HP）怪物精准出现在下家同起点且无刷钱漏洞。

### Phase 3：动态经济系统与按需只读观战（预计 4~5 天，P1 完整体验里程碑）
- **目标**：完成核心经济玩法与观战交互。
- **核心交付**：
  1. `coop/economy.lua`：实现击杀分红 `x / (1-x)/2`、Tick 聚合广播、房主局内随时调整 `x` 的 HUD 与同步提示、提前召波分红同步。
  2. 局内 `100G` 零手续费互转按钮、余额校验与幂等入账提示。
  3. `coop/spectate.lua`：顶部队友状态摘要栏、按需 LZ4 压缩视觉帧推流、只读渲染替换与输入/音效隔离。
- **阶段验收**：局内随时把 `x` 从 `60%` 调为 `34%` 或 `100%` 并互转 100G 均金额守恒；切视角看队友时己方塔正常攻击且无法误操作队友单位。

### Phase 4：特殊关卡验证、体验打磨与打包（预计 2~3 天，P2）
- **目标**：覆盖 Boss 关、局域网便捷体验与稳定性收敛。
- **核心交付**：
  1. 验证 V1 最简 Boss/特殊剧情关（三端同步触发关卡脚本）的胜负与异常边界。
  2. 局域网 UDP 广播自动搜房（免手输 IP）、漏怪危急提示音与 HUD 视觉美化。
  3. 断线/房主退出时的友好结算提示与回归测试脚本沉淀。

---

## 4. 技术风险点与应对策略

| 风险等级 | 风险描述 | 触发原因 | 应对策略 |
| :---: | :--- | :--- | :--- |
| **高** | **残血漏怪复活后满血或被重复放大属性** | `enemy:on_insert_unconditional` 会检查 `not entity.health.patched` 并重置 `hp = hp_max`（且在 Impossible 难度会再次缩放 `hp_max`）；`health:on_insert_unconditional` 也会检查 `not entity.health.hp`。 | 接收端在 `queue_insert_entity` 前**必须同时设置** `hp`、`hp_max` 与 `patched = true`，并用自动化测试验证 1 HP 怪物跨端后血量不变。 |
| **高** | **胜利假阳性（提前判胜）** | P1 打完最后一波时，最后一只漏怪正处于 ENet 网络传输途中（P1 已移除、P2 尚未收到生成），此时三端本地 `alive_enemies` 短暂同时为 0。 | 由 P1 维护自增 `leak_id` 的 `in_flight_leaks` 在途集合，收到接收方 `LEAK_ACK` 后才移除；判胜必须额外要求 `next(in_flight_leaks) == nil`。 |
| **中** | **多起点/传送门地图漏怪起点漂移** | 经过 `path_connections` 拼接路径后，`e.nav_path.pi` 会被 `path_db:next_entity_node` 覆盖成中后段路径编号。 | 在出怪瞬间持久化不可变的 `origin_pi` / `origin_spi`（并在召唤/分裂脚本中传递），漏怪接力严格读取 `origin_*` 而非终点时的 `nav_path.pi`。 |
| **中** | **观战跨英雄/特殊单位缺图闪退** | 默认 `level.lua` 仅加载本地玩家选中的英雄图集与骨骼文件，切视角看到队友未加载英雄会因找不到图帧报错。 | 开局 `LOADING` 阶段强制交换并预加载三名玩家所选的全部英雄资源（贴图、exoskeleton、音效）。 |
| **中** | **Boss 关或特殊死后分裂怪边界异常** | V1 让 `store.level.update` 三端同步触发时，若特殊关卡存在全局单次机关/Boss 实体漏入终点或强行扣 20 血，可能与接力逻辑叠加。 | 对 `lives_cost >= 20`（Boss 级）实体或标记为不可接力的特殊剧情单位，抵达 P1/P2 终点时明确规则（要么按普通接力传递但避免重复触发全局失败，要么对特定 Boss 仅 P3 扣血），在 Phase 4 挑 1~2 个代表性 Boss 关做实测。 |
| **低** | **高频 AOE 秒杀与连点转账导致网络抖动或重复入账** | 单帧击杀数十只小怪逐条发包会造成小包风暴；网络抖动重传可能触发重复加钱。 | 击杀分红采用 **per-tick 聚合发包**；100G 转账携带 `tx_id` 做服务端/接收端**幂等去重**。 |

---

## 5. 给开发工程师的三条最重要提醒

1. **接手漏怪实体时务必同时锁死 `patched = true` 与 `hp`**：  
   在 `all/systems/enemy.lua`（`on_insert_unconditional`）和 `all/systems/health.lua`（`on_insert_unconditional`）中存在两处隐式满血初始化逻辑；往 P2/P3 注入漏怪前，必须在 `simulation:queue_insert_entity(e)` 之前同时写入 `e.health.hp`、`e.health.hp_max` 和 `e.health.patched = true`，否则“严格继承残血”与高难度血量缩放都会悄悄失效。
2. **终点拦钱与在途漏怪确认（`LEAK_ACK`）必须作为 P0 死守的底线**：  
   Dove 原版 `all/systems/enemy.lua` 终点扣血时会顺手给玩家加 `e.enemy.gold`，联机模式不截断这行就会出现“故意放怪刷双倍钱”的破坏性漏洞；同时由于 P1/P2 漏怪会先从发送端移除、数毫秒后才在接收端生成，**绝不能只靠“三端场上存活怪数为 0”就判胜**，一定要结合 `in_flight_leaks` 确认无在途漏怪。
3. **坚持“本地独立仿真 + 仅传必要事件/压缩渲染帧”，绝不引入跨端逻辑锁步**：  
   Dove 源码大量使用模块级单例与全局 `math.random`，切勿尝试在单端模拟三张图的逻辑或通过同步每帧 Tower/Projectile 状态实现观战；保持 90% 原版仿真零改动，观战只做 `store.render_frames` 的按需 LZ4 视觉快照投影与输入隔离，才能保证单人快速落地且 0 延迟手感。
