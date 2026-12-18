# kr 项目自动化协同开发流程（WORKFLOW）

> **适用角色**：`kr-agent1`（需求/架构 & 阶段审查）、`kr-agent2`（开发工程师）、`kr-agent3`（测试工程师）  
> **关联基线**：[PRD.md](./PRD.md)（v1.1）、[TRD.md](./TRD.md)（v1.0）

---

## 1. 核心流水线总览

```text
[kr-agent1 派发 Phase N]
          │
          ▼
[kr-agent2 开发 + 自检脚本 verify.ps1] ──(未通过: 本地自修)
          │ (自检全绿 + 更新 CHANGELOG.md)
          ▼
[handoff -> kr-agent3 独立验收]
          │
          ├──(FAIL 且打回轮次 < 2)──▶ [写 TEST_REPORT_phaseN.md -> handoff 回 kr-agent2 修复]
          │
          ├──(FAIL 且打回轮次 >= 2)─▶ [触发熔断：暂停自动流转，向主人报 Needs you]
          │
          └──(PASS)─────────────────▶ [handoff -> kr-agent1 Phase Gate Diff 审查]
                                                 │
                                                 ▼
                                      [审查通过 -> 汇报主人验收 / 进入 Phase N+1]
```

---

## 2. 角色职责与红线约定

| 角色 | 职责 | 严禁越界行为 |
| :--- | :--- | :--- |
| **kr-agent1** | 维护 `PRD.md` / `TRD.md` / `WORKFLOW.md`；派发 Phase 任务；在每个 Phase 测试通过后审查 `git diff` 是否遵守 `TRD.md` 三条红线。 | 不写业务代码；不越过主人擅自修改需求边界。 |
| **kr-agent2** | 按 `TRD.md` 分期开发（`feat/phaseN` 分支）；跑通 `scripts/verify.ps1`；维护 `docs/CHANGELOG.md`；修复 `TEST_REPORT_phaseN.md` 提单。 | 一次只做当前 Phase；**严禁跳过本地自检直接提测**；未经主人允许**严禁在本机安装全局软件**。 |
| **kr-agent3** | 按 `PRD.md` 验收标准与 `TRD.md` 当期目标独立跑自动化脚本与边界测试；产出 `docs/TEST_REPORT_phaseN.md`。 | 不修改业务代码；不替开发改配置绕过用例。 |

---

## 3. 自动化交接协议（Orca Handoff 标准格式）

### 3.1 开发 → 测试（`kr-agent2` 完成后自动执行）
满足提测条件（`scripts/verify.ps1 -Phase N` 退出码为 `0` 且 `docs/CHANGELOG.md` 已更新）后，执行：
```powershell
orca orchestration send --to bot:kr-agent3 --type handoff --subject 'Phase N 提测：功能名 (Round R)' --body '分支/Commit: <hash>; 改动文件: <list>; 自检命令与结果: verify.ps1 -Phase N PASS; 请按 PRD 验收标准与 TRD Phase N 验收并产出 docs/TEST_REPORT_phaseN.md。'
```

### 3.2 测试 → 开发（`kr-agent3` 发现 P0/P1 缺陷且 `Round < 2`）
将问题列表写入 `docs/TEST_REPORT_phaseN.md`（含严重程度、复现步骤、期望 vs 实际、怀疑模块）后，自动打回：
```powershell
orca orchestration send --to bot:kr-agent2 --type handoff --subject 'Phase N 测试打回 (Round R/2)' --body '测试报告: docs/TEST_REPORT_phaseN.md; 阻塞缺陷摘要: <top 1-3>; 请修复并重跑 verify.ps1 后重新提测。'
```

### 3.3 熔断规则（防死循环）
- 同一 Phase 最多允许 **自动打回 2 轮**（`Round 1`、`Round 2`）。
- 若 `Round 2` 修复后 `kr-agent3` 仍判定不通过，**立即停止自动派单**，由 `kr-agent3` 将 `docs/TEST_REPORT_phaseN.md` 与卡点上报主人等待人工决策。

### 3.4 测试 → 架构师 Gate Review（`kr-agent3` 全部通过后）
```powershell
orca orchestration send --to bot:kr-agent1 --type handoff --subject 'Phase N 测试通过，请做架构 Gate 审查' --body '测试报告: docs/TEST_REPORT_phaseN.md (PASS); 分支/Commit: <hash>; 请核对 TRD 三条红线与 diff。'
```

---

## 4. 自动化检查门槛（按阶段递增）

| 检查项 | 命令/入口 | Phase 1 | Phase 2 | Phase 3 | Phase 4 |
| :--- | :--- | :---: | :---: | :---: | :---: |
| **Lua 静态检查** | `luacheck`（读取 `.luacheckrc`） | 可选/警告 | 必过 | 必过 | 必过 |
| **纯 Lua 单元测试** | `tests/unit/runner.lua` | 必过 | 必过 | 必过 | 必过 |
| **LÖVE 无头联机回归** | `tests/coop/phaseN_*.ps1`（需 LÖVE 11.5） | 启动与握手 | 接力/防刷钱/判胜 | 分红/100G转账/观战 | Boss关回归 |
| **统一一键入口** | `powershell -ExecutionPolicy Bypass -File scripts/verify.ps1 -Phase N` | 必跑 | 必跑 | 必跑 | 必跑 |

> **环境约定**：未经主人明确同意，任何 Bot 不得私自下载安装全局软件。若 `verify.ps1` 检测到 `love.exe` 或 `luacheck` 缺失，须在报告中明确标注缺失项及跳过范围，不得伪造通过。
