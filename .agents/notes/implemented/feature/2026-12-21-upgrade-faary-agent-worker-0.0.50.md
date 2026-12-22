# Agent Note: 升级 faary/agent-worker 到 0.0.50（存储桶参数拆分、视频分析工具与 120 秒 / 200 MB 限制）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.49`，migration 为 `0.0.6`。上游 `xxx.agent` 的 `worker-0.0.50` 相对 `worker-0.0.49` 有 7 个提交，其中包含**破坏性的 CLI 参数变化**：六个 Temporal worker 入口（`activities` / `dispatcher` / `guest` / `worker` / `crontab-dispatcher` / `video-analyse`）不再接收 `--bucket` / `S3_BUCKET`，改为必填的 `--agent-backup-bucket` / `AGENT_BACKUP_BUCKET` 与 `--video-analyse-bucket` / `VIDEO_ANALYSE_BUCKET`；只改镜像 tag 会让六个进程因缺少必填参数启动即退出。同时 `read_env` 被 `read_config` 取代、所有 storage activity 强制显式传 `bucket`，并新增视频分析 agent 工具与输入限制。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.49` 升到 `0.0.50`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **环境变量按新 CLI 参数重写**：
   - 六个 Temporal worker 都注入两个必填桶：`AGENT_BACKUP_BUCKET=agent-backup-783037964060-us-east-1-an` 与 `VIDEO_ANALYSE_BUCKET=video-analyse-783037964060-us-east-1-an`（值与原 `S3_BUCKET` 的语义对应：前者是会话 / 历史归档 / guest 备份桶，后者是视频分析独立桶）。
   - `agent-worker-crontab-dispatcher` 原先不注入桶，现在 CLI 两个桶都是 `required=True`，必须补上；`agent-worker-video-analyse` 原先只注入视频桶，现在同时注入两个；`agent-worker-activities` / `dispatcher` / `guest` / `worker` 也都在清单里写全两个桶。
   - `agent-bridge` 的 CLI 从不读取桶参数（只连 Temporal / message / tools），清单里旧的 `S3_BUCKET` 是无效变量，升级时删除；bridge 不需要替换成新变量。
   - 清单中所有 worker 的 `S3_BUCKET` 均已移除，改为上述两个新变量。
   - `USE_FACILITIES=true` 的值与注入对象（dispatcher / guest / worker）不变：0.0.50 的入口 CLI 把 `--use-facilities`（`envvar="USE_FACILITIES"`）读入并写入 `MiscActivities.config`，workflow 再经 local activity `read_config` 读取（替代原来的 `read_env`），行为等价。
3. **migration 不变，仍为 `0.0.6`**：0.0.50 没有 schema 变更，最新 migration tag 仍是 `migration-0.0.6`。
4. **不新增 Secret / IAM**：没有新 Secret 键；SA `agent-worker` 的 IAM 角色已覆盖 `agent-backup` 与 `video-analyse` 两个桶的读写与 Firehose 写入（2026-12-19 本机拓扑记录确认角色授予三个桶；新增的视频分析工具复用同一 S3 客户端与权限）。
5. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.50 的行为（`xxx.agent`，`worker-0.0.49..worker-0.0.50`，7 个提交）

- **用 local `read_config` 取代 `read_env`**（`979645d`）：`ActivityReadConfig`（`USE_LOCAL=True`）读取 worker 启动时写入 `MiscActivities.config` 的字典（`ConfigNames`: `use_facilities` / `agent_backup_bucket` / `video_analyse_bucket`），删除 `EnvNames` / `ActivityReadEnv` / `MiscActivities.read_env`，`is_truthy_env` 改名 `is_truthy`。六个入口的 `MiscActivities` 都接收 `config`；配置在启动时快照，改 `USE_FACILITIES` 需要重启 worker。
- **`StorageActivities` 强制显式传 `bucket`**（`d525f78`）：删除默认 `bucket`、`_resolve_bucket`、`ActivityStorageTarget` / `storage_target` / `StorageTarget`；所有 storage activity 的 `bucket: str` 必填。`AgentWorkflow.init_session` 先 `read_config` 读取 `agent_backup_bucket` 并缓存，session 读写、历史归档与 guest session 改名都显式传该桶；`VideoAnalyseWorkflow` 读取 `video_analyse_bucket` 并传给各视频分析 activity。
- **视频分析接入 agent 工具**（`3429df3`）：`VideoAnalyseContext` 挂到 dispatcher / worker（guest 不挂），新增 `video_analyse__run`（只收公开 http(s) URL，启动 `video-analyse-<uuid>` 子 workflow 并等待 `VideoAnalyseResult`，返回 `{success, error, uuid, markdown}`）与 `video_analyse__read_keyframe`（接收报告里的相对路径，`storage_head_object` 确认存在后 `storage_pre_sign` 返回图片 Content，不暴露 bucket / S3 key / 预签名 URL 细节）；0.0.59 起改为先 `storage_head_object` 再经 activities 的 `put_agent_asset` 转存到 agent-assets CDN，以返回的 `cdn_address` 构造图片 Content（见 [0.0.59 note](2026-12-22-upgrade-faary-agent-worker-0.0.59.md)）。
- **视频分析失败也返回结果**（`9db0a57`）：`VideoAnalyseResult` 新增 `success: bool = True` 与 `error: str = ""`；workflow 顶层捕获异常并返回 `success=False` 的结果（保留已确定的 `bucket` / `uuid` / `intermediate_key`），cleanup 仍在 `finally` 执行。
- **视频时长与下载大小限制**（`40422e4`）：`MAX_VIDEO_DURATION_SECONDS = 120`、`MAX_VIDEO_DOWNLOAD_BYTES = 200 MB`；yt-dlp 提取元数据时按 `duration` 拒绝、`max_filesize` / 进度 hook 限制下载字节，下载后用 ffprobe 再查实际时长，超限抛 `VideoTooLongError` / `VideoTooLargeError` 并设为 non-retryable；path / s3 输入也在 `probe_video` 检查 120 秒上限。
- **视频分析 stage 拆成 sync activity**（`2caa71b`）：每个 stage 固定按 `video_analyse_restore`（async I/O）→ sync compute（`video_analyse_probe` / `visual` / `audio` / `speech` / `ocr` / `classify` / `report` / `cleanup`）→ `video_analyse_publish`（async I/O）编排，`video_analyse_acquire` 对 url 源无本地副本时返回 `needs_fetch=True`，由新 sync activity `video_analyse_fetch` 下载；阻塞工作改走 `activity_executor` 线程池。
- 其余提交 `93a00e0` 为临时清理，未改变对外行为。

### 发布注意

- **在途 workflow 需 drain / terminate**：`AgentWorkflow` 在 `init_session` 先调用 `read_config` 再读 session，所有 storage activity 的输入新增必填 `bucket` 字段；`check_use_facilities` 的 local activity 名从 `read_env` 变为 `read_config`；`VideoAnalyseWorkflow` 的命令序列与 stage activity 拆分也全部改变。发布前先 drain / terminate 在途 `dispatch-{uid}`、`guest-{identity_id}`、`subtask-*` 与 `video-analyse` workflow（`CrontabDispatcherWorkflow` 不调用 `read_config` / storage，命令序列不变，只需新 CLI 参数）。
- **六个 Temporal worker 缺任一桶变量会启动即退出**（click `required=True`）；`agent-bridge` 不需要任何桶变量。
- **视频分析上限生效**：超过 120 秒或 200 MB 的视频会在下载前 / 下载后 / probe 阶段被拒绝，`video_analyse__run` 返回 `success=false` 与明确错误说明。
- 未 apply：需由人执行 `./namespaces/faary/apply.sh`，apply 前先在 Temporal 处理在途 workflow；apply 后验证六个 Temporal worker 与 bridge 能正常启动，并确认 dispatcher / worker 的 `video_analyse__run`、`video_analyse__read_keyframe` 可用。

## Alternatives considered

- **只改镜像 tag、保留 `S3_BUCKET`**：0.0.50 的六个入口已不读 `S3_BUCKET`，缺少必填的新桶参数会让 Pod 启动即退出；`bridge` 的旧 `S3_BUCKET` 也没有任何作用。落选。
- **把 `S3_BUCKET` 拆成同名不同值 / 只给用的进程注入**：CLI 的六个入口都要求两个桶必填，`crontab-dispatcher` 虽然不读写 S3 也必须传；只给部分 Deployment 注入会让其它 Pod 起不来。按进程用途分两个桶名并全部注入。落选。
- **只升 video-analyse 或 dispatcher / worker**：同一镜像被七个 Deployment 共用，且 workflow / activity 跨进程版本需一致（dispatcher / worker 0.0.50 的新视频分析工具与 child workflow 结果字段依赖同版本 `video-analyse`），按仓库约定七份一起升。落选。
- **同轮升级 migration**：0.0.50 没有新增 schema / migration tag，仍然使用 `0.0.6`。落选。
- **为 video-analyse 桶补 IAM**：本机 2026-12-19 拓扑记录确认 SA `agent-worker` 的 IAM 角色已授予 `agent-backup`、`video-analyse`（及 `faary-report`）三个桶的读写与 Firehose 写入，无需改动。落选。

## Consequences

- 六个 Temporal worker 的配置依赖两个必填桶；`agent-bridge` 清单删除了无效的旧 `S3_BUCKET`。
- 在途 `dispatch-{uid}` / `guest-{identity_id}` / `subtask-*` / `video-analyse` workflow 在滚动窗口内若未 drain，旧 history 重放到新代码会报非确定性错误；`CrontabDispatcherWorkflow` 不受影响。
- `read_config` 是启动快照：改变 `USE_FACILITIES` 或桶配置需要重启对应 worker；workflow 不再能读取进程运行期环境变量。
- 视频分析限制为 2 分钟 / 200 MB，超限返回清晰的 `success=false` 失败结果；keyframe 工具每次读取需 `read_config` + `head_object` + `pre_sign` 三次 local activity，需要对应 S3 权限（已有）。
- 视频分析 sync stage 会占用 `activity_executor` 线程池（默认 `max_workers=100`），极端并发下可能同时跑满 CPU / 磁盘，后续按负载调整并发。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.49..worker-0.0.50` 为 7 个提交，`worker-0.0.50` 指向 `40422e4`；`git diff --stat` 显示 worker CLI、`schedule/activities`、workflow、video_analyse 模块与文档变更；`migration-0.0.6` 与 `worker-0.0.50` 之间 `migrations/` 无改动，最新 migration tag 仍为 `migration-0.0.6`。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.50`，`agent-worker-migration` 仍 `0.0.6`；六个 Temporal worker 均含 `AGENT_BACKUP_BUCKET` 与 `VIDEO_ANALYSE_BUCKET`，全部 worker 清单已无 `S3_BUCKET`，bridge 无桶变量。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.49（上一版本，视频分析下载统一用 yt-dlp）](2026-12-21-upgrade-faary-agent-worker-0.0.49.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.50` tag（`40422e4`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
