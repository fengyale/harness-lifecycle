# 变更记录模板说明

> 这份 README 是给人看的填写说明；`summary.md` 是干净骨架。**不要把本文件的说明复制进记录**，
> 也不要在 `summary.md` 里保留模板说明、`>` 引用段或未替换的占位符。

## 记录怎么来

- L2 / L3 优先跑 `scripts\harness-start.ps1 -Feature <特性名> -Requirement "<需求原文>"`：
  它从 `summary.md` 骨架生成记录，自动把 H1 写成 `# <特性名> 变更记录`，并预填 `flow` / `touched_modules` / `touched_modules_source`。
- 手工建记录时，复制 `summary.md` 后**第一件事就是把标题改成实际特性名**，再替换其余占位符。
- L0 不建记录；L1 只写 `.harness/changes/_small.md` 一行；只有 L2 / L3 用本模板建目录。
- `harness-start` 的提示或 `request-analysis` 技能只提醒“填字段”，不代表可以保留模板正文；
  完成后要把记录当成给人看的成品通读一遍。

## 两段式流程

1. **阶段 1：先落盘** —— 填完「第一阶段」与「假设与待确认」以及「功能点与验收标准 / 影响面（或技术变更清单）/ 任务拆分」三节后跑：
   `scripts\check-summary.ps1 -Feature <特性名> -Stage initial`
   通过后**单独提交一次**（该提交只包含 `.harness/` 下的文件），再开始改代码。
2. **阶段 5–10：收尾** —— 补「验证方式 / 评审结论 / 部署记录 / 待补短板 / 待沉淀」，最后填文末的「第二阶段：收尾」字段。

`pre-commit` 会拒绝「**新增** summary + `.harness/` 之外的改动」同一个提交（合并 / 压缩合并除外）。
它只能看提交、看不到编辑顺序：**先提交代码、再单独提交 summary 不会被本地 hook 拦住**，这条工序靠流程本身保证；
已存在的 summary 后续与代码一起提交不受影响。

## 清理规则（阶段 1 与收尾都适用）

- 所有 `<...>` 占位符必须替换成真实内容；没有内容的项写「无」「不适用: 原因」或直接删掉该小节/行。
- 只保留本次真正涉及的小节；模板里的示例行、未使用的技术栈小节、空表行都要删掉。
- 记录是交付物，不是模板：提交前通读一遍，确认没有模板说明、没有未定的占位符、标题是实际特性名。

## 第一阶段字段

- 日期：`YYYY-MM-DD`（`metrics.ps1` 按这个日期分窗口；不写就退回文件修改时间并标 undated）。
- `loaded_skills`：记录**全流程**实际加载过的技能。中后段的 `sql-review` / `expert-reviewer` / 评审子智能体也要补上；
  列出的技能必须真实存在于 `.harness/skills/`，否则 `check-summary` 会 WARN；项目已安装的 core 技能
  `request-analysis` / `coding-skill` / `expert-reviewer` 在阶段 10 应出现在列表，确实跳过就写 `load_skip_reason`。
  每次真正调用技能时用 `scripts\record-skill.ps1 -Skill <名>` 记一条；阶段 10 会对「声明但没有调用记录」的技能报 WARN。
- `load_skip_reason`：`loaded_skills` 为 `none` 时必填一句话。
- `touched_modules` / `touched_modules_source`：模块名与 `AGENTS.md` 必跑命令表的「模块」列对齐；
  harness-start 从 plan 预填时 source 写 `plan`，手填或 `-Modules` 写 `manual`。
- `flow`：`L2` 标准 / `L3` 完整；L1 不建本文件。

## 内容三节

- **假设与待确认**：把「没问清楚就动手」的点写成显式假设：时间粒度、范围、边界、口径。全部澄清就写「无」。
  这一节在 `-Stage initial` 校验：占位符会失败；旧记录整节缺失只 WARN。
- **功能点与验收标准**：验收标准必须可验证；表格每个单元格都要有真实内容，ID 列（F1）不算内容。
- **影响面 / 技术变更清单**：模块 / 用户 / 数据 / 接口各写一句；确实没有影响的写「无」。
  只保留实际涉及的技术变更，未使用的小节删掉。
- **冲突与风险**：没有冲突与风险时，整节只写一行「无」。
- **任务拆分**：任务 ≤4h；写清涉及文件总量与是否触发 40% 阈值。

## 验证与评审

- **验证方式**：写命令 / 手工路径 / 证据位置；`integration` 在阶段 5 校验，`smoke` 在阶段 9 校验；
  非占位即可通过（「不适用: 原因」也算），占位符会 FAIL；旧记录整行缺失只 WARN。
- **评审结论**：严重度 / 范围 / 状态 / 指纹 / 问题 / 证据 / 处置 七列固定。
  - 严重度 = `P0` / `P1` / `P2`；范围 = `本次` / `存量`。
  - 发现行状态 = `未修` / `已修` / `转待办` / `接受`；`不适用` 只用于无问题行。
  - 收尾终态（阶段 10）：P0 只能是 `已修`；P1 / P2 = `已修` / `转待办` / `接受`。
  - 合并前（阶段 7）：P0 必须 `已修`（`check-summary -Stage merge`）。
  - P0 / P1 必须带 kebab-case 指纹；写前先查 `.harness/reviews.md` / `.harness/lessons.md`，同一问题复用同一指纹。
  - 无问题时整表只保留一行：`| - | - | 不适用 | - | 本次评审未发现问题 | 六维结论见上 | - |`。

## 收尾字段（第二阶段）

- `lesson_id`：`corrections ≥ 1` 时必填具体 id（kebab-case）；没有教训写 `-`。
  每条纠正写一行，同一条教训复用同一个 id，`--` 后写一句话摘要；写前先看 `.harness/lessons.md`。
- `sql_review`：涉及 SQL 时必填表名 / 语法 / 结构 / 绑定 / 结果 / 计划 / 结论；结论为「通过 / 已改写」时，
  必须引用 `.harness/changes/<特性>/sql-review/` 下真实存在的证据文件（EXPLAIN 或结果摘要）；无 SQL 写「无 SQL 变更」。
- `corrections` / `impl_corrections`：收尾时按实际填；不是先写 0 再改。
- `delivery_status`：`已交付未提交` / `已提交未部署` / `已部署` / `不适用`。
  `不适用` 只给不会上线的改动（纯文档 / investigation / 被否决方案）；L2/L3 代码改动合并后至少写 `已提交未部署`，
  部署发生在收尾后的，**上线后回写**。写 `已部署` 时「部署记录」至少一行真实内容。
- `test_skip_reason`：没有可执行测试命令时必填一句话；有测试命令写 `-`。
- `linked_records`：有跨仓记录写 `repo:path` 或 URL；无跨仓记录写 `-`。

## 历史记录豁免

只有记录日期早于 `scripts/harness-required.json` 的 `summaryLegacy.before`、且本文写了 `legacy: yes` 时，
才跳过收尾字段校验；新任务即使写了也不生效。正确做法是补齐字段，不是打标记。

## 校验入口

- 阶段 1：`scripts\check-summary.ps1 -Feature <特性名> -Stage initial`
- 评审：`-Stage review`
- 合并前：`-Stage merge`
- 收尾：`scripts\stage-gate.ps1 -All -Feature <特性名>`（单阶段 `-Stage` 只用于中途复核）
