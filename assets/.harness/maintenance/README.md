# 维护记录（maintenance）

harness **自身**的升级、体检、脚本调整、规则回灌写在这里，**不要**写进 `.harness/changes/`。

## 为什么单独放

`.harness/changes/<特性>/` 是**业务任务**的目录：`metrics.ps1` 拿它算 A6（纠正次数、实现层纠正），
`stage-gate` 拿它判验收标准、影响面、任务拆分。升级 harness 不是业务任务——把它写成
`changes/harness-upgrade-1.34.1/summary.md` 会让维护动作混进任务统计，稀释或扭曲那些指标，
也会让「哪个目录是真实需求」变得难以判断。

## 怎么用

```
.harness/maintenance/<名>/notes.md     （自由格式：做了什么、为什么、验证命令与结果、回滚点）
```

- 一次升级 / 一次体检 / 一次脚本大改 = 一个目录，目录名用可排序前缀，如 `2026-11-26-upgrade-1.34.1`
- 不需要 `summary.md` 的字段模板，也不参与 `check-summary` / `stage-gate` 的判定
- 升级前后的证据（verify 输出、备份路径）直接贴在 `notes.md` 里
- `.installed-version` 仍然记录当前版本与最近一次升级结论，两者互补：一个是当前状态，一个是历史

## 与旧目录的兼容

历史项目里可能已有 `.harness/changes/harness-upgrade-*`。`metrics.ps1` 与 `verify-harness.ps1`
会把这类目录排除在任务统计之外并给出提示；把它挪到 `maintenance/` 之后提示消失。
