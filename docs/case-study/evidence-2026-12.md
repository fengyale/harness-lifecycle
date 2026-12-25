# 真实运行 7 周证据（2026-10-27 → 2026-12-16，v1.39.1）

> 同一真实存量项目（12 模块 Java 医疗合规审核后端）的**持续使用记录**，
> 与 [案例全文](README.md)（2026-10-29 快照）互补：那份讲"怎么落地、第一版哪里是坏的"，
> 这份讲"用起来之后，哪些机制真在生效、哪些没有"。
>
> 数据取自 2026-12-17 的项目快照（包版本 v1.39.1），原机复核 2026-12-18。
> 所有数字都来自项目内脚本的实际输出，不是估算；项目名 / 表名 / 类名已脱敏。

---

## 0. 一句话结论

7 周、29 个任务、1956 次提交的真实仓库里：**门禁、记录、技能加载、教训晋升都在发生**
（60 次扫描 / 6 次拦截 / 4 次绕过 / 5 条教训晋升且带可执行检查）；
2026-12-18 补上了**第一份成文的两周复盘**（此前 7 周内没有），见 §9；
**不可测的是 lead time**——项目有意不把 `.harness` 入库。

---

## 1. 样本与口径

| 项 | 值 |
| --- | --- |
| 仓库 | 12 模块 Java 后端；总提交 1956（2024-08-21 → 2026-12-16） |
| 安装版本 | v1.39.1；2026-12-17 从 v1.38.9 升级，`verify: PASS`，`pending: 0` |
| 启用时长 | 约 7 周（门禁日志 2026-10-27 → 2026-12-16，143 条事件） |
| 任务记录 | 29 个：26 份 `summary.md` + 3 条 L1 `_small.md`；27 个有度量字段 |
| 技能 | 11 个已装，8 个被 `loaded_skills` 引用；`record-skill` 日志 55 条 / 11 个特性 |
| 静态资产 | 7 张模块卡、4 条红线、7 篇 rules |
| 有意不入库 | `.harness/`、`AGENTS.md`、`scripts/`（验证期选择）；`recordsTracked: false` |

**口径说明**：

- 门禁日志 `.harness/metrics/gate.jsonl`、`.installed-version` 都被 `.gitignore` 忽略，只存在于运行机器上；本页数字取自原机快照。
- 原机自检：`verify-harness` **52 PASS / 3 WARN / 0 FAIL**，`verify-grounding` **9 PASS / 3 WARN / 0 FAIL**，`upgrade-report` **9 active / 0 manual / 0 missing**。
- 快照副本少了两个兄弟仓（`..\medicalinsurance-middle-dll`、`..\dynamic-distmiddle`），只拷本仓会在 grounding 报 4 条 FAIL（3 条 E2 锚点目标不在 + 1 条区间哈希少算）。**那是拷贝假红，不算项目的缺陷**；原机 0 FAIL、绿灯。兄弟仓是新增的、还没有任务，不纳入参考。

---

## 2. A1–A7 验收判定

| 项 | 判定 | 证据 |
| --- | --- | --- |
| A1 先分析再动手 | ✅ 有证据 | 26 份 `summary.md` 全部有 `flow` 与 `touched_modules` 字段（26/26），24/26 有日期、`loaded_skills`、`lesson_id`；`.git/harness-task-started` 与 `.git/harness-current-task`（指向 `fix-dzbl-patient-id-patient-num`）都在，说明开工入口在工作流里被使用 |
| A2 主动加载技能 | ✅ 有证据 | 全量加载率 75.9%（近 14 天 **100%**）；`record-skill` 日志 55 条、覆盖 11 个特性（coding-skill 17、request-analysis 15、sql-review 12、rule-engine 4、expert-reviewer 4、his-dynamic-middle 2、soap-endpoint-verify 1） |
| A3 守约定 | ✅ 抽查 3 条近期改动，3/3 对应到规则条款 | `special-rule-hiscode-maintain`（12-14）：Controller 只透传、逻辑在 Service → `.harness/rules/工程结构.md:67`，红线 R3/R4/R6 无新增；`mz-forced-save-medicalno-fix`（12-15）：红线 R3/R4/R5 无新增、R6 日志仅门诊号/处方ID（无敏感信息）；`fix-dzbl-patient-id-patient-num`（12-15）：按 AGENTS 必跑命令逐模块 `mvn compile`，红线扫描 0 violation（13 files scanned）。另有 4 条红线 + 7 张模块卡（`modules` / `module-triggers` PASS） |
| A3+ 补短板 | ✅ 有记录 | `metrics` 的 shortfalls 列表有 19 条真实"待补短板 / 已补能力"记录（如"并发限次选型缺固定清单"） |
| A4 自跑校验 | ✅ 有证据 | 复跑 `check-summary -Stage final` 26 份：14 通过；11 份是旧格式缺三节（历史债，不阻断）；1 份真实不合格——「开立说明字段展示与导出」`sql_review` 结论写"通过"但 plan 层写"未跑…"，校验器能抓到这种自相矛盾 |
| A5 机器门禁 | ✅ 有证据 | 60 次扫描 / 52 次提交事件 / **6 次拦截** / 4 次绕过（7.7%，近 14 天 0%）；`verify-harness` 的 `gate` 项 PASS（pre-commit 与 pre-merge-commit 都调红线扫描） |
| A6 用户少纠正 | ◐ 半成立 | 任务级：近 14 天 10 任务，平均纠正 1.62（前窗 1.71）、实现层 0.75（前窗 1.14）；预算内 6/10，4 个任务超预算（`corrections>2` 或 `impl_corrections>0`）。项目级：`-Compare` 两个窗口 7 vs 10 个任务，趋势 **FLAT**——方向改善但样本不足以宣称趋势成立；`impl_corrections` 未归零 |
| A7 闭环 | ✅ 有真证据 | 46 个 distinct `lesson_id`；**5 条出现 ≥2 次且全部晋升**（`.harness/lessons-promoted.txt` 里带 `gate=stage10`）；项目自定义 `scripts/check-lessons.ps1` 实跑 **5 项全 PASS**。**复发检查**：5 个已晋升 id 最后一次出现都在 11-28 及以前，`lessons-promoted.txt` 最后修改 11-30，之后 10+ 份 summary 中未再出现。**检查会真失败**：临时副本里加一个无加载路径的规则文档，`load-path` 项立刻 FAIL |

> A1–A5 / A7：数字可查、有原始输出；A6 是**唯一需要更长时间窗口**的一项，当前"半成立"。

---

## 3. 成效数字（三个窗口）

`metrics.ps1` 实测输出（全量 = 装完至今；近 14 天窗口自 2026-12-05；近 28 天自 2026-11-21）：

| 指标 | 全量（7 周） | 近 28 天 | 近 14 天 | 前 14 天 |
| --- | --- | --- | --- | --- |
| 任务数（有字段） | 29（27） | 17（15） | 10（8） | 7 |
| 总纠正 / 平均 | 73 / 2.70 | 25 / 1.67 | 13 / 1.62 | 1.71 |
| 实现层纠正 / 平均 | 40 / 1.48 | 14 / 0.93 | 6 / 0.75 | 1.14 |
| 门禁扫描 / 提交 / 拦截 | 60 / 52 / 6 | 35 / 31 / 5 | 10 / 8 / 1 | — / — / 4 |
| 绕过数 / 绕过率 | 4 / **7.7%** | 2 / 6.5% | 0 / **0%** | — |
| 技能加载率（自报） | 75.9% | 94.1% | 100% | 85.7% |
| 一次通过率 | 73.3% | 66.7% | 75% | — |
| 门禁往返（平均） | 0.40 | 0.56 | 0.25 | — |
| lead time | n/a（0/29 可测） | n/a | n/a | — |
| 复用率（技能对） | 50%（3/6 改善） | 40%（2/5） | 25%（1/4） | — |
| 趋势 | — | — | **FLAT** | — |

补充：

- 评审台账（`reviews.md`）：P0=7、P1=17、P2=20；**6 条 P1 与 5 条 P2 仍 open**（项目业务代码侧待办，见 §5）。
- 教训：46 个 id；5 条晋升；`shortfall` 19 条。
- 绕过率 7.7% 集中在 4 次提交，见 §5；近 14 天为 0。

### 与首份快照（2026-10-29，v1.18.0）相比

| 维度 | 2026-10-29（见 [案例全文](README.md) + `excerpt/`） | 2026-12-16（本页） |
| --- | --- | --- |
| 任务记录 | 4 份 summary（其中 2 份缺字段） | 29 个任务：26 份 summary + 3 条 L1；27 个有字段 |
| 门禁事件 | 4 条（3 次扫描 / 1 次提交） | 143 条（60 次扫描 / 52 次提交） |
| 拦截 | 1 次 | 6 次 |
| 绕过 | 当时尚无绕过计数 | 4 / 52 = 7.7%（近 14 天 0%） |
| 技能加载率 | 67% | 75.9%（近 14 天 100%） |
| 教训晋升 | 1 条（`rule-without-load-path`，无挂载点） | 5 条（全部 `gate=stage10`，检查实跑 5 PASS） |
| 技能数 | 9 | 11（8 个被引用过） |

> 口径：两张表的"任务"是同一项目不同时点；早期没有装前基线，也没有因果设计，只能说明**机制在运转**与代理指标的走向，不能宣称"降低 X%"。

---

## 4. 哪里有效、怎么有效

**① 门禁真的在拦（不是装样子）**

- 机制：`pre-commit` / `pre-merge-commit` 调 `red-line-scan.ps1`（只拦新增行）、`check-summary.ps1`（字段与顺序校验）、SQL 评审门禁；每次扫描写 `gate.jsonl`。
- 数字：143 条事件中 60 次扫描、6 次 `blocked=1`（拦截）、52 次提交事件、4 次 `scanned=0`（绕过）。
- 怎么验：`gate.jsonl` 有 `blocked` 与 `commit.scanned` 两类事件，`metrics.ps1` 直接数出拦截与绕过率。

**② 记录先于代码，而且字段真填了**

- 机制：`harness-start` 建 `summary.md` 骨架、跑 `stage-gate -Stage 1`、写 `.git/harness-task-started`；`requireTaskStart=true`（升级报告显示 ACTIVE）。
- 数字：26 份 summary 全部有 `flow` 与 `touched_modules`（26/26）；24/26 有 `loaded_skills`、`lesson_id`、`date`；`upgrade-report` 9 项全 ACTIVE。
- 怎么验：`check-summary.ps1 -Stage final` 逐份跑（见 A4）；`metrics.ps1 -Json` 的 `tasks` / `tasksWithFields` 对得上。

**③ 技能加载有记录，不是口头自报**

- 机制：加载技能时 `record-skill.ps1 -Skill <名>` 追加 `.harness/metrics/skill-calls.jsonl`；`check-summary` / `stage-gate` 交叉核对。
- 数字：55 条调用记录、11 个特性；`loaded_skills` 与调用日志对照；近 14 天加载率 100%。
- 怎么验：看 `skill-calls.jsonl` 与 `metrics.ps1 -Json` 的 `skills` 字段。

**④ 教训闭环真的闭合了：重复 ≥2 → 晋升成可执行检查**

- 机制：`lesson_id` 写进 `summary.md`；`metrics.ps1` 统计同一 id 次数；≥2 次在 `lessons-promoted.txt` 登记 `id :: check=... :: gate=stage10`；`stage-gate -Stage 10` 真实执行检查。
- 数字：**5 条**（`rule-without-load-path`、`gate-binding-too-strict`、`dont-infer-field-config-from-dev-db`、`scope-expand-on-user-decision`、`visit-no-key-param-mismatch`），全部 `gate=stage10`，检查脚本 `scripts/check-lessons.ps1` 实跑 **5 PASS**。
- 复发与失效验证：5 个已晋升 id 最后一次出现都在 11-28 及以前（`lessons-promoted.txt` 改于 11-30），之后 10+ 份 summary 里未再出现；在临时副本里放一个无加载路径的规则文档，`check-lessons.ps1` 的 `load-path` 项立刻 `[FAIL]`——说明检查不是摆设。
- 怎么验：`powershell -File scripts\check-lessons.ps1 -Root <项目>` → `all promoted-lesson checks passed`。

**⑤ 升级路径经过真实旧版验证**

- 机制：从新包执行 `upgrade-harness.ps1` → 新包自带 `update-harness.ps1` → 写 `.installed-version` + 基线 hash → 跑 `upgrade-report`。
- 数字：`1.38.9 -> 1.39.1`，`verify: PASS`，`pending: 0`；`upgrade-report` 9 active / 0 manual / 0 missing；`verify-harness` `baseline` 项 PASS（包属脚本与基线一致）。
- 怎么验：`.harness/.installed-version` 第 2–3 行 + `scripts\verify-harness.ps1 -UpgradeReport`。

**⑥ 度量能出数，也会承认没数据**

- 机制：`metrics.ps1` 四指标全部来自 `summary.md` + `gate.jsonl` + git，不造数；没有事件标 `unknown`，没有被加载过的技能标 `n/a`。
- 数字：一次通过率 73.3%、门禁往返 0.40、复用率 50%；lead time 0/29 可测，如实输出 `n/a`。
- 怎么验：`metrics.ps1 -Json` / `-Days 14 -Compare`。

---

## 5. 边界与没做到的事（诚实清单）

| # | 事项 | 状态 / 判定 | 说明 |
| --- | --- | --- | --- |
| 1 | 两周复盘 | 此前 7 周缺失 → **2026-12-18 已补第一份** | 结论落盘在 `.harness/changes/2026-12-18-two-week-review/notes.md`，见 §9。之前是"节律没启动"，不是机制缺失 |
| 2 | **lead time 不可测** | 有意选择的代价 | 0 measured / 29 unknown；`.harness/` 不入库 → 记录目录没有 git 提交可锚。同时 `attribution skipped 31`（`not-committed 28` + `ignored 3`）、`recordsTracked=false`。要恢复可观测，需把 `.harness/` 入库或接受代价 |
| 3 | 12 份旧格式 summary | 历史格式债，WARN | 10 月底 ~ 11 月初的旧记录（早于模板的三节要求），`check-summary -Stage final` 报 `acceptance/tasks table has no real row`；不阻断。**不加 `legacy: yes` 豁免**——豁免会把旧任务剔除出均值，让 A6 样本更少 |
| 4 | 4 次绕过（7.7%） | 已复核：内容层 0 违规 | 见下表；12-02 两次伴随 `blocked→commit` 交替且改 SQL 字符串，像是被 SQL 评审门禁拦下后、summary 还没就位时用 IDEA `--no-verify`；11-16 两次同秒连续、此前无 `blocked`，更像 hook 版本/安装空窗（11:48 起扫描恢复） |
| 5 | 6 条 P1 + 5~6 条 P2 评审发现 open | 项目业务侧待办 | `expert-reviewer` 对业务代码的结论（如 `common-rule-inner-limit`、`visitno-join-patient-mismatch`），**不是框架质量问题**；快照 12-17 为 6 条 P1 + 5 条 P2，12-18 复盘为 6 条 P1 + 6 条 P2 |
| 6 | 零加载技能（`redis-cache`、`transaction-consistency`、`slow-sql` 等） | 记退役候选，暂不删 | 28 天窗口列为 `retire candidate`；复盘决定暂不删（10-27 起就装有实证，`slow-sql` 49 天窗口内加载过 1 次，`redis-cache` 12-07 还补了并发锁实证）；`rpa-repudiation` / `his-dynamic-middle` 年龄不足 28 天，满期再判 |
| 7 | 3 条 wiki coverage WARN | 项目 wiki 内容缺口 | `data model / business model / cache` 表格尚未填真实行；非框架问题 |
| 8 | 只有 1 个真实项目 | L3 回灌未发生 | `回灌协议` 要求 ≥2 个项目才晋升 `assets/patterns`；当前只有 1 个 |
| 9 | 趋势 `FLAT` | 样本不足 | 近 14 天 vs 前 14 天：7 vs 10 任务、1.71→1.62、1.14→0.75（12-17 快照口径）；12-18 复盘为 1.71→1.56 / 1.14→0.78；方向改善，但不足以宣称统计意义上的进步 |

### 4 次绕过明细

`gate.jsonl` 中 `commit.scanned=0` 的 4 条（时间为提交时间 / gate 事件时间）：

| 提交 | 时间 | 改动 | 事项 |
| --- | --- | --- | --- |
| `2443eb3e` | 11-16 10:20:57 | 2 文件 4 行 | 外送/实验项目按院内编码(his_code)维护 |
| `3d6d6d15` | 11-16 10:20:58 | 1 文件 9 行 | 特殊规则表列注释补全 |
| `abaed491` | 12-02 09:28 | 1 文件 20 行 | 重复收费按就诊号键修复 |
| `219a130a` | 12-02 09:32 | 1 文件 1 行 | 九院3104问题修复 |

用当前 4 条红线规则（R3/R4/R5/R6）对四次提交的新增行复核：**全部 0 违规，没有漏拦**。

---

## 6. 快照里那 4 条 grounding FAIL 的来历

快照只拷了本仓，没带 `..\medicalinsurance-middle-dll` 与 `..\dynamic-distmiddle`，于是 `his-dynamic-middle` 的 3 条 `[E2]` 锚点目标找不到（3 FAIL），区间哈希因此少算 3 个文件（1 FAIL）。
**原机两个兄弟目录都在**：`verify-grounding` 9 PASS / 0 FAIL，`verify-harness` 52 PASS / 0 FAIL；`his-dynamic-middle` 的 `verified-hash` 于 12-16 刷新为 `a9957603dc0cd217`。
→ 这不是项目缺陷，是快照拷贝不全；原机验证已为绿灯（52 PASS / 0 FAIL），以原机为准。两个兄弟仓是新增的、还没有任务，不纳入参考。

---

## 7. 怎么复现（原机或完整快照）

```powershell
# 安装与升级状态
Get-Content .harness\.installed-version -TotalCount 3
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-harness.ps1 -UpgradeReport
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\verify-grounding.ps1

# 四指标 + 趋势
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\metrics.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\metrics.ps1 -Days 14 -Compare
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\metrics.ps1 -Days 28

# 教训检查
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-lessons.ps1

# 逐份记录校验
Get-ChildItem .harness\changes -Directory | ? Name -ne '_template' | % {
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\check-summary.ps1 -File (Join-Path $_.FullName 'summary.md') -Stage final
}

# 绕过 / 拦截
Get-Content .harness\metrics\gate.jsonl | ConvertFrom-Json | ? { $_.event -eq 'commit' -and $_.scanned -eq 0 }
```

> 提示：`metrics.ps1` 会重写 `.harness/lessons.md` 与 `.harness/reviews.md` 两个 tracked 文件，在快照上试跑前先备份。

---

## 8. 答辩速查（被问到时怎么答）

| 可能被问 | 怎么答 | 数字 |
| --- | --- | --- |
| 门禁是不是摆设？ | 60 次扫描、6 次拦截、52 次提交都有事件；pre-commit + pre-merge-commit 都在 | §3、§4① |
| 有没有绕过？ | 4/52 = 7.7%，集中在 4 个提交；内容层复核 0 红线违规；近 14 天 0% | §5 |
| 记录是不是事后补的？ | 26/26 summary 有 flow / touched_modules，24/26 有 loaded_skills / lesson_id / date；`check-summary` 抓出 1 份 SQL 评审结论自相矛盾（写通过但 plan 层未跑） | A1、A4 |
| 闭环是不是口号？ | 46 个 lesson_id、5 条 ≥2 次全部晋升带 `gate=stage10`，`check-lessons.ps1` 5 项全 PASS | §4④ |
| 有没有变好？ | 近 14 天纠正 1.71→1.62、实现层 1.14→0.75；但趋势判 FLAT，样本 7 vs 10，不下强结论 | §3 |
| 升级可靠吗？ | 真实 1.38.9→1.39.1 通过，`verify: PASS`，9 active / 0 manual / 0 missing | §4⑤ |
| 还差什么？ | 两周复盘 2026-12-18 已补第一份（此前 7 周没有）；lead time 因未入库不可测；6 条 P1 是业务代码待办；仅 1 个项目 | §5、§9 |

---

## 9. 第一次两周复盘（2026-12-18）

原机实跑（`metrics.ps1 -Days 14 -Compare` / `-Days 28` / `-Days 49`），结论落盘在项目
`.harness/changes/2026-12-18-two-week-review/notes.md`。此前 7 周内没有复盘记录——**这是第一次**。

| 窗口 | 任务（有字段） | 平均纠正 | 实现层纠正 | 扫描 / 提交 / 拦截 / 绕过 | 技能加载率 |
| --- | --- | --- | --- | --- | --- |
| 近 14 天（自 12-05） | 11（9） | 1.56 | 0.78 | 10 / 8 / 1 / 0 | 100% |
| 前 14 天 | 7 | 1.71 | 1.14 | — / — / 4 / — | 85.7% |
| 近 28 天（自 11-21） | 18（16） | 1.62 | 0.94 | 35 / 31 / 5 / 2（6.5%） | 94.4% |
| 近 49 天（自 10-31，覆盖 7 周） | 22（20） | 2.8 | 2.05 | 56 / 50 / 5 / 4（8%） | 95.5% |

- 趋势判定：**FLAT**——两个 14 天窗口的关键数字都在降，但样本小，不下强结论。
- 三个决定：① 补技能：暂无（5 条重复教训都已晋升）；② 升门禁：暂无（近 14 天绕过 0，4 次历史绕过复核 0 红线违规）；③ 删除：暂不删，3 个零加载技能（`redis-cache`、`transaction-consistency`、`slow-sql`）记退役候选。
- 下一个两周看：实现层纠正 0.78 → 0；6 条 open P1 收口；模块卡保鲜；2 条 lesson 补一句话摘要；busy 窗口做一次 `consistency-verifier`。
- 与 §3 的差异：§3 是 12-17 快照口径（全量无窗口 = 29 任务）；本表是 12-18 原机口径，有新任务进入，且 `-Days 49` 从 10-31 起算（不含 10-27~10-30 的早期任务）。
