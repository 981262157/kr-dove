# Kingdom Rush 三人接力联机版 — 使用说明（Phase 1~4 原型）

> 适用基线：`docs/PRD.md`（v1.1）、`docs/TRD.md`（v1.0）、`docs/WORKFLOW.md`  
> 工作目录示例：`D:\vscode\kr`（LÖVE 11.5 桌面版）

## 1. 启动前准备

1. 安装 **LÖVE 11.5**（Windows 例：`D:\LOVE\love.exe` / `lovec.exe`），确保 `scripts/verify.ps1` 能检测到 `love.exe`。
2. 美术资源（`_assets/.../*.dds`、音效 `.ogg`）需在本地存在；仅运行无头自动化测试时，`tests/coop/*.ps1` 会自动生成临时占位 DDS（已 gitignore）。
3. 本原型采用星型联机拓扑：
   - **P1 = 房主 / Host**：负责建房、选关/难度/倍率、开波、统一倍速/暂停、局内分红比例调整。
   - **P2 = 中继防线 / Client**、**P3 = 终极防线 / Client**：各自经营本地战场并加入同一房间。
   - 默认游戏端口 `22122`（可自定义），局域网房间发现 UDP 广播端口默认 `22124`（可自定义）。
4. 三开调试建议：同一台机器上分别启动 3 个 LÖVE 进程，使用不同窗口位置/存档槽；每个进程在保存设置中选用自己想要的英雄与防御塔流派。

## 2. 本地三开启动（无头/测试驱动方式）

当前原型已内置房间会话、HUD 覆盖层与测试命令通道。开发/验收环境可通过 LÖVE `-test` 命令脚本启动三端（每个进程一个 JSONL 脚本；参考 `tests/coop/phase3_economy_spectate.ps1`、`tests/coop/phase4_polish.ps1`）：

```powershell
# 三个终端分别执行（-test 后面接各自的 jsonl 脚本）
D:\LOVE\lovec.exe D:\vscode\kr -test D:\path\to\p1.jsonl
D:\LOVE\lovec.exe D:\vscode\kr -test D:\path\to\p2.jsonl
D:\LOVE\lovec.exe D:\vscode\kr -test D:\path\to\p3.jsonl
```

也可直接 `D:\LOVE\love.exe D:\vscode\kr` 启动正常游戏窗口（房间/HUD 逻辑共用同一 `coop.session` 接口）。

## 3. 建房与加入房间

### 3.1 P1 建房
- 房主创建房间时指定昵称、所选英雄（`selected_hero`）、游戏端口与可选房间广播端口，例如：
  ```json
  {"cmd":"coop_host","args":{"port":22122,"discovery_port":22124,"room_name":"MyRoom","nickname":"P1","hero":"hero_gerald","config":{"gen_id":"kr1","level_idx":7,"level_mode":1,"level_difficulty":2,"initial_killer_ratio":0.6}}}
  ```
- 房间处于 `LOBBY` 时可按 `enemy_count_multiplier`（出怪量倍率）、`enemy_health_multiplier`、`enemy_damage_multiplier`、`enemy_speed_multiplier` 配置并同步三端；`enemy_gold_multiplier` 强制保持 1（沿用原版掉钱）。
- **配置锁定**：进入关卡加载（`LOADING`）后所有倍率与关卡配置立即冻结，局内不可再改；`initial_killer_ratio` 为开局初始分红比例。

### 3.2 局域网 UDP 自动搜房（推荐）
- 房主处于 `LOBBY` 时，Host 会每隔 1 秒通过 luasocket UDP 广播房间摘要（房间名、房主昵称、游戏端口、关卡、当前人数）到发现端口（默认 `22124`）。
- P2/P3 启动客户端发现监听并等待房间列表：
  ```json
  {"cmd":"coop_discovery_start","args":{"port":22124}}
  {"cmd":"coop_discovery_wait","args":{"timeout_ms":15000}}
  ```
- 发现房间后一键加入（`room_port` 可精确指定主机游戏端口）：
  ```json
  {"cmd":"coop_join_discovered","args":{"nickname":"P2","hero":"hero_alleria","room_port":22122}}
  ```

### 3.3 IP 直连（保留）
- 不依赖广播时，P2/P3 直接输入房主局域网 IP 与端口加入（仍完全可用）：
  ```json
  {"cmd":"coop_join","args":{"host":"192.168.1.20","port":22122,"nickname":"P2","hero":"hero_alleria"}}
  ```
- 客户端加入后由 Host 分配席位（P2/P3），房主等待 3 人连接完成后通过 `coop_start` 广播开局并进入同一关卡。
- 联机模式下全员英雄资源会在进关时预加载；P2/P3 生成器关闭（仅 P1 出怪），三端共享生命值、统一倍速/暂停与当前波次进度。

### 3.4 开局与选英雄
- 每名玩家在 `hello`/席位信息中交换自己英雄列表（`hero` 或 `heroes`）；联机关卡加载时三端都会预加载三人英雄贴图/音效/骨骼。
- 房主通过 `coop_start` 锁定配置并广播 `match_start` 后，三端自动进入同一关卡。

## 4. 局内 HUD 操作

联机时左上角叠加显示房间摘要、波次进度、当前分红比例、三端队友摘要与 Toast；摘要包含昵称、英雄、在线状态、金币、场上敌人数，危险时显示 `[ALERT]`。

### 4.1 分红比例（仅 P1/房主可调）
- 显示：`Ratio: killer X% / allies Y% each`（例如 `killer 60% / allies 20% each`；规则 `ally = floor(G * (1 - x) / 2)`，击杀者 `killer = G - 2 * ally`，总额严格守恒）。
- 房主 HUD 提供 `-5%` / `+5%` 与 `0%` / `50%` / `100%` 预设按钮，点击后立即以 `ratio_change`（带递增 `ratio_seq`）广播；三端 Toast 提示“Host changed ratio...”，对之后产生的新击杀生效。
- P2/P3 仅只读显示当前比例，无调节按钮，接口调用会被拒绝。
- 击杀赏金按 tick 汇总为可靠批次广播：击杀者得 `killer`，另两名队友各得 `ally`；同一怪物仅在其真正被击杀时结算一次。

### 4.2 100G 零手续费互转
- 局内左上角/队友状态旁为每个队友显示 `Give PX -100G` 按钮（固定转出 100 金币，零手续费）。
- 余额不足 100 时按钮自动置灰禁用，不会扣款。
- 点击后发送端立即扣 100 并附带唯一 `tx_id`（座位号:递增序号），带 0.25s 防连点；Host 与接收端均按 `tx_id` 幂等去重。
- 接收端入账 +100 并弹出 Toast：`Received +100G from PX`。

### 4.3 提前召波奖励与倍率
- 仅 P1 可点/触发下一波与提前召波；提前召波金币奖励按当前分红比例分配给三端（P1 视为击杀者份额），并同步剩余秒数 `remaining_secs` 推进 P2/P3 矿工塔等计时类建筑冷却。
- 统一倍速 `1x/2x` 与暂停/恢复仅由 P1 控制并广播三端；P2/P3 本地暂停菜单与速度快捷键被锁定。
- 联机对局内 `time_rewind`（时间回溯）与 F6 加金币 / F7 加血 / 一键清波等作弊热键均已屏蔽。

## 5. 按需只读观战

1. **切换视角**：点击 `View P1` / `View P2` / `View P3`（自己的按钮显示为 `Self PX`）；切回自己点击 `Self PX`。
2. **按需推流**：点击后向目标端发送订阅请求（经 Host 转发，支持 P1→P2 直达与 P2→P3 Host 中继）；仅被观战端在存在订阅者时以 **20Hz** 采集动态渲染帧与血条比例，经 `love.data.compress("lz4")` 压缩后走 ENet **Channel 1（unreliable）** 推流；取消观战即停止推流。
3. **只读限制**：观战期间屏幕上方显示 `Spectating PX (READ-ONLY)` 提示条；本地建造/升级/卖塔、英雄移动、技能、法术、暂定/速度等输入全部被屏蔽，只保留 `View PX/Self PX` 切换按钮与相机拖拽/滚轮缩放。
4. **后台仿真**：被观战不会暂停本地战场；本地 `simulation:update` 仍在后台全速推进己方防御塔、英雄与敌人，切回自己时无缝继续。
5. **音效隔离**：观战期间静音常规战斗音效，仅保留 `LooseLife/WaveIncoming/NextWave/Alert/Danger/Warning` 等核心危机与漏怪告警音。
6. **队友摘要/危机提示**：未观战时每 0.5s 更新队友金币与场上敌人数；敌人大批逼近终点/漏怪/生命归零时对应队友行显示 `[ALERT]`、观战按钮闪烁 `!`。

## 6. 漏怪接力与胜负规则（玩法提示）

- **仅 P1 出怪**：P1 漏怪会以严格剩余血量（例如仅剩 1 HP）从相同 `origin_pi/origin_spi` 出生点传送给 P2；P2 漏怪同理传给 P3；P3 漏怪才扣除全队共享生命值并同步三端，不再回传 P1。
- **终点不加钱**：P1/P2/P3 怪物抵达终点均不会触发原版终点加钱，只有真正击杀才按当前分红比例结算一次赏金，避免“放怪刷双倍钱”。
- **胜负**：共享 `lives <= 0` 时三端同步判负；仅当 P1 波次全部完成、三端场上存活敌人均为 0 且网络在途漏怪确认清零时才由 P1 广播全队胜利。
- **Boss / 特殊剧情关**：V1 采用三端同步触发关卡脚本（三端各自触发 Boss/事件），Boss 实体（`lives_cost=20`）同样走残血接力链；P3 终点扣 20 血可触发全队失败。

## 7. 断线与房主退出

- 任意队友硬杀/掉线：约 6 秒心跳超时（或 ENet 断开）后 Host 标记该席位离线，三端 Toast 与 HUD 摘要提示 `PX disconnected`；指向该席位的在途漏怪会自动改道（P2 缺席时 P1→P3 直达）或按 P3 到达扣血，不会永久卡死判胜。
- 房主退出/断开：客户端约 6 秒内检测到并进入 `ENDED` 状态，弹出 `Host left the room` / `Host disconnected` / `Host connection lost (timeout)` HUD 提示并冻结本地战场，等待退回地图/结束对局。
- 原型不支持对局中途热插拔重连（PRD 明确 Out of Scope）；掉线后建议结束本局重新建房。
