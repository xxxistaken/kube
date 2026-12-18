# Agent Note: 升级 faary/agent-worker 到 0.0.41 并新增 video-analyse worker

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment 仍 pin 在 `0.0.40`，该镜像不含 `video-analyse` 入口，也没有 `worker.dockerfile` 里新增的静态 ffmpeg。上一轮已把 `agent-worker-video-analyse` 清单写入仓库但暂用 `0.0.40`；现在源码已打好 `worker-0.0.41` 包并推送到 ECR，需要把清单切到真正包含 video-analyse 与 ffmpeg 的版本。

## Decision

- **七份主容器一起从 `agent-worker:0.0.40` 升到 `0.0.41`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
- **migration 不变，仍为 `0.0.6`**：0.0.41 没有 schema 变更，也没有新的 migration tag。
- **`agent-worker-video-analyse` 使用独立 S3 桶 `video-analyse-783037964060-us-east-1-an`**，命令为 `video-analyse`，消费 Temporal 的 `video_analyse` 队列；环境变量为 `TEMPORAL_SERVICE` / `S3_BUCKET` / `LOG_LEVEL` / `LOG_STREAM` / `AI_CLIENT` / `AI_BASE` / `AI_KEY` / `AI_MODEL`，不注入 `THINK_LEVEL` / `USE_FACILITIES`（该入口不读），没有迁移 init 容器，`terminationGracePeriodSeconds: 600` 覆盖长视频 local activity。
- 其它六个 Deployment 的参数不变；SA 仍为集群侧维护的 `agent-worker`，需要其 IAM 策略允许读写视频分析桶。

### 上游 0.0.41 的行为（`xxx.agent`）

`worker-0.0.40..worker-0.0.41` 含 5 个提交：`76851d2` 新增确定性视频分析模块（ffprobe/ffmpeg、OpenCV 特征、ASR、OCR 等）；`a5d99a3` 把视频分析拆成 Temporal workflow（`VideoAnalyseWorkflow` / 10 个 local activity）并新增 worker 入口；`6a7a0aa` 合并分支；`760f61b` / `9a9df15` 在 `worker.dockerfile` 中接入 ffmpeg（镜像内有 `/opt/ffmpeg/bin`，并在缺少系统 ffmpeg 时下载 static-ffmpeg）。新入口依赖该 ffmpeg 与模型缓存，运行时还会向 S3 桶写入 `video_analyse/`、`*.stages/*` 等产物。

## Alternatives considered

**只把 `agent-worker-video-analyse` 升到 0.0.41、其余六份保留 0.0.40**——七份清单是同一个镜像、七个进程共用同一份代码；版本拆开会让 `AgentWorkflow` 等共享代码出现两个版本，排障和回滚都更复杂。落选。

**顺手升级 migration 镜像**——0.0.41 没有新迁移，没有新的 migration tag，继续用 `0.0.6`。落选。

## Consequences

- 七份 Deployment 的镜像 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉，migration tag 仍是 `0.0.6`。
- 视频分析需要镜像内的 ffmpeg（0.0.41 起已包含）、可写的模型缓存目录与临时磁盘空间；首次 ASR/OCR 会下载模型。
- SA `agent-worker` 的 IAM 需要允许读写 `video-analyse-783037964060-us-east-1-an`；其它六个进程仍使用 `agent-backup-783037964060-us-east-1-an`。
- `video_analyse` 队列上的 workflow 由 `agent-worker-video-analyse` 消费，没有它时 workflow 只会排队。
- 未 apply：`faary` 非 `development` 单元，需由人执行 `./namespaces/faary/apply.sh` 并验证七个 Deployment rollout。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.40..worker-0.0.41`（`76851d2`、`a5d99a3`、`6a7a0aa`、`760f61b`、`9a9df15`）与 `worker.dockerfile` diff（`/opt/ffmpeg/bin` 加入 PATH、`COPY . .`）。
- `kubectl kustomize namespaces/faary` 渲染结果中七处 `faary/agent-worker:0.0.41` 与一处 `faary/agent-worker-migration:0.0.6`，`agent-worker-video-analyse` 的 `command` / `S3_BUCKET` / env 符合预期。

## Related

- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- [上次升级 0.0.40](2026-12-18-upgrade-faary-agent-worker-0.0.40.md)
