# Agent Note: 升级 faary/agent-worker 到 0.0.49（视频分析下载统一用 yt-dlp）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.48`，migration 为 `0.0.6`。上游 `xxx.agent` 的 `worker-0.0.49` 相对 `worker-0.0.48` 只有 2 个提交，其中唯一运行时改动是 `ce7d86c`：0.0.48 采用「yt-dlp 解析分享链接选出直接媒体地址 + curl-cffi 浏览器指纹下载」的双路径，需要手工挑选完整音视频格式、合并请求头，且 `fetch` 同时被 OCR/ASR 模型下载共用，形成两套下载实现；0.0.49 改为统一走 yt-dlp 下载。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.48` 升到 `0.0.49`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **migration 不变，仍为 `0.0.6`**：0.0.49 没有 schema 变更，也没有新的 migration tag。
3. **不新增环境变量 / Secret / IAM**：依赖 `yt-dlp` 已在 0.0.48 引入；`curl-cffi` 虽不再被直接 import，仍保留在 `pyproject.toml` 直接依赖中，无需清单改动。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.49 的行为（`xxx.agent`，`worker-0.0.48..worker-0.0.49` 指向 `ce7d86c`）

- **`fetch` 统一用 yt-dlp 下载**（`ce7d86c`）：`rea_video/util.py` 的 `fetch(url, dest, timeout=60)` 不再有 `extract_media` / `headers` 参数，删除 `_extract_media` / `_pick_media_address` / `ExtractedMedia` 与 curl-cffi 直连代码；分享链接、普通直链以及 OCR/ASR 模型文件都走 `YoutubeDL.download()`。`timeout`（整数秒）传给 yt-dlp 的 `socket_timeout`（单次 socket 读超时）。其它参数：`quiet` / `no_warnings` / `noprogress` / `noplaylist` / `playlist_items="1"`、`cachedir` 指向系统临时目录、`outtmpl` 指向目标同目录临时文件（路径中的 `%` 转义）。格式排序 `res:720` / `vcodec:h264` / `acodec:m4a`，默认允许 yt-dlp 用镜像内 ffmpeg 合并音视频；仍写同目录 `.part` 临时文件成功后 `replace`，失败清理，不把残缺文件留给 activity 重试。
- **`VideoAnalyseActivities.acquire` 的 `url` 分支改为 `fetch(source.url, video_path)`**（不再传 `extract_media=True`）；activity 输入与 workflow 调度不变。

### 发布注意

- 无 workflow 命令序列变化（`video_analyse` 队列的 `acquire` activity 输入与返回值不变），在途 workflow 无需 drain；仅 `fetch` 的内部下载实现改变。
- 下载统一经 yt-dlp generic extractor，普通直链与模型文件会多一次探测请求；合并音视频依赖镜像内 ffmpeg（0.0.42 起已打包在 `/opt/.venv/bin`）。
- 未 apply：需由人执行 apply 并验证七个 Deployment rollout，重点确认一次 `url` 源视频分析（含分享链接）与一次 OCR/ASR 模型下载正常。

## Alternatives considered

- **保留「yt-dlp 解析 + curl-cffi 下载直链」的双路径**：需要手工选完整音视频格式、合并 `http_headers`、处理不依赖 ffmpeg 的格式限制，维护成本高，模型下载仍走另一条路径。上游已选统一路径，落选。
- **只升 worker 的 video-analyse Deployment**：同一镜像被七个 Deployment 共用，只改一个会造成版本漂移；本次改动虽只影响视频分析下载，按仓库约定七份一起升。落选。
- **顺手移除 `curl-cffi` 依赖**：上游 0.0.49 仍保留在 `pyproject.toml` 直接依赖中（可能用于 yt-dlp impersonation），本仓库不改应用代码。落选。

## Consequences

- 视频分析 `url` 源（含 TikTok/YouTube 分享链接）与 OCR/ASR 模型下载统一走 yt-dlp，行为一致；下载进度关闭，stdout 不再混入 yt-dlp 输出；`cachedir` 指向系统临时目录，不依赖可写的 HOME。
- 普通直链与模型文件多一次 generic extractor 探测；依赖 yt-dlp 的 extractor 跟进平台变化，后续需定期升级 `yt-dlp`。
- 七份 `agent-worker` Deployment 的 tag 仍需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。
- 上游只做本地 fixture 与本地 HTTP 服务验证（超时、404、直链下载、含 `%` 路径、stdout 无输出、失败无残留），未用真实 TikTok/YouTube 链接在线验证。

## Verification

- 源码侧核对 `git log --oneline worker-0.0.48..worker-0.0.49` 为 2 个提交（`ce7d86c` 功能改动 + `2b53a6b` 文档清理），`worker-0.0.49` 指向 `ce7d86c`；`git diff --stat` 仅 `rea_video/util.py` 与 `schedule/activities.py` 两处运行时改动。
- 清单侧核对 `grep -rn 'agent-worker:0.0.49' namespaces/faary` 为七处、`agent-worker-migration:0.0.6` 为一处。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.48（上一版本，account-launch 技能与分享链接下载）](2026-12-21-upgrade-faary-agent-worker-0.0.48-and-site-0.0.15.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.49` tag（`ce7d86c`）
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
