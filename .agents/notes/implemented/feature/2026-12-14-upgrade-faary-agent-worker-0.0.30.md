# Agent Note: 升级 faary/agent-worker 到 0.0.30（修复 0.0.27 镜像 Dockerfile 改动导致无法启动）

Status: implemented

## Problem

`0.0.27` 在带来一次性定时任务的同时切换了 `worker.dockerfile` 的构建方式（把依赖安装拆成 `uv sync --no-install-project` 与 `uv sync` 等多步），构建出的镜像缺少 `xxxistaken_agent` 包，Pod 无法启动。随后上游在 `0.0.28`–`0.0.30` 连续修复 Dockerfile：

- `368838d`（`worker-0.0.28`）把 `uv sync --locked --no-dev` 改为 `uv pip install -e .`，修复缺少 `xxxistaken_agent` 的问题；
- `5dd6235` 回退 Dockerfile 构建脚本，`389695c`（`worker-0.0.29`）重新整理镜像分层复制；
- `8b5a8aa` 格式调整，`23e032b`（`worker-0.0.30`）去掉末尾重复的整份 `.venv` COPY。

`faary` 的六份 agent-worker Deployment 仍 pin 在 `0.0.27`（工作区曾临时回退到 `0.0.26`），无法运行一次性定时任务版本；需要升级到修复后的镜像。

## Decision

1. **六份主容器一起从 `faary/agent-worker:0.0.27` 升到 `0.0.30`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，一起切换避免版本漂移。
2. **migration 保持 `0.0.5`**：`worker-0.0.27..worker-0.0.30` 不包含 `migrations/` 变更，schema 不变。
3. **不新增环境变量 / Secret / IAM**：变化只在 `worker.dockerfile`，没有新增 CLI 参数、环境变量或 AWS 权限。
4. **运行时行为与 0.0.27 相同**：`worker-0.0.27..worker-0.0.30` 的源码差异全部在 `worker.dockerfile`；0.0.27 note 记录的一次性定时任务与 schedule `start_at` / `end_at` 时间窗口能力保持有效。

### 上游 0.0.28–0.0.30 的修复

- `0.0.28`（`368838d`）：`uv sync --locked --no-dev` → `uv pip install -e .`；`worker-0.0.27` 的镜像缺 `xxxistaken_agent` 包的问题由此修复。
- `0.0.29`（`5dd6235`、`389695c`）：回退到 `COPY . /opt` + `uv venv ... && uv sync --locked --no-dev && uv pip install --no-deps .` 的构建脚本，并把 runtime 阶段改为分两次从 builder 复制 `.venv`（先排除 `xxxistaken_agent*` 包，再单独复制该包）；提交后仍保留末尾的整份 `.venv` 复制。
- `0.0.30`（`23e032b`）：删除末尾重复的整份 `COPY --from=builder /opt/.venv /opt/.venv`，只保留排除包后再补包的复制方式；不影响运行时功能。

### 发布注意

- **无 migration 变更**：无需先升 migration，activities 的 init 仍跑 `0.0.5`。
- **无 workflow 命令序列变化**：与 0.0.27 相比运行时命令序列不变，在途 workflow 无需 drain / terminate。
- **使用新的不可变 tag**：`imagePullPolicy: IfNotPresent` 下从 0.0.26/0.0.27 切到 0.0.30 会拉取新镜像；不要覆盖旧 tag。
- **不自动 apply**：`faary` 是线上单元，本次只改清单与文档；由人确认后执行 `./namespaces/faary/apply.sh`（或先 `kubectl diff -k namespaces/faary -n faary`）。
- **文档同步**：`IMAGE_TAG_HISTORY.md` 的当前版本行与更新历史、`README.md` 的引用已在本变更中同步。

## Alternatives considered

**保留 0.0.26 等上游修复**——`0.0.26` 没有一次性定时任务与 schedule 时间窗口，且 0.0.27 的 Dockerfile 问题已经在 0.0.28–0.0.30 修复；继续 pin 旧版会让功能回退。落选。

**部署 0.0.28 或 0.0.29 作为中间版本**——0.0.28 仍是早期尝试修复的 Dockerfile，0.0.29 还保留了重复的整份 `.venv` COPY；直接采用最新的 `0.0.30` 拿到完整修复与清理后的分层，不需要多轮发布。落选。

**在 kube 仓库或集群侧临时绕过镜像缺包**——`xxxistaken_agent` 是镜像内 Python 包，无法通过 Deployment 的 command / env / volume 修补；应在镜像构建侧修复并发布新 tag。落选。

## Consequences

- 镜像恢复可启动，`agent-worker` 六个进程都使用 `0.0.30`；运行时功能与 0.0.27 一致（含一次性定时任务与 schedule 时间窗口）。
- 六份 Deployment 的镜像 tag 仍需一起维护；0.0.27 的升级 note 继续记录运行时功能，0.0.30 只负责修复镜像构建。
- 本次未 apply；集群状态需由人执行 apply 后验证（`kubectl -n faary rollout status deploy/agent-worker-dispatcher` 等）。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.27..worker-0.0.30` 与 `git diff --stat worker-0.0.27..worker-0.0.30 -- ':!worker.dockerfile'`：只有 `worker.dockerfile` 变化。
- 清单侧核对 `grep -rn 'agent-worker:0.0.30' namespaces/faary` 为六处，`agent-worker-migration` 仍一处 `0.0.5`。
- `kubectl kustomize namespaces/faary` 渲染校验通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.27 升级（一次性定时任务与 schedule 时间窗口）](2026-12-14-upgrade-faary-agent-worker-0.0.27.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.30` tag（`23e032b`）

