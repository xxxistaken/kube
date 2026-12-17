# Agent Note: 升级 faary/agent-worker 到 0.0.37（S3 / Firehose 改用 aioboto3、配置 activity_executor）

Status: implemented

## Problem

`faary` 的六份 `agent-worker` Deployment 仍 pin 在 `0.0.36`，migration 为 `0.0.6`。上游 `worker-0.0.37`（提交 `cacf25c`，相对 `worker-0.0.36` 还有 `91ad358` / `cacb649` / `3a5708f` / `9b21cbf`）有两处运行时变化：

- 存储与 Firehose 仍用同步 `boto3` 客户端：`S3StorageDriver` 靠 `asyncify`（`asyncio.to_thread`）包阻塞调用，`MiscActivities` 另起后台线程写 Firehose；代码已是 async 但底层仍占线程池 / 额外线程。
- `run_worker()` 构造 Temporal `Worker` 时未传 `activity_executor`，Temporal Python SDK 要求非 async activity 必须有 executor，否则启动即报错；目前 activity 全为 async，但后续新增同步 activity 会踩到。

同批还有依赖调整（`boto3` → `aioboto3>=15.5.0`、dev `boto3-stubs` → `types-aioboto3`、uv 排除 `tokenizers` 的 `huggingface-hub` 传递依赖、`uv.lock` 刷新）与 `lint.sh` 改用本地 venv 里的 ruff（仅开发工具，不影响镜像运行时）。

## Decision

1. **`faary` 六份主容器一起从 `faary/agent-worker:0.0.36` 升到 `0.0.37`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-bridge`。同一镜像被六个进程共用，只改一部分会让进程版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.37 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：aioboto3 沿用默认凭据链与 region（与原 boto3 相同），S3 / Firehose 权限仍走 SA `agent-worker` 的 Pod Identity；`crontab-dispatcher` 以前启动时不创建 AWS 客户端，现在启动即打开 Firehose 客户端，但它本来就注入 `LOG_STREAM` 并已有同一 SA 的 Firehose 权限。清单除六处 worker tag 外不变；`migration` tag 与所有 `env` / `command` / 探针 / 资源不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.37 的行为（`xxx.agent`）

- 新增 `src/xxxistaken_agent/aws.py`：`open_s3_client(session=None)` / `open_firehose_client(session=None)` 异步上下文管理器，用 `aioboto3.Session().client(...)` 创建并关闭客户端；需要 S3 与 Firehose 时由调用方传同一个 `aioboto3.Session()` 复用。Firehose 配置保持 `connect_timeout=2` / `read_timeout=3` / `max_attempts=1`。
- `activities` / `dispatcher` / `guest` / `worker` 的 main 在退出前持有 S3 与 Firehose 客户端（`finally` 里 `flush_logs` 之后才关闭）；`S3StorageDriver` 直接 `await` `get_object` / `put_object` / `delete_object` / `copy_object` / `rename_object`，删除 `asyncify` 及 `helpers.asyncify`。
- `MiscActivities` 改为注入 `firehose_client`；`_spawn_put` 改为 `asyncio.create_task` 启动 `_put_pending`，去掉 `threading.Lock`，队列只在事件循环内操作。256 条分批、10000 条上限、失败记录回队、`flush_logs` 最多 3 轮 × 15s、`FailedPutCount` 语义不变。
- `worker/__init__.py` 的 `run_worker()` 创建 `ThreadPoolExecutor(max_workers=100, thread_name_prefix="temporal-activity")` 并通过 `activity_executor` 传给 `Worker`，在 `finally` 里 `shutdown(wait=False, cancel_futures=True)`；100 与 Worker 默认 `max_concurrent_activities` 对齐。现有 activity 全为 async，不经过该线程池。
- 依赖：运行时 `boto3` 换成 `aioboto3>=15.5.0`（仍经 `aiobotocore` 传递安装 boto3 / botocore，源码不再直接 import boto3，只保留 `botocore.exceptions.ClientError` 与 `aiobotocore.config.AioConfig`），dev 存根换成 `types-aioboto3[essential,firehose]`；`pyproject.toml` 用 `[tool.uv] exclude-dependencies` 排除 `tokenizers` 的 `huggingface-hub`（只用 `Tokenizer.from_file`），`uv.lock` 随依赖大版本刷新。`lint.sh` 改用本地 venv 的 ruff，仅开发工具。

### 发布注意

- **无 workflow 命令变化**：0.0.37 未改 workflow 代码，在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / crontab workflow 无需 drain / terminate。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **启动阶段多创建 AWS 客户端**：五个 worker（含 `crontab-dispatcher`）起步时都会构造 aioboto3 客户端；aioboto3 / aiobotocore 的初始化依赖默认凭据链与 region，沿用原有 Pod Identity 配置即可。
- **未 apply**：需由人执行 apply 并验证六个 Deployment rollout。

## Alternatives considered

**只升五个 worker Deployment、保留 bridge 在 0.0.36**——六份清单是同一个镜像，只改一部分会让同一服务不同进程版本漂移；且 bridge 也引用 aioboto3 相关依赖，一起升最简单。落选。

**把 `migration` 顺手也改个 tag**——0.0.37 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线，不能因为主镜像升级就顺带改。落选。

**为 aioboto3 新增 endpoint / region 环境变量**——上游没有暴露这些选项，沿用默认凭据链与 region 的行为与 0.0.36 的 boto3 一致；在有需求前不扩清单。落选。

## Consequences

- S3 与 Firehose 的网络调用都在 worker 的事件循环里真正异步执行；`storage_read` / `storage_write` / `storage_rename` 不再占 `asyncio` 默认线程池。
- `crontab_dispatcher` 启动时也创建 Firehose 客户端（以前不碰 AWS 客户端），退出时随 `async with` 关闭；若 Pod Identity / 凭据缺失，启动阶段就会暴露。
- `run_worker()` 统一提供 `activity_executor`，任何 worker 都可以注册同步 `def` activity；`max_workers=100` 与默认并发槽位是隐式耦合，以后显式改 `max_concurrent_activities` 或升级 SDK 改默认值时需同步调整。
- `types-aioboto3` 只在 dev 依赖，运行时不依赖存根包；`aioboto3` 传递依赖 boto3 / botocore 属正常现象。
- 六份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉，migration tag 仍是 `0.0.6`。

## Testing

- 源码侧核对 `git log --oneline worker-0.0.36..worker-0.0.37` 与 `git diff --stat worker-0.0.36..worker-0.0.37`，确认 tag `worker-0.0.37` 指向 `cacf25c`。
- 清单侧核对 `grep -rn 'agent-worker:0.0.37' namespaces/faary` 为六处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过。

## Related

- [agent-worker 初装与部署约定](2026-11-30-add-faary-agent-worker-deployments.md)
- [agent-worker 0.0.36（上一版本）](2026-12-17-upgrade-faary-agent-worker-0.0.36.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.37` tag（`cacf25c`）
- 上游 note `.agents/notes/implemented/architecture/2026-12-17-aioboto3-storage-firehose.md` 与 `…/architecture/2026-12-17-worker-activity-executor.md`（跨仓库，无法用相对链接）
