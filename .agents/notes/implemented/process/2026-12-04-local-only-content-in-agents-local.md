# Agent Note: 本机专属内容只写 `AGENTS.local.md`

Status: implemented

## Problem

`AGENTS.md`、`PROJECT_STRUCTURE.md` 与 `.agents/notes/` 都会提交并随仓库分发。开发环境里总有一些只对当前机器成立的信息：线上 registry 的域名、本地源码 checkout 的位置、哪些仓库由本机主动开发、哪些只需要在需要时拉取。把这些写进上述文件会推给其他开发者，不同机器的路径还会互相冲突；写进 note 同样会提交，问题和写进 `AGENTS.md` 一样。

需要一个固定的、被 git 忽略的落点，既能被 agent 读到，又不会进入版本库。

## Decision

- 仓库根目录新增 `AGENTS.local.md`，专门存放只在本机成立、因人而异或不能公开的内容；该文件不提交、不随仓库分发。
- `.gitignore` 增加 `AGENTS.local.md`。本仓库已加入；在新环境里如果缺失，agent 应按用户要求补上，或至少提醒用户补，不能把本地文件直接提交。
- `AGENTS.md` 末尾增加「本机专属内容归 `AGENTS.local.md`」一节，明确禁止落点：`AGENTS.md`、`PROJECT_STRUCTURE.md`、`.agents/notes/` 以及其他会提交的文件。
- 本机的 ECR 域名、各业务镜像对应的本地源码位置与拉取方式写入 `AGENTS.local.md`；这些具体值不复制到本 note 或任何提交文件里。
- 提交到仓库的文档只描述「本机信息该放哪里」这条规则，不描述具体机器的值。

## 与 Agent Note 的关系

Agent Note 是跨机器共享的决策记录，不是机器清单。把本地路径或 registry 域名写进 note 会让同一份 note 在不同机器上互相矛盾，也直接违反这条约定；因此 note 只记录落点与规则，具体内容留在被忽略的本地文件里。

## Verification

- `git check-ignore -v AGENTS.local.md` 命中 `.gitignore` 中的规则；
- `git status --short` 不显示 `AGENTS.local.md`，只显示本次提交的 `.gitignore`、`AGENTS.md` 与这份 note；
- `AGENTS.md` 末尾包含该节，`AGENTS.local.md` 在本机可读写；
- 本 note 与其它提交文件里不出现本机专属的域名或源码路径。

## Alternatives considered

**写进 `AGENTS.md`**——最直接，但会提交并影响所有环境；不同机器的路径无法共存。落选。

**写进 `.agents/notes/`**——note 也会提交，把机器细节混进决策记录；其他开发者 checkout 的仓库里根本没有这些路径。落选。

**写进 `README.md` 或 `PROJECT_STRUCTURE.md`**——同样会提交，而且这两个文件面向所有使用者。落选。

**只放在环境变量或 shell profile**——非交互的 agent 读不到，也不能作为仓库级约定；人也不容易查看。落选。

**放进 `.git/info/exclude` 并约定一个未跟踪文件**——能忽略，但忽略规则是每份 clone 本地的，不随仓库分发；其他成员不知道有这条约定，也不知道该建什么文件。选择 `.gitignore` + 明确文件名。落选。

**把本机信息编码/加密后提交**——仍然会分发，还增加无谓的复杂度。落选。

## Consequences

- 每台机器可以有自己的 `AGENTS.local.md`；仓库里永远没有它，`git clone` 下来的副本默认也没有。
- 需要本机信息时先看仓库根目录的 `AGENTS.local.md`；不存在就向用户询问或按用户提供的信息创建，不要猜测本机路径。
- `.gitignore` 里的这一行是约定的一部分；被误删后本地文件可能被 `git add -A` 带进提交，review 时要留意。
- 本 note 无法告诉读者当前机器的具体值；那是本地文件的职责，也正是这条约定要保护的部分。
