# kr 项目 Phase 3 测试报告（TEST_REPORT_phase3.md）

> **测试人**：kr-agent3（测试工程师）
> **测试时间**：2026-12-19 12:00 ~ 13:00
> **被测版本**：`feat/phase3` @ `0eba4ea36990dff3d4cca123dedf370513675348`（feat(phase3): 动态经济系统与按需只读观战），基于 Phase 2 已闭环的 a0fb58f
> **验收依据**：PRD v1.1（F6.1 / F6.2 / F6.3 / F7）与 TRD v1.0 Phase 3 目标；Phase 2 报告观察项 O-5~O-8
> **结论**：**PASS（Round 1 一次通过）** —— 分红守恒/比例权限/互转幂等/提前召波同步/队友摘要/观战推流与只读隔离全部验证通过，`verify.ps1 -Phase 3` 独立复跑 3/3 确定性 PASS，Phase 1/2 回归 PASS，纯 Lua 单元测试经 `LÖVE --unit-test` 真实执行（不再 SKIP）。已按 WORKFLOW 3.4 handoff kr-agent1 做 Phase Gate 架构审查。

---

## 一、测试环境（缺失项如实标注，未伪造通过）

| 检查项 | 状态 | 说明 |
| :--- | :--- | :--- |
| LÖVE 11.5（lovec.exe） | ✅ | 无头 `-test` + `--unit-test` 正常 |
| luacheck | ⚠️ SKIP | 未安装（提测说明如实标注） |
| lua / luajit CLI | ✅ 替代路径 | 仍无独立 CLI，但 verify.ps1 已改为经 `lovec --unit-test` 执行 tests/unit/runner.lua，纯 Lua 单元测试真实运行 |
| 美术资源 DDS | ⚠️ 占位 | 同前两期，按 `.bin` 清单生成占位（gitignore） |
| 测试脚本 | ✅ | `tests/coop/phase3_economy_spectate.ps1`（开发提供）+ 测试方独立比例边界用例（x=1.0 / x=0.0 + 单 tick 多杀聚合批次，存于 `%TEMP%\kr_test_edge\`） |

## 二、独立复跑结果（verify.ps1）

| 运行 | 结果 |
| :--- | :--- |
| `verify.ps1 -Phase 3` 连续 3 轮 | ✅ **3/3 PASS（exit 0，确定性）**，含单元测试 PASS |
| 回归 `verify.ps1 -Phase 2` | ✅ PASS |
| 回归 `verify.ps1 -Phase 1` | ✅ PASS |

## 三、验收覆盖与独立验证

### 3.1 开发套件覆盖（三端无头，逐项确认通过）
- **击杀分红守恒与比例联动**：x=0.6→0.5→0.25 局内两次调整（ratio_seq 递增、Toast 提示、P2/P3 只读同步），三端赏金分配逐项断言（G=8：x=0.5 → 4/2/2；x=0.25 → 2/3/3，各端 gold 序列 700→704→706→708 精确匹配）。
- **非房主改比例拒绝**：客户端 `coop_assert_ratio_denied`（x=0.9 被拒，ratio_seq 不变）。
- **100G 互转**：UI 点击扣款到账、余额不足按钮禁用、0.25s 防连点（`transfer_spam` 后 gold=50 且按钮禁用）、`duplicate_credit`（tx_id 重放不加钱，三端 gold 不变）。
- **提前召波奖励**：R 按 x 拆发（host killer 份额 / P2、P3 ally 份额），`remaining_secs=10` 同步推进 P2/P3 矿工塔冷却（`miners_gold_ts 100→90`、`gold_rush_acum=10`），Toast 提示。
- **队友摘要与危机告警**：敌怪逼近终点时 `peer_danger_seat=1`、`peer_enemy_min>=1`。
- **观战**：P2→P1、P3→P2 订阅（经 Host 路由），帧经 **ENet Channel 1** 到达、**LZ4 压缩后 < 原始大小**、含 **hp_ratio** 字段；只读输入锁（`coop_test_readonly_attempt` 无状态变化）；退订后 subscriber_count→0 且帧停止；本地后台仿真继续（观战期间 tick 推进正常）。
- **UI 门禁**：仅 Host 有 ratio_minus/plus 按钮，P2/P3 无该按钮但有 view_x / transfer 按钮（F6.2 权限模型）。

### 3.2 测试方独立新增验证（本轮补充，全部通过）
- **比例边界 x=1.0 与 x=0.0**（PRD 允许 0%~100%，开发脚本未覆盖极值）：
  - x=1.0：Host 单 tick 连杀 3 只 bandit（聚合批次）→ Host `+24`（700→724），P2/P3 恰好 `+0`（gold 保持 700）；守恒 24+0+0=24=3×G ✓
  - x=0.0：Host 再杀 2 只 → Host `+0`（保持 724），P2/P3 各 `+8`（floor(8×1/2)=4×2）→ 708；守恒 0+8+8=16=2×G ✓
  - 客户端经 `coop_wait killer_ratio` 事件驱动同步（ratio_seq/broadcast 到达后断言，消除采样竞态）。
- **多杀聚合批次**：单 tick 3 杀仅产生一次 batch（host 精确 +24 而非重复累计），`batch_id` 幂等无重复入账。
- **代码审查**：`processed_batches[batch_id]` 双端幂等表、`tx_id` 互转去重、`love.data.compress("lz4")` + base64 传输、20Hz 推流与 Channel 1 不可靠通道均落地。

### 3.3 前期观察项跟进
- O-5（ENet 建连间歇失败）：本轮 3 轮 verify + 独立用例建连全部成功，未再复现；维持观察。
- O-8（真实硬杀断线回归）：开发在 phase2 套件保留模拟竞态回归；建议 Phase 4 收尾时一并补真实 taskkill 用例（维持建议）。
- 纯 Lua 单元测试 SKIP 问题：**已解决**（verify.ps1 经 `--unit-test` 真实执行 `test_economy_contract.lua`：split_bounty 守恒网格 G×x 全通过、余额不足转账不扣款）。

## 四、验收标准核对表（TRD Phase 3）

| TRD Phase 3 交付项 | 结果 |
| :--- | :--- |
| `coop/economy.lua`：击杀分红 x/(1-x)/2、tick 聚合广播（batch_id 幂等） | ✅（含 x=0/1 边界与多杀批次守恒实测） |
| 房主局内随时调整 x 的 HUD 与同步提示（P2/P3 只读） | ✅（ratio_seq/Toast/客户端拒绝） |
| 提前召波奖励按 x 拆发 + remaining_secs 推进矿工冷却 | ✅（100→90 实测） |
| 100G 零手续费互转（余额校验/防连点/tx_id 幂等/到账提示） | ✅（UI 点击与幂等重放实测） |
| 队友状态摘要 0.5s + 危机告警 | ✅（peer_danger 实测） |
| `coop/spectate.lua`：按需 LZ4 压缩推流（Channel 1 不可靠）、只读渲染替换与输入隔离、后台仿真继续、P2→P3 中继 | ✅（压缩比/通道/hp_ratio/只读/退订实测；音效隔离与相机拖拽为代码审查确认，无头不可交互断言） |
| 阶段验收：x 60%↔34%/100% 调整与互转 100G 均金额守恒；观战时己方不受影响且无法误操作 | ✅（含 x=1.0/x=0.0 极值扩展） |
| **提测门槛：`verify.ps1 -Phase N` 退出码 0** | ✅ 3/3 确定性 PASS |

## 五、Gate 审查补充发现（2026-12-19，渲染层，待修复后复测）

> 测试方无头验证（render=false）无法覆盖渲染层，以下两项由 kr-agent1 Gate 代码审查发现，属我 Round 1 报告的盲区，如实补充记录：

| 编号 | 严重程度 | 描述 | 状态 |
| :--- | :--- | :--- | :--- |
| G3-1 | P2 | 观战时 `all/game.lua draw_game` 仍绘制本地 Z_OBJECTS+ 实体与 numbers_draw，且 `coop/ui.lua` 在 game_gui 之后叠加 `spectate.draw_remote`，未在 draw_game 内替换世界动态层 → 本地与远端画面双重绘制（违反 F7.2 只读渲染替换） | ✅ 6a534eb 已修复并复测 |
| G3-2 | P2 | `coop/spectate.lua draw_remote` 血条宽度按 `bar_width * scale.x * hp_ratio` 计算，而 render.lua 已令 `scale.x = hp/hp_max * bar_width` → 血条双重缩放显示错误 | ✅ 6a534eb 已修复并复测 |

**修复复测（Round 2，@6a534eb，PASS）**：`get_coop_draw_plan()` 分层计划（base_max_z=Z_OBJECTS / skip_local_dynamic / draw_local_numbers=false / draw_remote / gui_min_z=Z_SCREEN_FIXED）+ `advance_last_idx_past` 跳帧 + `get_bar_draw_params`（宽度直接取 f.scale[1]，不再乘 bar_width/hp_ratio）+ `coop/ui.lua` 移除重复调用，代码审查逐项对齐 Gate 要求；新增 `coop_test_spectate_render_checks`（合成帧列表验证跳帧语义与血条参数）随套件断言，`verify.ps1 -Phase 3` 复测 **4/4 PASS**（脚本强校验 `layering_verified:true`/`bar_params_ok:true`），-Phase 2/-Phase 1 回归 PASS。

- 衍生观察项 **O-9**：render=false 无头回归对渲染层（绘制层级/叠加顺序/视觉缩放）存在盲区，本期两缺陷均由 Gate 代码审查补获。建议 Phase 4 增加一条 `set_render true` 的短时渲染烟囉用例（至少验证 draw_game 不重复绘制与远端帧替换生效），并保持 Gate 代码审查作为渲染层的必要补偿。
- 本报告第二节 Round 1 自动化结论仍然有效（经济/观战逻辑与网络层行为）；渲染层缺陷不改动本期已验证的网络/经济语义，但 Phase 3 闭环以两项修复复测通过为准。

## 六、最终判定与流转

- **Round 2 判定：PASS（含 Gate 渲染层修复复测）。** G3-1/G3-2 已修复并复测通过，无未关闭缺陷。
- Gate 审查流转：kr-agent1 发现 → 定向 handoff kr-agent2 修复（@6a534eb）→ kr-agent3 复测 PASS → **kr-agent1 确认 Gate 闭环（2026-12-19，0eba4ea..6a534eb 全部验证，独立复跑 verify.ps1 -Phase 3 exit 0）**；Phase 4 已派发 kr-agent2。Phase 3 闭环。
- 环境缺失项（luacheck、DDS 占位）已如实标注，不影响本轮判定口径（与提测声明一致）。
