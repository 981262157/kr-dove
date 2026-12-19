# Kingdom Rush 三人接力联机版 — 使用说明（Phase 1~5 可玩版）

> 适用基线：`docs/PRD.md`（v1.1）、`docs/TRD.md`（v1.0）、`docs/WORKFLOW.md`  
> 工作目录示例：`D:\vscode\kr`（LÖVE 11.5 桌面版）

## 1. 启动前准备

1. 安装 **LÖVE 11.5**（Windows 例：`D:\LOVE\love.exe` / `lovec.exe`），确保 `scripts/verify.ps1` 能检测到 `love.exe`。
2. 美术与音效资源（`_assets/.../*.dds`、`.ogg`）需在本地存在；仅运行无头自动化测试时，`tests/coop/*.ps1` 会在缺失时生成本地临时占位 DDS（已 gitignore，不提交）。
3. 星型联机拓扑：
   - **P1 = 房主 / Host**：负责建房、选关/难度/倍率、开波、统一倍速/暂停、局内分红比例调整。
   - **P2 = 中继防线 / Client**、**P3 = 终极防线 / Client**：各自经营本地战场并加入同一房间。
   - 默认游戏端口 `22122`（可自定义），局域网房间发现 UDP 广播端口默认 `22124`（可自定义）。
4. 同一台机器三开：分别启动 3 个 LÖVE 进程即可，每个进程可先在设置中选择自己的英雄与流派。

## 2. 正常图形界面游玩（推荐主路径）

无需任何 `-test` 命令，直接双击 `love.exe` 或命令行启动：

```powershell
# 任选其一
D:\LOVE\love.exe D:\vscode\kr
D:\LOVE\lovec.exe D:\vscode\kr
```

启动已移除原版“作者的话/必做选择题”校验页与启动联网更新检查：在设置页点击开始（或配置了跳过设置时直接）进入地图/关卡界面，不再出现答题页。点击地图界面的 **“3P Co-op Lobby / 三人联机”** 入口按钮打开图形大厅：

1. **P1 建房**
   - 在主页面填写昵称、房间名、选择英雄、游戏端口（默认 22122）、房间发现端口（默认 22124）；
   - 选择关卡（`level_idx`）与难度，按需调整出怪量/生命/伤害/速度倍率（默认 1.0；金币倍率锁定原版 1.0）；
   - 点击 **Create Room** 进入房间页，显示 3 个席位状态与已锁定的配置摘要。
2. **P2 / P3 加入**
   - 打开大厅主页面，房间列表会按发现端口自动 UDP 刷新（默认 22124，也可手动点 Refresh）；每行显示房间名、房主昵称、关卡、人数与局域网 IP，点击 **Join** 一键加入；
   - 也可在 **Direct IP** 输入房主 IP + 端口后点击 **Join by IP** 直连（不依赖广播）；
   - 进入房间页后点击 **Ready / Not Ready** 切换准备状态。
3. **房主开局**
   - P1 在房间页可继续微调关卡/难度与四项倍率（改动实时同步三端，进入 LOADING 后锁定不可改）；
   - 当三个席位均 connected 且 ready 后，**Start Match** 可点击；P1 点击后三端同时进入同一关卡。
4. **大厅与房间页说明**
   - UDP 广播会传播房间名（P4-1 已修复），客户端按发现端口列出真实房间名；
   - 本机多网卡时优先选择真实物理局域网 IPv4（如 192.168.x / 10.x），自动跳过 Clash/虚拟网卡地址（198.18.x 等，O-10 已修复）；直连 IP 输入始终可用可覆盖选择；
   - 房间页 P2/P3 只读显示倍率，不显示可编辑按钮；P1 可点 `-/+` 调整并回到 LOBBY 生效；
   - 大厅与 HUD 按当前字体高度动态排版并自适应窗口分辨率（1280x720 ~ 2560x1440）；若极小窗口/房间过多出现纵向溢出，可用鼠标滚轮或 PageUp/PageDown 滚动，行距始终大于字号且文字不重叠。

测试/验收环境仍可用 `-test` JSONL 命令脚本驱动同一套大厅与联机会话（见 `tests/coop/phase5_playable.ps1`）；直接运行脚本 `tests/coop/phase5_playable.ps1` 可回归图形大厅流程、房间名传播、物理 IP 筛选、exoskeleton 观战帧与真实窗口启动冒烟。

## 3. 联机规则速览（建房与开局）

- 房间处于 `LOBBY` 时可按 `enemy_count_multiplier`（出怪量倍率）、`enemy_health_multiplier`、`enemy_damage_multiplier`、`enemy_speed_multiplier` 配置并同步三端；`enemy_gold_multiplier` 强制保持 1（沿用原版掉钱）。
- **配置锁定**：进入关卡加载（`LOADING`）后所有倍率与关卡配置立即冻结，局内不可再改；`initial_killer_ratio` 为开局初始分红比例。
- 联机模式下全员英雄资源会在进关时预加载；P2/P3 生成器关闭（仅 P1 出怪），三端共享生命值、统一倍速/暂停与当前波次进度。
- 联机房间会对英雄名做房间级校验；只有房主可改经济/倍率配置。

### 3.1 高级/调试：JSONL 命令通道（`-test`）

开发/自动化测试可通过 LÖVE `-test` 命令脚本驱动三端（参考 `tests/coop/phase3_economy_spectate.ps1`、`phase4_polish.ps1`、`phase5_playable.ps1`）：

```powershell
D:\LOVE\lovec.exe D:\vscode\kr -test D:\path\to\p1.jsonl
```

主要命令：`coop_lobby_open/close/set/click/info/wait_room/expect`、`coop_host`、`coop_join`、`coop_discovery_start/wait`、`coop_join_discovered`、`coop_start` 等；正常游玩请使用第 2 节图形大厅。

## 4. 局内 HUD 操作

联机时左上角叠加显示房间摘要、波次进度、当前分红比例、三端队友摘要与 Toast；摘要包含昵称、英雄、在线状态、金币、场上敌人数，危险时显示 `[ALERT]`。HUD 按钮使用独立可点击区域，与战场/鼠标操作分层处理，不会互相遮挡或穿透。

### 4.1 分红比例（仅 P1/房主可调）
- 显示：`Ratio: killer X% / allies Y% each`（例如 `killer 60% / allies 20% each`；规则 `ally = floor(G * (1 - x) / 2)`，击杀者 `killer = G - 2 * ally`，总额严格守恒）。
- 房主 HUD 提供 `-5%` / `+5%` 与 `0%` / `50%` / `100%` 预设按钮，点击后立即以 `ratio_change`（带递增 `ratio_seq`）广播；三端 Toast 提示 “Host changed ratio...”，对之后产生的新击杀生效。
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
3. **角色贴图与骨骼动画（exoskeleton）**：动态帧除普通贴图外，也会序列化 exoskeleton 帧的图集/四元信息（`atlas/qx/qy/qw/qh/trim/size/ref_scale`）与每个部件（`img/pox/poy/alpha/x/y/sx/sy/rot`），观战端按相同部件变换与层级绘制，英雄不会隐身或缺失骨骼动画；阶段统计字段 `remote_exo_frame_count/remote_exo_part_count` 可在命令通道断言。
4. **只读限制**：观战期间屏幕上方显示 `Spectating PX (READ-ONLY)` 提示条；本地建造/升级/卖塔、英雄移动、技能、法术、暂停/速度等输入全部被屏蔽，只保留 `View PX/Self PX` 切换按钮与相机拖拽/滚轮缩放。
5. **后台仿真**：被观战不会暂停本地战场；本地 `simulation:update` 仍在后台全速推进己方防御塔、英雄与敌人，切回自己时无缝继续。
6. **音效隔离**：观战期间静音常规战斗音效，仅保留 `LooseLife/WaveIncoming/NextWave/Alert/Danger/Warning` 等核心危机与漏怪告警音。
7. **队友摘要/危机提示**：未观战时每 0.5s 更新队友金币与场上敌人数；敌人大批逼近终点/漏怪/生命归零时对应队友行显示 `[ALERT]`、观战按钮闪烁 `!`。

## 6. 漏怪接力与胜负规则（玩法提示）

- **仅 P1 出怪**：P1 漏怪会以严格剩余血量（例如仅剩 1 HP）从相同 `origin_pi/origin_spi` 出生点传送给 P2；P2 漏怪同理传给 P3；P3 漏怪才扣除全队共享生命值并同步三端，不再回传 P1。
- **终点不加钱**：P1/P2/P3 怪物抵达终点均不会触发原版终点加钱，只有真正击杀才按当前分红比例结算一次赏金，避免“放怪刷双倍钱”。
- **胜负**：共享 `lives <= 0` 时三端同步判负；仅当 P1 波次全部完成、三端场上存活敌人均为 0 且网络在途漏怪确认清零时才由 P1 广播全队胜利。
- **Boss / 特殊剧情关**：三端同步触发关卡脚本（三端各自触发 Boss/事件），Boss 实体（`lives_cost=20`）同样走残血接力链；P3 终点扣 20 血可触发全队失败。

## 7. 断线与房主退出

- 任意队友硬杀/掉线：约 6 秒心跳超时（或 ENet 断开）后 Host 标记该席位离线，三端 Toast 与 HUD 摘要提示 `PX disconnected`；指向该席位的在途漏怪会自动改道（P2 缺席时 P1→P3 直达）或按 P3 到达扣血，不会永久卡死判胜。
- 房主退出/断开：客户端约 6 秒内检测到并进入 `ENDED` 状态，弹出 `Host left the room` / `Host disconnected` / `Host connection lost (timeout)` HUD 提示并冻结本地战场，等待退回地图/结束对局。
- 原型不支持对局中途热插拔重连（PRD 明确 Out of Scope）；掉线后建议结束本局重新建房。

## 8. 自动化验证入口

```powershell
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 -Phase 1
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 -Phase 2
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 -Phase 3
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 -Phase 4
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 -Phase 5
```

`-Phase 5` 运行单元测试 + `tests/coop/phase5_playable.ps1`（图形大厅建房/发现/房间名/物理 IP/加入/准备/开局、exoskeleton 观战帧断言、真实窗口启动 6 秒无崩溃冒烟）。缺少 `luacheck` 时如实标记 SKIP。

## 9. Windows v1.0 发布包（如何启动 / 如何打包）

- 已构建发布包目录：`dist\kr-coop-v1.0-win64\`（大体积产物，已 gitignore 不提交 Git）：
  - 双击 `启动游戏.bat` 或 `kr-coop.exe` 启动；排障可双击 `启动游戏-控制台.bat`（`kr-coop-console.exe`）；
  - 目录内包含 `kr-coop.exe`（fused 代码约 32MB）、`kr-coop-console.exe`、LÖVE 11.5 运行时 DLL、`license.txt`、`_assets\`（约 4.5GB 外部资源，必须与 exe 同级，不能单独移动 exe）、`README_启动说明.txt`；
  - `_assets` 不进入 exe/.love：代码归档追加到 LÖVE exe，fused `main.lua` 启动时挂载 exe 同级目录读取 `_assets`，避免超过 zip32 / Windows PE 4GB 上限；首次启动若弹 Windows 防火墙请允许专用网络并放行 UDP 22122（游戏）/22124（自动发现），手动建房加入也可使用 IP 直连。
- 重新打包（默认版本 `v1.0`）：
  ```powershell
  powershell -ExecutionPolicy Bypass -File scripts\package.ps1 -Version v1.0
  # 可选：-LoveDir D:\LOVE  -OutDir ...  -AssetMode HardLink  -RunVerify
  ```
  脚本会检查磁盘空间（默认 `_assets` 目录拷贝；同盘可用 `-AssetMode HardLink`）、生成 fused exe 与启动脚本/README，并校验 `_assets` 文件数/字节数；`dist\` 不进入 Git。
