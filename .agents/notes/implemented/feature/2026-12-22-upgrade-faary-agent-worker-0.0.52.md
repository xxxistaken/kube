# Agent Note: 升级 faary/agent-worker 到 0.0.52（视频分析空闲释放原生内存、报告与 OCR 语言默认改为 en）

Status: implemented

## Problem

`faary` 的七份 `agent-worker` Deployment pin 在 `agent-worker:0.0.51`，migration 为 `0.0.6`。上游 `xxx.agent` 的 `worker-0.0.52` 相对 `worker-0.0.51` 有 4 个提交，需要处理三类问题：

- **视频分析 worker 空闲常驻内存过高**：`video-analyse` worker 的容器内存 limit 是 `1Gi`，但跑完任务空闲后仍常驻约 870MB RSS，远高于启动基线（本机导入 `worker.video_analyse` 约 180MB）。ASR（sherpa-onnx SenseVoice，229MB 模型）和 OCR（RapidOCR / ONNX Runtime）在每个 stage 结束后已经释放 Python 对象，但 glibc 把释放的原生缓冲区留在自己的 arena 里不还给操作系统；实测单独跑一次 `speech.transcribe()` 后 RSS 从 63MB 升到 343MB，`gc.collect()` 不回落，`malloc_trim(0)` 后降到 98MB。空闲内存不回落会让下一个并发任务更容易触发 OOM。
- **视频分析语言默认值不一致、OCR 语言靠进程环境变量传递**：`video_analyse__run` 工具与 Temporal workflow 的报告语言默认已是 `en`，但 CLI / `analyze_video` / `stages` / `i18n` / `activity_models` / `params` 的报告与 OCR 默认仍是 `zh`；`analyze_ocr_stage` 通过修改进程级 `os.environ["VIDEO_ANALYSE_OCR_LANG"]` 传语言，同一进程内并发任务会互相影响。
- **工具说明与指令文案**：`video_analyse__run` 的工具描述没有说明分析耗时数分钟；dispatcher / worker 指令与 `account-diagnosis` / `marketing-planning` 技能文案也需要同步 facilities 覆盖后的版本。

## Decision

1. **`faary` 七份主容器一起从 `faary/agent-worker:0.0.51` 升到 `0.0.52`**：`agent-worker-activities` / `agent-worker-dispatcher` / `agent-worker-guest` / `agent-worker-worker` / `agent-worker-crontab-dispatcher` / `agent-worker-video-analyse` / `agent-bridge`。同一镜像被七个进程共用，只改一部分会造成版本漂移。
2. **清单只换 tag**：没有新的 CLI 参数、环境变量、Secret 键、IAM 权限或资源配额变化。已有的 `VIDEO_ANALYSE_OCR_LANG` 环境变量仍作为 `ocr_lang` 未传时的回退，清单没有注入它；`video-analyse` 的 `requests` / `limits`（`256Mi` / `1Gi`）保持不变。
3. **migration 不变，仍为 `0.0.6`**：0.0.52 没有 schema 变更，最新 migration tag 仍是 `migration-0.0.6`。
4. **不自动 apply**：`faary` 不是 `development` 单元，由人确认后执行 `./namespaces/faary/apply.sh`。

### 上游 0.0.52 的行为（`xxx.agent`，`worker-0.0.51..worker-0.0.52`，4 个提交）

- **空闲释放 glibc 保留的原生内存**（`1e7e19b`）：新增 `harness/video_analyse/memory.py`，`release_memory()` 先 `gc.collect()` 再调用 glibc 的 `malloc_trim(0)`，库不可用时静默降级。13 个 video analyse activity（`acquire` / `fetch` / `restore` / `publish` / `probe` / `visual` / `audio` / `speech` / `ocr` / `classify` / `vlm_inputs` / `report` / `cleanup`）都加 `@track_activity` 维护正在运行的 activity 计数；最后一个 activity 结束后启动 10 秒 daemon timer，期间若有新 activity 开始就取消，等所有 activity 结束并静置 10 秒才执行释放。`overlay._OCR` 按语言永久缓存的 RapidOCR 引擎保留，避免每个任务重新加载模型。
- **报告与 OCR 语言默认统一为 `en`，OCR 语言显式传递**（`9306927`）：CLI `--lang` / `--ocr-lang`、`analyze_video`、`stages`、`i18n`、`activity_models`、`VideoAnalyseInitParam`、`video_analyse__run` 的 `ocr_lang` 默认值都改为 `en`（`lang` 在 workflow 侧本来就是 `en`）；`ocr_lang` 从工具参数经 init param、`ActivityVideoAnalyseOcr`、`stages.analyze_ocr_stage`、`packaging.analyze` / `ocr_pass`、`ocr_frames` 显式传到 `get_ocr(lang=...)`，删除了 stage 里写 `os.environ["VIDEO_ANALYSE_OCR_LANG"]` 的逻辑；`get_ocr` / `overlay.ocr_lang` 在未显式传 `lang` 时仍回退 `$VIDEO_ANALYSE_OCR_LANG`，兜底默认值改为 `en`。
- **工具描述补充耗时提示**（`002701f`）：`video_analyse__run` 的 description 说明分析很慢、可能耗时数分钟（长视频或开启更多步骤时更久），并明确工具只在分析结束后返回 `success` / `error` / `uuid` / `markdown`。
- **同步 facilities 覆盖文案**（`fbc1180`）：更新 `schedule/workflows/dispatcher_instructions.md`、`worker_instructions.md` 与 `skills/account-diagnosis-instructions.md`、`marketing-planning-instructions.md` 的正文；没有新增 `FacilitiesKey`，`facilities/site` 白名单无需改动，读取方是 worker 0.0.52。

### 发布注意

- **在途 workflow 无需 drain**：0.0.52 没有新增或删除 workflow 命令，所有队列的命令序列不变；`@track_activity` 只包裹 activity 执行，不改变 activity 类型、参数或结果。旧 history 中记录 `ocr_lang=None` 的在途 `VideoAnalyseWorkflow` 在新 worker 上走到 OCR 阶段时会按新的 `en` 默认执行（旧代码默认 `zh`），这是运行时行为变化而非重放错误；其报告语言仍由 history 中记录的 `lang` 决定。需要中文 OCR 的调用方应显式传 `ocr_lang="zh"`，或在部署侧设置 `VIDEO_ANALYSE_OCR_LANG=zh`。
- **指令与技能文案**：镜像内置正文在 worker 启动 / session 构建时读取，新会话或 continue-as-new 后的会话看到新文案；在途会话的历史与命令序列不受影响。
- **验证**：apply 后确认七份 Deployment 都以 `0.0.52` 启动，activities 的 init 迁移仍是 `0.0.6`；跑一次视频分析确认结束后 `video-analyse` Pod 常驻内存回落，且默认报告 / OCR 语言为 `en`、传 `ocr_lang="zh"` 时按中文识别。

## Alternatives considered

- **只升 `agent-worker-video-analyse`**：同一镜像被七个 Deployment 共用，且 cmd / instructions / skill 文案的变更分布在各进程中；按仓库约定七份一起升。落选。
- **调高 `video-analyse` 的内存 limit 代替释放内存**：本地复现表明 `malloc_trim(0)` 能把空闲 RSS 从 ~343MB 降到 ~98MB，问题根因是 glibc arena 不归还页面而非实际占用持续增长；只提高 limit 会浪费可调度内存，也不解决同一 Pod 内并发任务加载多份 SenseVoice 的瞬时峰值。落选。
- **在清单里设置 `VIDEO_ANALYSE_OCR_LANG=zh` 保留旧默认**：上游与本仓库都朝英文默认收敛（工具与 workflow 的报告语言默认本来就是 `en`），显式传参 / 环境变量仍可覆盖；把旧默认写死进清单会掩盖调用方需要显式声明语言的语义。落选。

## Consequences

- `video-analyse` worker 空闲后 RSS 回落到接近启动基线 + OCR 缓存，降低下一个并发任务触发 OOM 的风险；并发执行多个视频时同时加载多份 SenseVoice 的瞬时峰值仍受 worker 默认 100 个 activity 并发槽位影响，本变更不调整该上限。
- 视频分析报告与 OCR 的默认语言变为 `en`；需要中文报告 / 中文 OCR 的调用方必须显式传 `lang` / `ocr_lang` 或设置 `VIDEO_ANALYSE_OCR_LANG`。
- 七份 `agent-worker` Deployment 的 tag 需一起维护；`imagePullPolicy: IfNotPresent`，换 tag 才会重拉；migration tag 仍是 `0.0.6`。

## Verification

- 源码侧核对：`git log --oneline worker-0.0.51..worker-0.0.52` 为 `002701f`、`fbc1180`、`1e7e19b`、`9306927` 四个提交；diff 涉及 video_analyse 的 memory / language / activity / stage / workflow 模型，以及四份指令 / 技能 markdown 与上游 notes；`migrations/` 无改动，最新 migration tag 仍为 `migration-0.0.6`。
- 清单侧核对：七份 Deployment 的 `faary/agent-worker` 均为 `0.0.52`，`agent-worker-migration` 仍 `0.0.6`；环境变量、Secret、探针、资源未改。
- 只读校验：`kubectl kustomize namespaces/faary` 渲染通过；`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- [agent-worker 0.0.51（上一版本，视频分析 activity 结果按模型校验、child workflow id 带 uid）](2026-12-21-upgrade-faary-agent-worker-0.0.51.md)
- [agent-worker 0.0.50（存储桶参数拆分与视频分析工具）](2026-12-21-upgrade-faary-agent-worker-0.0.50.md)
- [agent-worker 业务 Deployment](2026-11-30-add-faary-agent-worker-deployments.md)
- 上游源码仓库 `xxx.agent` 的 `worker-0.0.52` tag（`9306927`）与 note `2026-12-22-video-analyse-native-memory-retention`
- 镜像 tag 记录：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
