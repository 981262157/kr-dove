# Changelog

本项目遵循阶段式交付约定，由开发工程师（`kr-agent2`）在每次提测或修复后更新。

## [Unreleased]

### 发布打包：Windows v1.0 发布包（chore/package-v1）（kr-agent2）
- 打包脚本 `scripts/package.ps1`：
  - 默认 `-Version v1.0`，支持 `-LoveDir` / `-OutDir` / `-AssetMode Copy|HardLink` / `-RunVerify`；自动定位 LÖVE 11.5（本机 `D:\LOVE`，版本 11.5 r2），检查目标盘剩余空间（要求 >= _assets 体积 + 300MB；实际 D 盘 299.9GB 可用）。
  - 仅将运行时源码（`all`、`all-desktop`、`coop`、`dove_modules`、`kr1`、`kr1-desktop`、`lib`、`patches`、`plugin`、`slot_2` 与 `main.lua`/`conf.lua`/`version.lua` 等）打成 32.01MB `.love`，追加到 `love.exe` 生成 fused `kr-coop.exe`（32.37MB，SHA256 `04a44e5377512608010af3fc8179c2654db9b1c2ebb2e1e13c3c42dbc88d45fe`），另生成同归档 `kr-coop-console.exe` 供控制台调试；复制 LÖVE 11.5 全部运行时 DLL 与 `license.txt`。
  - `_assets`（5749 文件，逻辑 4.53GB）严禁进 exe/.love（规避 zip32/PE 4GB 上限），默认目录拷贝到同级 `_assets`（校验文件数/字节数与源完全一致，输出逻辑总计 4.60GB / 5762 文件，磁盘占用 `du 4.7G`，位于 `dist/`，已加入 `.gitignore` 不提交 Git）；可选同盘硬链接模式。
  - 生成 `启动游戏.bat`、`启动游戏-控制台.bat`、`README_启动说明.txt`（启动方式、单机/局域网三人建房/加入、UDP 22122/22124 防火墙放行、分红/100G 转账/观战、存档路径 `%APPDATA%\LOVE\kingdom_rush_dove`）。
- 关键技术：`main.lua` 在 fused 检测时、加载 `main_globals`/字体之前，通过 `getSourceBaseDirectory()` 探测同级 `_assets/assets_index.bin` 并用 `love.filesystem.mount(base_dir, "/", true)` 追加挂载 exe 目录，保证 `_assets` 从发布目录读取且不覆盖归档代码、不依赖源码目录 Lua 文件；非 fused 源码/测试模式不受影响。
- 独立验收（从输出目录 `D:\vscode\kr\dist\kr-coop-v1.0-win64` 启动 `kr-coop.exe -skip_settings -windowed -width 1280 -height 720 -wpos 40,60`）：8s 内直接进入地图界面（无答题页/无报错），点击 `3P Co-op Lobby` 打开大厅主页并 Create Room 进入房主房间页，界面/资源正常；截图保存于 `docs/screenshots/v1.0_pkg_map_1280x720.png`、`v1.0_pkg_lobby_main_1280x720.png`、`v1.0_pkg_lobby_room_1280x720.png`（同时 `%TEMP%\kr_pkg2_*`）。`scripts/verify.ps1 -Phase 5` 退出码 0（unit 2 passed / Phase5 PASS，`luacheck` 未安装 SKIP）。

### 修复：重排联机大厅与局内 HUD 动态布局（fix/lobby-ui-layout）（kr-agent2）
- 根因：`coop/lobby_ui.lua` 使用写死的 21~28px 行高/控件高度并沿用地图界面的大字号绘制文本，中文/英文混排时行距小于字号导致多行重叠、控件挤压；`coop/ui.lua` HUD 同样写死 14/16/20px 间距。
- `coop/lobby_ui.lua` 重排：
  - 新增纯布局引擎 `lobby_ui.build_layout(input)` 与几何校验 `lobby_ui.validate_layout(layout)`，绘制/命中测试/视图模型共用同一份几何；使用独立 `msyh.ttc` UI 字体并按窗口尺寸选择字号（12~30px），所有间距以 `font:getHeight()` 动态计算：`line_height=1.6*fh`、`control_height=1.88*fh`、`row_gap=0.45*fh`，输入框/按钮文字按 `(h-fh)/2` 垂直居中，超宽文本按 UTF-8 安全省略号裁剪。
  - 大厅主页：左列建房配置将 Port/UDP 合并一行、Level/Diff 合并一行并重新分配标签列宽/字段宽度；右列 IP 直连 + LAN 房间列表按可用高度限制显示数量；页面边距/双列间距/标题/状态行/页脚按钮组全部动态计算。
  - 房间页：左列 3 席位行（动态行距 1.6fh）、英雄切换/准备按钮；右列房主配置（Level/Diff/Count/HP/DMG/SPD 独立行）或客户端只读配置摘要；页脚 Start Match/Leave Room/Close 右对齐排布不重叠。
  - 响应式：按窗口尺寸计算面板/字号，内容超高自动逐级缩小字号（最小 10px）兜底，仍超出时支持鼠标滚轮与 PageUp/PageDown 滚动（`view.max_scroll/scroll_y`）；地图入口「3P Co-op Lobby」按钮同步按字体动态计算宽高与居中文本。
- `coop/ui.lua` HUD 重排：新增 `ui.build_layout`/`ui.validate_layout`；摘要/观战横幅/Toast 按 `line_height=1.6*fh` 逐行排布；观战切换、100G 互转、分红比例按钮按文本测量宽度、`button_height=1.88*fh`、流式换行排布（窄窗口自动折行）；按钮/文本互不重叠，按钮文字居中且不截断溢出。
- 附带修复启动资源队列死锁（验证真窗口时暴露）：`all/sound_db.lua`、`lib/klove/image_db.lua` 线程队列任务分发改用非阻塞 `supply`，并在收到 `DONE` 移除线程后 `break`，避免全量资源（422 个音频/图集任务）下主线程与加载线程互等导致进度卡在 100%/100%/50%；修复后 1280x720/1920x1080 真窗口 5s 内稳定进入地图。
- 测试：
  - 新增 `tests/unit/test_ui_layout.lua` 并加入 `tests/unit/runner.lua`：对 `1280x720`、`1707x1067`、`1920x1080`、`2560x1440`、高 DPI 2x 像素（2560x1440 @ 30px 字高）、小字号 1920x1080 @18px 覆盖大厅主页（含中英文长房间名/6 房间列表）、房主/客户端房间页与 HUD（3 摘要行 + 观战横幅 + Toast + 10 按钮），逐项断言 `validate_layout`：所有文本行距 >= 1.45*font_height（严格大于字号）、文本不超出 max_w、按钮/输入框/文本互不重叠、控件高 >= 1.5*font_height、不越界、标准分辨率无滚动溢出。
  - `tests/coop/phase5_playable.ps1` 真窗口冒烟改为 `-windowed -width 1280 -height 720`（真实窗口截屏确认地图界面）；`scripts/verify.ps1 -Phase 5` 退出码 0；Phase 1~4 回归 PASS；`luacheck` 未安装 SKIP。
  - 真实窗口截图（`-skip_settings -windowed` + 鼠标点开大厅/Create Room，保存并提交于 `docs/screenshots/`，同时在 `%TEMP%` 留存）：`docs/screenshots/lobby_main_1280x720.png`、`lobby_room_host_1280x720.png`、`lobby_main_1920x1080.png`、`lobby_room_host_1920x1080.png`；视觉确认中英文/控件清晰、零文字重叠、零裁剪。

### 修复：移除启动时作者说明/答题校验页（fix/remove-startup-quiz）（kr-agent2）
- 根因：`main.lua` 启动链 `launcher -> must_read -> update_manager -> director` 中，`must_read` 即 Dove 原版首启“作者的话/必做选择题”校验页；本地无 `must_read.lua` 通过标记时会一直停在答题页，无法直接进入游戏。且本仓库含联机改动，`update_manager` 联网比对 `current_version_commit_hash.txt` 时可能按远端版本覆盖本地源码（验证过程中曾触发并将 `all/game.lua` 等回退为无联机版本，已全部还原），进一步阻碍正常启动。
- 改动：`main.lua` 移除 `load_must_read()`、`load_update_manager()` 及启动 items 中的 `must_read`、`update_manager`；启动（设置页/跳过设置后）直接进入 `director` → 地图选关界面。保留设置页启动逻辑、存档槽读取、资源加载、三人联机大厅（地图右上入口与 `coop/*`）及 `-test` 测试宿主不变；未删除 `must_read`/`update_manager` 模块文件，仅从正常启动链摘除。
- 测试：`tests/coop/phase5_playable.ps1` 真窗口启动冒烟改用 `-skip_settings`（不再依赖无效的 `-skip_must_read` 标记），8s 后断言进程存活、stdout/stderr 无 `Error:`/`stack traceback`/`attempt to`、并抓取 1707x1067 截图计算彩色像素占比 0.638 确认已直接进入彩色地图界面而非黑底答题页；`scripts/verify.ps1 -Phase 5` 退出码 0（含图形大厅流程、房间名、物理 IP、骨骼观战回归与单元测试）。`luacheck` 未安装仍如实 SKIP。

### Phase 5：可玩化收尾（图形大厅、资源拉取、P4 P3 修复、骨骼观战）（kr-agent2）
- Git 流程：从 master（281a8a1）切出 feat/phase5 分支开发。
- 官方资源拉取（不提交任何资源文件，`_assets` 维持 gitignore）：
  - 通过 `_assets/assets_index.bin` 校验全部 5175 个资源条目的 size + sha256；下载来源依次尝试 GitHub Releases（`CrazySpottedDove/KingdomRushDove`）与 Dove CDN4 `https://krdovedownload4.crazyspotteddove.top/_assets/<path>`，CDN6 `https://krdovedownload6.crazyspotteddove.top:52000/_assets/<path>` 连接不可用。
  - 音效 `.ogg`：4526/4526 全部下载并校验通过（`_assets/kr1-desktop/sounds/files` 补齐）；`.ttf/.otf/.ttc/.png` 共 16/16 全部校验通过。CDN4 TLS 证书已过期，下载脚本仅对本地拉取关闭证书校验；期间部分大文件连接被重置（curl rc=56）或限速，已重试/记录。美术 `.dds`：633/633 全部下载并校验通过，`_assets` 全量 5175/5175 条目 size+sha256 全部匹配（约 4.6GB，136 字节占位 DDS 已全部替换，`_assets` 未提交）。大文件下载期间 CDN4 出现限速与中途连接重置（curl rc=56），改用断点续传（curl -C -）多次重试后全部完成；CDN6 备用地址连接失败未生效；GitHub Releases 映射中无本批缺失条目，最终全部来自 CDN4。
- 图形三人联机大厅 UI `coop/lobby_ui.lua`：
  - 在地图界面绘制“3P Co-op Lobby / 三人联机”入口按钮（`all-desktop/screen_map.lua`），点击打开大厅；也可由 `all/director.lua` 全局接管输入/更新/绘制。无需 `-test` JSONL 命令即可图形完成建房/加入/开局。
  - P1 主页面：昵称、房间名、英雄选择、游戏端口（默认 22122）、发现端口（默认 22124）、关卡/难度与出怪量/生命/伤害/速度倍率；点 Create Room 进入房间页显示 3 席位/配置摘要；进 LOADING 后配置锁定。
  - 客户端主页面：UDP 自动发现房间列表（0.35s 刷新）、显示房间名/房主/关卡/人数/IP、点击 Join 一键加入；保留 Direct IP + 端口直连输入。
  - 房间页：3 席位 connected/ready 状态、P2/P3 Ready 切换、房主配置微调与 Start Match（仅三席位都连接且 ready 时可点）。
  - HUD/鼠标命中区域与大厅输入分层：弹窗打开时拦截游戏输入，HUD 按钮命中优先，不穿透战场。
- P4-1 修复（房间名传播）：`coop/discovery.lua` 广播包携带房间名；`coop/session.lua` 将房主房间名写入 welcome/room 消息并使客户端 `room_name` 快照可见，客户端大厅房间页显示真实房间名；`coop_lobby_wait_room` 断言房间名匹配。
- O-10 修复（局域网 IP 筛选）：`coop/discovery.lua` 新增 `rank_ipv4` 评分与 `detect_lan_ip()`（Windows 解析 `ipconfig`，Linux/macOS 回退 `ip addr`/`ifconfig`）：优先真实局域网段（192.168/10/172.16-31，含默认网关加分），跳过/降权 127/198.18-19(Clash 虚拟网卡)/0.x/169.254，发现列表同端口房间保留评分更高 IP；直连 IP 输入保留可覆盖。`coop_lobby_wait_room(require_physical=true)` 拒绝评分 <20 的虚拟地址。
- 观战 exoskeleton 骨骼动画补全 `coop/spectate.lua`：
  - 动态帧新增 `exo` 帧标识与 `exo_parts`：序列化图集与 quad/trim/size/ref_scale 信息，按 `all/exoskeleton.lua` 的 `exo.floats` 逐部件读取图集名/锚点/alpha/x/y/sx/sy/rot（跳过隐藏部件与 type=8 特殊点）；观战端按相同部件变换/层级绘制，避免英雄观战隐身或丢骨骼动画。
  - 统计字段补齐 `remote_exo_frame_count`、`remote_exo_part_count`；`coop_expect` 支持 `spectate_exo_frames_min/parts_min` 断言。
- 测试命令与验收脚本：
  - `dove_modules/test/commands.lua`/`handlers/coop.lua` 新增 `coop_lobby_open|close|set|click|info|wait_room|expect`，`coop_wait` 支持 `seats_ready`，`coop_expect` 支持 `room_name`、`spectate_exo_*`。
  - 新增 `tests/coop/phase5_playable.ps1`：Scenario A 三端图形大厅流程（建房/配置/房间名/物理 IP 发现/加入/准备/开局、P1 热键倍率调整、配置同步锁定、P2 观战 P1 exoskeleton 帧/部件计数与渲染检查、三端 in-game 断言）；Scenario B 真实窗口启动 7 秒冒烟（进程存活、日志无 Error/stack traceback，并抓取 2560x1440 窗口截图确认正常渲染）。
  - `scripts/verify.ps1` Phase 参数范围扩展为 1~5。
- 文档：重写 `docs/COOP_GUIDE.md` 为图形操作为主（双击/`love .` 启动、图形大厅三人联机流程/IP 直连/房间名与网卡筛选说明/观战 exoskeleton/自动化验证入口），JSONL 命令通道降级为高级调试附录。
- 自检结果：`scripts/verify.ps1 -Phase 1/2/3/4/5` 全部退出码 0；`tests/coop/phase5_playable.ps1` PASS；纯 Lua 单元测试经 LÖVE `--unit-test` PASS；`luacheck` 未安装仍 SKIP。真实窗口截图在临时目录 `%TEMP%\kr_phase5_window.png`（未提交，资源占位情况下仍能正常启动到首启说明页，无崩溃日志）。

### Phase 4：Boss/特殊关验证、局域网搜房与全量回归收尾（kr-agent2）
- Git 流程：先提交 Phase 3 测试报告（docs/TEST_REPORT_phase3.md，04a9f30）到 feat/phase3 并合并回 master，再从 master 切出 feat/phase4 分支开发。
- Boss/特殊剧情关边界验证（PRD F3.3 + TRD Phase 4）：
  - 选用 kr1 第 12 关（Veznan Boss 关，`level.update` 动态创建 `eb_veznan`）三端无头加载：确认三端均同步触发 `level.update` 并在各自 `store.level.boss` 生成 `eb_veznan`（`lives_cost=20`）。
  - 运行时验证 `eb_veznan`（Boss 实体，`lives_cost=20`）按残血（1 HP / 50 max）从 P1→P2→P3 完整接力，P3 终点扣 20 共享生命（20→0）并广播同步判负，三端 `gold` 保持 1300 不变、`in_flight_count=0`，未破坏接力或卡死胜负判定。
  - 补齐 O-7：运行时断言 `enemy_orc_rider` 死亡分裂出的 `enemy_orc_armored_mad` 子单位继承母体不可变出生起点（`origin_pi=2, origin_spi=1`，母体经 pi=2 出怪），验证 `SU.do_death_spawns` 的 origin 继承逻辑。
- 局域网 UDP 广播自动搜房（`coop/discovery.lua`，基于 luasocket）：
  - Host `LOBBY` 阶段每 1s 通过 UDP 广播房间摘要（`magic/name/host_name/port/level_idx/connected/max_players`）到发现端口（默认 `22124`，可传 `discovery_port`）；发送 255.255.255.255 广播与本机回环兜底，接收端按游戏端口去重并以 5s TTL 过期。
  - Client 支持 `start_discovery` 监听、周期 poll 自动发现房间列表与一键 `join_discovered` 加入；原有 IP 直连 `coop_join` 完全保留。
  - 新增测试命令 `coop_discovery_start` / `coop_discovery_wait` / `coop_join_discovered`；Phase 4 脚本中 P2/P3 通过 UDP 广播发现房间并一键加入（保留直连回归由 Phase 1~3 覆盖）。
- 断线/房主退出优雅提示与真实硬杀回归（O-8）：
  - `coop/session.lua` 新增 `notify` 通知与 HUD 结束态提示：席位掉线（`peer_left`/心跳超时）弹出 `PX disconnected` Toast/HUD；房主 `bye`/断开/心跳超时进入 `ENDED`（`host_left` / `host_disconnected` / `heartbeat_timeout`）并提示 `Host left the room` / `Host disconnected` / `Host connection lost (timeout)`，同时冻结本地战场（`store.paused=true`）；`game:draw`/`coop/ui.lua` 在 `ENDED` 仍绘制结束态 HUD 摘要与提示（按钮禁用）。
  - 新增 `session.host_announce_leave()` / `coop_host_announce_leave` 支持房主优雅广播退出。
  - 新增 `coop_test_wait_file_window_leak`：Host 在收到外部硬杀标记文件期间不 pump ENet，直接在同进程 simulation tick 将残血怪推到终点触发漏怪，验证真实硬杀窗口内漏怪先进入在途（目的 P2）后由 6s 心跳断线检出触发 `reroute_in_flight_after_disconnect` 改道 P3、P3 接手到达终点扣血 20→19、`in_flight_count` 清零；`tests/coop/phase4_polish.ps1` 通过真实 `taskkill /F /T /PID` 杀掉 P2 进程树完成端到端验证（连续复跑 PASS）；房主随后广播退出，P3 验证 `ENDED(host_left)`、`Host` 提示与 `store_paused=true`。
- 联机使用说明：新增 `docs/COOP_GUIDE.md`（启动准备、三开方式、建房间/发现/一键加入/IP 直连、HUD 操作、分红比例与 100G 互转、提前召波、观战只读与后台仿真、接力/胜负规则、断线与房主退出处理）。
- 自动化验收：新增 `tests/coop/phase4_polish.ps1`，包含 Scenario A（Boss 特殊关 + O-7 分裂继承）与 Scenario B（UDP 发现 + 真实硬杀窗口漏怪改道/清零 + 房主退出 HUD）；测试命令补齐 `coop_test_death_spawn_origin`、`coop_test_clear_enemies`/`move_enemies_to_goal` 过滤、`coop_expect` 的 notice/store_paused/level_boss 检查。
- 自检结果：`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 4` 连续 3 轮 PASS；`-Phase 3`、`-Phase 2`、`-Phase 1` 全部退出码 `0`；纯 Lua Unit Tests 经 LÖVE `--unit-test` 执行 PASS；`luacheck` 未安装仍按约定 SKIP。环境说明：无头测试 DDS 占位由脚本按 `.bin` 清单生成本地文件（gitignore）。

### Phase 3：动态经济系统与按需只读观战（kr-agent2）
- Git 流程：先将 Phase 2 测试报告（docs/TEST_REPORT_phase2.md）提交到 feat/phase2 并合并回 master（3c46ce8），再从 master 切出 feat/phase3 分支开发。
- 动态经济 `coop/economy.lua`：
  - `split_bounty(G, x)` 严格守恒：`ally = floor(G * (1 - x) / 2)`，`killer = G - 2 * ally`（余数归击杀者，整数且非负）；击杀掉钱沿用原版 `e.enemy.gold`，不随出怪倍率削减。
  - 击杀赏金批次：`all/systems/enemy.lua` 击杀分支联机模式改为 `coop_economy.on_enemy_killed` 记录原版金币，tick 末 `flush_bounty_batch` 汇总为本端 `bounty_batch` 可靠消息（Host 自结算或客户端发 Host）；Host 按当前比例逐只拆分并广播 `bounty_credit`（含 `ratio_seq`/credits 三端），客户端按 `batch_id` 幂等入账，保证一怪一金、总额守恒。
  - 动态分红比例：仅 P1/房主可 `host_set_killer_ratio(x)`（0~1），比例变更带递增 `ratio_seq` 广播 `ratio_change`，全员更新只读展示并弹出 Toast（“Host changed ratio: killer X% / allies Y% each”）；P2/P3 调用被拒绝。
  - 提前召波奖励：`all/wave_utils.lua` 联机模式改走 `economy.host_wave_reward`，奖励金币按当前 `x` 拆发（P1 得击杀者份额，P2/P3 各得队友份额）并广播 `wave_reward`，同步 `remaining_secs` 到 P2/P3 推进矿工塔 `gold_ts`/`gold_rush_acum` 冷却；HUD/Toast 提示。
  - 100G 零手续费互转：`economy.transfer_100_gold(store, target_seat)` 校验余额 ≥100、固定转 100、`tx_id = seat:seq`，发送端 0.25s 防连点；Host `host_receive_transfer` 幂等去重并可靠投递到账 `transfer_credit`，接收端按 `tx_id` 二次去重后入账 +100G 并弹“Received +100G from Px”Toast；UI 按钮在余额不足时置灰禁用。
  - 联机 HUD `coop/ui.lua`：顶部摘要/Toast、`View P1/P2/P3` 观战切换按钮、非自身队友 `Give Px -100G` 转账按钮（余额不足禁用）、仅房主可见的分红比例控件（±5% 与 0%/50%/100% 预设），P2/P3 仅只读展示比例；HUD 绘制在 `game:draw`，点击命中在 `game:mousepressed` 优先消费。
- 按需只读观战 `coop/spectate.lua`：
  - 队友摘要与危机提示：`coop/session.lua` 每 0.5s 交换 `peer_summary` 并在 Host 聚合广播 `summary_broadcast`（位置、金币、场上敌人数、危险标记）；危险条件含敌人逼近终点（`ni >= end_node - 18`）、Boss/高血量cost、场上敌人数≥6、漏怪/扣血事件（`mark_danger`）以及 `lives<=0`；HUD 队友行显示 `[ALERT]`、观战按钮闪烁 `!`。
  - 订阅与推流：点击观战按钮调用 `set_spectate_target`，经 Host 转发 `spectate_subscribe` 到被观战端（支持 P1→P2 直达与 P2→P3 Host 中继）；仅被观战端在存在订阅者时以 20Hz（15~20Hz）从 `store.render_frames` 提取 `z >= Z_OBJECTS` 的非静态动态帧与血条比例 `hp_ratio`（字段含 img 图集区域/pos/offset/r/scale/flip/alpha/z/sort_y/anchor），JSON 序列化后 `love.data.compress("string","lz4",...)` 压缩并 base64 封装，经 ENet Channel 1（unreliable）发送；Host 按订阅路由转发；取消观战/切回自己发送 `spectate_unsubscribe` 停止推流。
  - 观战渲染与只读锁：`game:draw` 在观战状态叠加远端动态帧；`game:keypressed`/`game_gui:keypressed`、`game_gui:mousepressed/mousereleased/wheelmoved/textinput` 严格屏蔽建造/技能/移动/战斗操作，仅保留 HUD 观战按钮点击与相机拖拽（`game:mousepressed` 相机拖动）/滚轮缩放（`game:wheelmoved`）；本地 `simulation:update` 后台照常全速推进不暂停；观战期间 `sound_db:play` 静音常规战斗音效，仅放行 `LooseLife/WaveIncoming/NextWave/Alert/Danger/Warning` 等危机告警音效。
- 测试与自检集成：
  - `main.lua` 新增 `--unit-test` 入口，`scripts/verify.ps1` 第 2 节在缺少独立 `lua/luajit` CLI 时自动用 LÖVE（`lovec.exe --unit-test`）执行 `tests/unit/runner.lua`，`test_economy_contract.lua` 真正执行并通过（不再 SKIP）。
  - 新增 `tests/coop/phase3_economy_spectate.ps1`：三端无头回归覆盖比例修改权限/同步/Toast、P1 与 P2 击杀赏金拆分批次（x=0.6→0.5→0.25，逐次守恒）、100G 转账/防连点/余额不足禁用/重复到账幂等、提前召波奖励拆分与矿工塔冷却同步、队友摘要危机提示、双向观战订阅（P2 看 P1、P3 经 Host 看 P2）、20Hz LZ4 Channel 1 压缩推流（compressed<raw）、只读输入锁、本地后台仿真推进，以及切回自己停止推流。
  - O-5/O-8：测试脚本继续使用三端阶段屏障（`coop_test_barrier`）与长超时/重试保证建连稳定性；Phase 2 的 `coop_test_disconnect_race` 断线竞态回归保留并继续通过；真实 taskkill 硬杀复现按测试报告 O-8 记录留待后续补。
- 自检结果：`powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase 3` 退出码 `0`（unit tests PASS 且 Phase 3 PASS，连续多轮复跑 PASS）；`-Phase 2` 与 `-Phase 1` 回归均退出码 `0`；`luacheck` 未安装仍按约定 SKIP。环境说明：无头测试 DDS 占位仍由脚本按 `.bin` 清单本地生成（gitignore）。

### Phase 3 Gate Review 打回修复（kr-agent2）
- 修复观战渲染层级错位（`all/game.lua` 两个 `draw_game()` 分支 + `coop/spectate.lua` + `coop/ui.lua`）：
  - 新增 `game:get_coop_draw_plan()`：观战时 `base_max_z = Z_OBJECTS(3000)`、`skip_local_dynamic = true`、`draw_local_numbers = false`、`draw_remote = true`，非观战保持 `Z_SCREEN_FIXED - 1` 与原逻辑。
  - `draw_game()` 在观战状态下先用 `draw_frames_range(..., Z_OBJECTS)` 仅绘制本地静态地形底座，再通过 `spectate.advance_last_idx_past` 将 `last_idx` 推进越过所有 `< Z_SCREEN_FIXED` 的本地动态世界帧；随后在带 `d.world_offset` 的世界坐标系内调用 `coop_spectate.draw_remote(self, true)` 叠加远端动态快照；跳过本地 `d.numbers_draw(self)`；之后仍按原流程绘制 `Z_SCREEN_FIXED..Z_GUI-1` 与 `game_gui`。`coop/ui.lua` 删除重复的 `spectate.draw_remote` 调用（避免远端快照覆盖 HUD）。
  - `spectate.draw_remote(game, world_transform_applied)` 支持调用方已应用世界变换（含 `world_offset`），也保留独立调用时的自建变换（自动补 `d.world_offset`）。
- 修复观战血条宽度公式（`coop/spectate.lua`）：`render.lua` 已把血条帧 `scale.x` 算成 `hp / hp_max * bar_width`（有 `black_bar_hp` 时按对应最大血量），新增 `spectate.get_bar_draw_params(f)` 直接使用 `f.scale[1]` 作为宽度、`f.scale[2]` 作为高度，不再重复乘 `bar_width` 与 `hp_ratio`；`draw_remote` 按该参数绘制矩形血条。
- 回归断言补充：新增测试命令 `coop_test_spectate_render_checks`（`tests/coop/phase3_economy_spectate.ps1` 中 P2/P3 观战期间调用），断言观战分层计划（`base_max_z=Z_OBJECTS`、跳过本地动态帧/本地数字、在世界层绘制远端、GUI 起始 `Z_SCREEN_FIXED`）、`advance_last_idx_past` 跳帧结果与血条绘制参数（`w == f.scale[1] == 137`、`h == f.scale[2] == 4`、位置正确），并由脚本校验输出 `layering_verified=true`、`bar_params_ok=true`。
- 自检结果：`scripts/verify.ps1 -Phase 3`、`-Phase 2`、`-Phase 1` 全部退出码 `0`（含单元测试经 LÖVE `--unit-test` 真实执行 PASS；`luacheck` 未安装 SKIP）。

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
