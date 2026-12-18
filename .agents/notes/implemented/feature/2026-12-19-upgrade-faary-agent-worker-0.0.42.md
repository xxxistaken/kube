# Agent Note: 升级 faary/agent-worker 到 0.0.42（视频分析存储分层与内置 ffmpeg）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 仍 pin 在 `agent-worker:0.0.41`，migration 为 `0.0.6`。上游 `worker-0.0.42` 相对 `worker-0.0.41` 只有一个提交 `066f2b0`（split video analysis storage and bundle ffmpeg tools），修正刚接入的视频分析流程中的三类问题：

- 0.0.41 的 `video_analyse_vlm_inputs` 会把所有请求的关键帧读成 base64 放进 `VlmRequest.images` 并返回给 workflow，`max_vlm_shots=12` 时整片请求约 2.4MB，超过 Temporal payload 限制（`PAYLOADS_TOO_LARGE`），图片字节还会进入 workflow history。
- 输入视频与所有中间产物、最终报告混写在同一 `<output_key>` 前缀下，最终报告需要一份稳定可单独读取的备份位置。
- 镜像通过 `static-ffmpeg` 在运行时下载 ffmpeg/ffprobe，worker 首次执行视频分析依赖外部下载且行为不稳定；需要把二进制直接打进镜像。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.41` 升到 `0.0.42`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.42 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：`agent-worker-video-analyse` 原本就注入 `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL` 与 `S3_BUCKET`，新的 VLM local activity 复用同一组模型配置；清单除七处 tag 外不变。
4. **不自动 apply**：`faary` 非 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.42 的行为（`xxx.agent`）

- **存储 key 分层**：`build_output_key` 在原有 key 前统一加 `intermediate/` 前缀，输入视频与所有中间产物（`.stages/*.json`、`keyframes/`、`packaging/`、`analysis.md` / `analysis.json` 等）都写到 `intermediate/<原 key>`；新增 `build_output_markdown_key(uuid)` 返回 `output/<uuid>.md`，workflow 在上传完 `analysis.md` / `analysis.json` 后额外把 `analysis.md` 备份到该 key。`VideoAnalyseResult` 新增 `uuid` 字段，`ActivityVideoAnalyseReport` 新增 `uuid` 参数，workflow 把本次运行的 `workflow.uuid4()` 带回给调用方。
- **VLM 调用改为 local activity**：`VlmRequest.images` 从 `list[VlmImage]`（`media_type` + `data_b64`）改为相对 `work_dir` 的路径列表；`video_analyse_vlm_inputs` 只返回请求元数据与相对路径。新增 local activity `video_analyse_vlm`（`ActivityVideoAnalyseVlm`，超时 5 分钟、最多 10 次尝试），从本地工作目录读取关键帧、编码为 `data:image/jpeg;base64,...` 后通过 `NamedTemporalChatClient(AgentClientNames.video_analyse)` 调用 worker 配置的 chat client，只返回文本与 usage；workflow 在调用前用 `ActivityStorageRead` 确保每张图片已读回本地，并根据 usage 继续上报 `AgentUsageLog`。图片字节只留在 worker，不再进入 Temporal payload / history。
- **镜像内置 ffmpeg/ffprobe**： `pyproject.toml` 删除 `static-ffmpeg` 依赖，`media.py` / `packaging.py` 删除 `ensure_ffmpeg()`（不再运行时下载）；`docker_inject/ffmpeg` 与 `docker_inject/ffprobe` 作为 Git LFS 文件随仓库分发，`worker.dockerfile` 把它们复制到 `/opt/.venv/bin/`（镜像原有 `PATH` 已包含该目录，无需改清单）。
- **依赖与文档**：`uv.lock` 移除 `static-ffmpeg` 及其传递依赖；上游同步更新了项目文档与视频分析 notes。

### 发布注意

- **在途 `VideoAnalyseWorkflow` 需先 drain / terminate**：0.0.42 改变了 `video_analyse` 队列上 workflow 的命令序列（VLM 从 workflow 内直接调 `NamedTemporalChatClient` 改为调用 local activity `video_analyse_vlm`、调用前新增 `ActivityStorageRead`、完成后新增一次 `ActivityStorageWrite` 写 `output/<uuid>.md`），旧 history 用新代码重放会报非确定性错误；其它队列（dispatcher / guest / worker / crontab-dispatcher）的 workflow 命令序列不变，无需 drain。
- **旧产物不迁移**：0.0.41 写到无前缀 key 的对象（如 `video_analyse/<uuid>/...`、`*.stages/*`）保持原样，新代码只读写 `intermediate/...` 与 `output/<uuid>.md`；不迁移旧数据，若外部消费方依赖旧 key 需另行处理。
- **IAM 前缀**：视频分析桶沿用原有桶级读写权限；若集群侧 IAM 策略按前缀收窄，需要同时放行 `intermediate/` 与 `output/`。
- **镜像体积与启动**：ffmpeg / ffprobe 约各 146MB 直接打进镜像，首次拉取镜像更大，但不再需要运行时下载；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉。
- **无 migration**：apply 不会触发新的 schema 变更（activities init 仍执行 `migrate up`，已到 `0.0.6` 时为空操作）。
- **未 apply**：需由人执行 apply 并验证七个 Deployment rollout，重点看 `agent-worker-video-analyse` 跑通一次带 VLM 的分析。

## Alternatives considered

**只升 `agent-worker-video-analyse` 一份清单**——七份清单是同一个镜像、七个进程共用同一份代码；只改 video-analyse 会让共享代码（存储模型、worker 注册等）出现版本漂移。落选。

**把 `migration` 顺手也改个 tag**——0.0.42 没有 schema 变更，没有新的 migration tag；`agent-worker-migration` 与主镜像各自一条版本线，不能因为主镜像升级就顺带改。落选。

**在清单侧补 `FFMPEG` 路径或下载配置**——ffmpeg/ffprobe 直接复制进 `/opt/.venv/bin/`，镜像现有 `PATH` 已包含该目录；应用不再读额外的 ffmpeg 配置。落选。

**保留 `static-ffmpeg` 作为回退、只改 VLM 路径**——上游已把二进制列为 Git LFS 资产并在构建期复制，运行时下载在 distroless 镜像里不可靠；直接跟随上游内置。落选。

**为旧的无前缀产物做迁移脚本**——这是内部视频分析桶，0.0.41 刚上线且旧 key 产物没有稳定消费方；新版本只切到新布局，旧对象留存即可。落选。

## Consequences

- 视频分析的中间产物与输入都在 `intermediate/` 前缀下，最终报告备份固定为 `output/<uuid>.md`，workflow 返回值带 `uuid`；0.0.41 的旧对象不迁移。
- VLM 图片字节不再进入 Temporal payload / history，`max_vlm_shots=12` 时不再触发 `PAYLOADS_TOO_LARGE`；每个请求改为一次 local activity，单请求失败仍只记 error、不使整个分析失败。
- 视频分析 worker 镜像内置 ffmpeg/ffprobe，不再依赖 `static-ffmpeg` 运行时下载；镜像体积增加约 290MB。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- `video_analyse` 队列在途 workflow 需要先 drain / terminate，否则滚动更新后重放失败。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.41..worker-0.0.42`（`066f2b0`）与 `git diff --stat worker-0.0.41..worker-0.0.42`（`schedule/activities.py`、`activity_models.py`、`params.py`、`workflow.py`、`rea_video/media.py`、`rea_video/packaging.py`、`worker.dockerfile`、`docker_inject/ffmpeg`、`docker_inject/ffprobe`、`pyproject.toml`、`uv.lock`）。
- 清单侧核对 `grep -rn 'agent-worker:0.0.42' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`kubectl create --dry-run=client` 与 `git diff --check` 通过。

## Related

- [agent-worker 0.0.41（上一版本，video-analyse worker 与静态 ffmpeg）](2026-12-18-upgrade-faary-agent-worker-0.0.41-and-video-analyse.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.42` tag（`066f2b0`）
- 上游 note `.agents/notes/implemented/architecture/2026-12-18-video-analyse-temporal-workflow.md` 与 `.agents/notes/implemented/bug-fix/2026-12-19-video-analyse-vlm-payload.md`（跨仓库，无法用相对链接）
