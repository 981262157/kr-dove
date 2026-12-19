# kr 项目 Phase 5 测试报告（TEST_REPORT_phase5.md）

> **测试人**：kr-agent3（测试工程师）
> **测试时间**：2026-12-19 15:00 ~ 16:00；追加减验 2026-12-19 16:20（fix/remove-startup-quiz）
> **被测版本**：`feat/phase5` @ `e5be744`（feat(phase5): 可玩化收尾——图形大厅、全量资源、P4-1/O-10 修复、骨骼观战），基于 master @ 281a8a1
> **验收依据**：PRD v1.1（F1.1 图形化收尾 / P2 项）、TRD v1.0 延伸目标、Phase 4 报告 P4-1/O-10 与 kr-agent1 验收指令清单
> **结论**：**PASS（Round 1 一次通过）** —— 全量资源独立校验 5175/5175 条目 size+sha256 全匹配（0 占位残留）、图形大厅流程与门禁、P4-1/O-10 修复、观战 exoskeleton 序列化/绘制、真实窗口冒烟全部验证通过；`verify.ps1 -Phase 5` 独立复跑 3/3 确定性 PASS，-Phase 4/3/2/1 全回归 PASS。已按 WORKFLOW 3.4 handoff kr-agent1 做最终 Gate 审查。

---

## 一、测试环境

| 检查项 | 状态 | 说明 |
| :--- | :--- | :--- |
| LÖVE 11.5（lovec.exe / love.exe） | ✅ | 无头 `-test`、`--unit-test`、真实窗口均正常 |
| luacheck | ⚠️ SKIP | 未安装（提测说明如实标注） |
| 美术资源 `_assets` | ✅ 全量 | 约 4.6GB，未入 git（gitignore）；占位 DDS 已全部替换 |

## 二、全量资源独立校验（测试方自研 KRIR v2 解析器）

不依赖开发自检声明，测试方按 `scripts/assets/binary.lua` 的 KRIR v2 格式独立实现解析与校验：

| 项 | 结果 |
| :--- | :--- |
| 索引完整性（payload sha256 尾部校验） | ✅ OK |
| 条目总数 | ✅ 5175/5175（dds 633、ogg 4526、png/ttf/otf/ttc 16） |
| 缺失 / size 不符 / sha256 不符 | ✅ **0 / 0 / 0**（逐文件实测，共校验 4.81GB） |
| 136 字节占位 DDS 残留 | ✅ 0 个 |

## 三、独立复跑结果（verify.ps1）

| 运行 | 结果 |
| :--- | :--- |
| `verify.ps1 -Phase 5` 连续 3 轮 | ✅ **3/3 PASS**（图形大厅流程 + 房间名/物理 IP 发现 + exo 观战断言 + 真实窗口冒烟） |
| 回归 `-Phase 4 / 3 / 2 / 1` | ✅ 全部 PASS |
| 纯 Lua 单元测试（`--unit-test`） | ✅ PASS |

## 四、验收覆盖与独立验证

### 4.1 开发套件覆盖（逐项确认通过）
- **图形大厅流程**：地图界面入口 → 大厅主/房间两页；P1 填昵称/房间名/英雄/端口/关卡/四项倍率 `host_create` 建房；P2/P3 `lobby_wait_room`（断言房间名 + `require_physical` 物理网段）→ `join_room_1` 加入；Ready 切换；全连接且全 Ready 后 `start_match` 才生效；LOADING 后配置锁定（倍率 1.5/1.2/1.1/1.25 三端一致）；房内 P1 倍率 +/- 微调即时生效。
- **观战 exoskeleton**：`remote_exo_frame_count>=1`、`remote_exo_parts_min>=1`、Channel 1 不可靠到达、LZ4 压缩 < 原始、`coop_test_spectate_render_checks` 分层断言随套件通过。
- **真实窗口冒烟**：love.exe 正常拉起存活 6s、启动日志无 Error/stack traceback。

### 4.2 测试方独立新增验证（本轮补充，全部通过）
- **未全员 Ready 禁点 Start（G3 门禁）**：P2 加入但未 Ready 时 Host 点击 `start_match` → 被拒（result.error="All players must be connected and ready"，界面停留房间页，会话仍 LOBBY 未开局）；全员 Ready 后点击 → 正常进入 IN_GAME ✅
- **非法端口**：建房端口 `70000` → `host_create` 被拒（`invalid port: 70000`，停留主页）；客户端 join 端口 `70000` → 立即拒绝 ✅
- **不可达 IP**：join `203.0.113.99` → 15s 内 `ENDED(connect_failed)`（复用 Phase 1 修复的连接超时语义）✅
- **P4-1 复验**：发现列表条目含真实房间名（此前 `name:""` 已修复）✅
- **O-10 复验**：发现条目 IP 为物理网段 `10.208.153.184`，不再是虚拟网卡 `198.18.0.1`（rank_ipv4 评分生效）✅
- **空房间名行为**：`room_name=""` 允许建房（无崩溃，房间页正常）——PRD 未强制要求非空，记录为可用性行为，非缺陷。

### 4.3 代码审查要点
- `coop/lobby_ui.lua`（1139 行）：输入/命中分层、`action_start_match` 双门禁（connected && ready）、`host_config_from_fields` 倍率传递、错误走 `set_error` 不崩溃。
- `coop/discovery.lua`：`rank_ipv4` 网卡评分（192.168/10/172.16-31 加权、默认网关加分、跳过 198.18/19 虚拟段）、同端口保留高评分 IP。
- `coop/spectate.lua`：exo 帧序列化（图集/quad/trim/size/ref_scale/部件变换，跳过隐藏与 type=8）、`spectate_exo_frames_min/parts_min` 断言通道。

## 五、验收标准核对表（Phase 5 可玩化收尾）

| 交付项 | 结果 |
| :--- | :--- |
| `_assets` 全量资源到位且非占位 | ✅ 5175/5175 独立校验（0 占位残留） |
| 图形化联机大厅（入口/两页/建房/发现加入/Ready/Start 门禁/配置锁定） | ✅（含未 Ready 禁点 Start 边界实测） |
| P4-1 房间名传播至发现列表与房间页 | ✅ 复验通过 |
| O-10 物理局域网 IPv4 优先（避开 198.18 等虚拟网卡） | ✅ 复验通过（10.208.x） |
| 观战 exoskeleton 序列化与绘制（含跳过隐藏/type=8） | ✅（frames/parts 断言 + render_checks） |
| IP 直连保留 + 非法输入处理 | ✅（invalid port / connect_failed 实测） |
| 真实窗口可玩性冒烟 | ✅（开发 6s + 测试方独立 8s 存活，日志干净） |
| **提测门槛：`verify.ps1 -Phase N` 退出码 0** | ✅ 3/3 确定性 PASS |
| **全量回归：Phase 1~4** | ✅ PASS |

## 六、追加减验：fix/remove-startup-quiz @ 05476c9（2026-12-19，PASS）
> Gate 后追加小修复：main.lua 启动链移除 must_read 首启答题页与 update_manager 联网更新（后者曾按远端 hash 覆盖本地联机源码）。

- **diff 审查**：仅移除 loader 两条目与两个 load 函数，launcher/settings/director/存档/联机逻辑零改动；残留 must_read/update_manager 引用仅在旧版本 changelog 数据文件（未加载）与休眠模块本身，启动链不再触达。
- **复跑**：`verify.ps1 -Phase 5` ×3 全 PASS —— 真窗口冒烟改为 `-skip_settings` 启动（不再依赖 `-skip_must_read`），断言存活 8s、日志无 Error、截屏彩色像素占比 0.636~0.644 确认直接进入地图界面；-Phase 1 / -Phase 3 回归 PASS。
- **独立真窗口验证**：测试方自启 love.exe 8s 存活、日志零 quiz/update_manager/updater 字样（无答题页、无联网回退风险）、无 Error。
- **追加减验判定：PASS** —— 可合回 master。

## 七、追加减验：fix/lobby-ui-layout @ fdc648b（2026-12-19，PASS）

> Gate 后追加界面重排：大厅/HUD 动态字高布局引擎 + 真窗口资源加载死锁修复。

- **diff 审查**：sound_db.lua / image_db.lua 仅在 queue_load_done 终局分发处 push→supply（非阻塞投递）+ 线程 DONE 后 break，无头与真窗口加载管线行为验证均正常（见下）；lobby_ui/coop/ui 布局引擎改动不影响 harness 命令与既有断言。
- **截图目视核查（4 张全查）**：1280x720 与 1920x1080 的大厅主页/房主房间页排版均无重叠、无截断、无越界，字号随窗口自适应（1920 下字体更大、行距一致）；Start Match 在未全员 Ready 时正确置灰；面板背后地图美术正常渲染（全量资源加载生效）。
- **复跑**：`verify.ps1 -Phase 5` ×3 全 PASS（真窗口 -windowed 1280x720 冒烟，截屏彩色占比 0.457~0.458 确认进地图）；**Unit summary: 2 passed, 0 failed**（新增 test_ui_layout.lua 多分辨率断言随 runner 真实执行）；-Phase 4/3/2/1 回归全 PASS。
- **独立真窗口验证**：测试方自启 love.exe（windowed 1280x720）8s 存活、启动日志零 Error——**声音加载错误 0、图片加载错误 0**（对比修复前真窗口日志大量 Failed to create audio source），非阻塞 supply 改动未引入丢文件/死锁回归。
- **追加减验判定：PASS** —— 可合回 master。

## 八、v1.0 Windows 发布包验收（chore/package-v1 @ 7bc8839，2026-12-19，PASS）

- **diff 审查**：main.lua fused mount 逻辑安全（isFused 检测 + probe 同级 assets_index.bin 后追加挂载 exe 目录，不覆盖归档代码，仅发布模式生效）；.gitignore 已含 `dist/`；scripts/package.ps1（283 行）参数/空间预检/校验链完整。
- **发布包结构**（D:\vscode\kr\dist\kr-coop-v1.0-win64）：kr-coop.exe / kr-coop-console.exe / 全部 LÖVE 11.5 运行时 DLL / license.txt / 启动脚本 / README_启动说明.txt ✓；**kr-coop.exe SHA256 独立复算 = 声明值**（04a44e5…8d45fe，33947483B）✓；**同级 _assets 5749/5749 文件与源 _assets 逐文件一致（0 缺失/0 多余/0 字节差异，总数相等）** ✓；.love 仅 32MB 代码不含 _assets（规避 zip32/PE 4GB 上限）✓。
- **截图目视**：v1.0_pkg_lobby_main / lobby_room 1280x720 渲染与源码版一致（Start Match 置灰正确）✓。
- **独立启动**：测试方自启 dist 内 kr-coop.exe（WorkingDirectory=输出目录，-skip_settings -windowed 1280x720）8s 存活、日志零 Error、零 quiz/update 活动——fused mount 生效、不依赖源码目录 Lua ✓。
- **回归**：verify.ps1 -Phase 5 PASS（Unit summary 2 passed, 0 failed）✓。
- **验收判定：PASS** —— 可合并回 master 并打 tag v1.0。


## 九、最终判定与流转

- **Round 1 判定：PASS。** 无 P0/P1/P2 缺陷；空房间名行为记录为观察项（非缺陷）。
- 按 WORKFLOW 3.4：已 handoff `kr-agent1` 做最终 Phase Gate 审查。
- **最终 Gate 结果（2026-12-19）：PASS。** kr-agent1 确认 master..feat/phase5 @ e5be744 遵守 TRD 三条红线（screen_map/director 最小钩子、大厅/发现/exo 观战隔离于 coop/、房间名与物理 IP 评分验证、5175/5175 资源 git 外校验），并独立复跑 verify.ps1 -Phase 5 退出码 0；合并收尾（提交 TEST_REPORT_phase5.md 并合入 master）已派发 kr-agent2。
- **Gate 后追加减验（均 PASS，见六/七/八节）**：fix/remove-startup-quiz @ 05476c9（移除启动答题/自动更新）；fix/lobby-ui-layout @ fdc648b（大厅/HUD 动态布局 + 资源加载死锁修复）；chore/package-v1 @ 7bc8839（v1.0 Windows 发布包，SHA256/资产一致性/独立启动验证）。**kr 项目五期 + 三次追加减验全部闭环，v1.0 可合并打 tag 发布。**
