# Project Agents.md Guide

This is a [MoonBit](https://docs.moonbitlang.com) project.

You can browse and install extra skills here:
<https://github.com/moonbitlang/skills>

本地已克隆 MoonBit skills 仓库，技能可直接从本地读取：
`E:\IDEProjects\moonbit-skills`（结构：`skills/<name>/SKILL.md`，进入项目会话时按需加载其中的技能）。

## Project Structure

- MoonBit packages are organized per directory; each directory contains a
  `moon.pkg` file listing its dependencies. Each package has its files and
  blackbox test files (ending in `_test.mbt`) and whitebox test files (ending in
  `_wbtest.mbt`).

- In the toplevel directory, there is a `moon.mod` file listing module
  metadata.

## Coding convention

- MoonBit code is organized in block style, each block is separated by `///|`,
  the order of each block is irrelevant. In some refactorings, you can process
  block by block independently.

- Try to keep deprecated blocks in file called `deprecated.mbt` in each
  directory.

## Tooling

- `moon fmt` is used to format your code properly.

- `moon ide` provides project navigation helpers like `peek-def`, `outline`, and
  `find-references`. See $moonbit-agent-guide for details.

- `moon info` is used to update the generated interface of the package, each
  package has a generated interface file `.mbti`, it is a brief formal
  description of the package. If nothing in `.mbti` changes, this means your
  change does not bring the visible changes to the external package users, it is
  typically a safe refactoring.

- In the last step, run `moon info && moon fmt` to update the interface and
  format the code. Check the diffs of `.mbti` file to see if the changes are
  expected.

- Run `moon test` to check tests pass. MoonBit supports snapshot testing; when
  changes affect outputs, run `moon test --update` to refresh snapshots.

- Prefer `assert_eq` or `assert_true(pattern is Pattern(...))` for results that
  are stable or very unlikely to change. For snapshot tests that record
  structured debugging output, derive `Debug` and use `debug_inspect`, rather
  than deriving `Show` for debugging. For solid, well-defined results (e.g.
  scientific computations), prefer assertion tests. You can use
  `moon coverage analyze > uncovered.log` to see which parts of your code are
  not covered by tests.

## 本仓验证链（巡检基线 2026-12-20，moon 0.1.20261207）

按顺序跑，任一步红就停下修：

```powershell
moon fmt --check                       # 格式门（0 表示无改动）
moon check                             # 类型检查（0 errors；warnings 见下）
moon build --target js                 # js 后端构建
moon test --target js                  # js 全量（当前 969 例 / 7 skip / 0 failed）
$env:PATH = "$PWD\sqlite\vendor;$env:PATH"; moon test --target native   # 747 / 7 / 0
moon test --target wasm                # 695 / 7 / 0
moon info && moon fmt                  # 接口与格式化收口（.mbti 无意外 diff 才算安全重构）
```

- **native 必须前置 `sqlite/vendor` 进 PATH**：测试二进制链接 `sqlite/vendor/sqlite3.lib`、
  运行时加载 `sqlite3.dll`；不加会以 `exit code 0xc0000135 (STATUS_DLL_NOT_FOUND)` 整批失败
  （看起来像产品红，其实是环境缺失）。等价入口：`bash scripts/test_all.sh`。
- `moon check` 会刷出大量 `unused_package` / 「`link` without declaring `pkgtype`」告警，
  属已知存量噪音（不计入失败判据）；新增告警仍应就地清掉。
- 测试会在工作区留下 `rhop_native_test/`、`rhop_list_test/`、`monitor_fs_test/` 等运行时目录，均由
  `.gitignore` 挡住；`server.log`（MCP server 运行日志）同理。

## 线上仓库凭据（必读）

- 一切线上仓库操作（git push / release / PR / 包发布）一律使用环境变量认证：`GITCODE_TOKEN`、`GITHUB_TOKEN`、`PYPI_TOKEN`。
- 禁止交互式向用户索要账号密码，禁止弹窗要求凭据；缺少对应变量时直接报告，并先完成本地可进行的工作。
- 用法示例：
  - GitHub push：`git push https://x-access-token:${GITHUB_TOKEN}@github.com/<owner>/<repo>.git <branch>`
  - GitCode push：`git push https://oauth2:${GITCODE_TOKEN}@gitcode.com/<owner>/<repo>.git <branch>`
  - mooncakes 发布：`moon publish`，凭据同样取自环境，不向用户要 token。

## 本机文件搜索（先查索引，别全盘遍历）

本机常驻 `mcp-watcher` 文件索引守护（登录自启、实时增量同步），`E:\IDEProjects\AI` 与 `D:\work\clip` 已建库。找文件不要用 `Get-ChildItem -Recurse` / `find` / `grep -r`，先跑：

```powershell
& 'E:\IDEProjects\AI\_build\native\debug\build\cmd\main\main.exe' search 'E:\IDEProjects\AI' --keyword '<关键词>'
```

可追加 `--ext mbt`、`--type file|dir`、`--limit n`、`--format jsonl`；参数详解与守护管理见 `E:\IDEProjects\AI\mcp-watcher\AGENTS.md`。
