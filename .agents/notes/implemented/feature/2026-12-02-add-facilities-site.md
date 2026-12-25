# Agent Note: 新增 facilities 内部运维站点 site

Status: implemented

## Problem

`facilities` 里的 Valkey 目前承载 `faary` 的 `agent-worker-dispatcher` 的 system prompt（键 `override:dispatcher-instructions`），后续还可能放更多可调整的配置。改这些值只能手工 `kubectl exec` 进 Pod 跑 `redis-cli`，或者端口转发后本地连：容易写错键、看不到当前值、也没法交给不熟悉 kubectl 的内部开发人员。

需要一个只在内部使用的小站点：浏览器里列出可编辑的键、预览当前值、编辑并保存。站点是 vinext（Vite 上的 Next.js RSC）应用，已构建为镜像 `783037964060.dkr.ecr.us-east-1.amazonaws.com/facilities/site`（tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)）；镜像入口是 distroless node 的 `server.js`，以 nonroot 运行，监听非特权端口 3000（`PORT=3000`）。本次只把这个站点部署进 `facilities`，并让 `cloudflare` 命名空间里的 cloudflared 能访问它。站点后续会增加监控、发布、日志等模块，所以资源按“一个站点 + 可扩展模块”来组织，而不是为单个 Redis 编辑器单独造一个工作负载。

## Decision

在 `namespaces/facilities/` 增加三个对象，并接入现有 Kustomization：

- `site-deployment.yaml`：单副本 Deployment `site`，镜像 `783037964060.dkr.ecr.us-east-1.amazonaws.com/facilities/site`（tag 见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)），`imagePullPolicy: IfNotPresent`。
  - 容器端口 `http` = `3000`：镜像默认 `PORT=3000`，清单里再显式写一次 `PORT=3000`，让 Service 的 `targetPort` 有明确契约。
  - 唯一的环境变量是 `REDIS_URL=redis://valkey:6379`（用户给定）。站点与 Valkey 同命名空间，用短名即可；facilities 的 Valkey 无密码，所以 URL 里没有认证段。地址只在这一处，改地址不影响其它对象。
  - `requests` `cpu: 100m` / `memory: 128Mi`，`limits` `memory: 512Mi`（CPU 不设 limit，与其它单元一致）。Node SSR 的常驻内存比 Go 服务高，256Mi 容易在 SSR 峰值时 OOMKill，故放宽到 512Mi。
  - 探针都用 `tcpSocket: http`：vinext 的 standalone server 没有专门的健康端点，TCP 探针只确认端口已监听，避免每 10 秒触发一次首页 SSR 渲染与日志噪声；`initialDelaySeconds` 分别 3 / 10 秒。
  - `automountServiceAccountToken: false`：站点不访问 Kubernetes API。
  - 安全上下文：Pod 级 `runAsNonRoot: true` + `seccompProfile: RuntimeDefault`，容器级 `allowPrivilegeEscalation: false` + `capabilities.drop: [ALL]`。镜像本身以 nonroot 运行，3000 是非特权端口，所以不需要 `NET_BIND_SERVICE`；`runAsNonRoot: true` 同时是护栏——镜像若被换回 root 构建，Pod 会直接起不来而不是悄悄以 root 运行。`readOnlyRootFilesystem` 暂不设：还没确认 vinext 运行期是否写缓存。
- `site-service.yaml`：ClusterIP Service `site:3000`（`targetPort: http`，与容器端口同号，没有端口映射），集群内地址 `site.facilities.svc.cluster.local:3000`。
- `site-networkpolicy.yaml`：`site-allow-cloudflared` 选中 `app.kubernetes.io/name: site` 的 Pod，只放行 `cloudflare` 命名空间到 TCP 3000 的入站。NetworkPolicy 的 `ports` 匹配转发到 Pod 之后的目标端口，Service 与容器同号（都是 3000），所以这里写 3000。NetworkPolicy 是“选中即隔离”，选中后除 cloudflare 外的入站都被拒绝；站点不需要同命名空间或其它单元直接访问。kubelet 探针与 `kubectl port-forward` 属于节点发起的流量，按语义始终允许。标签用 Kubernetes 1.21+ 自动打的 `kubernetes.io/metadata.name: cloudflare`。
- `kustomization.yaml` 按既有风格显式列出三个新文件；`apply.sh` 的 `prune_allowlist` 补 `networking.k8s.io/v1/NetworkPolicy`，让 `--list-prune` 能报告被删除的策略。

**0.0.6 的应用侧变化**：可编辑键白名单从只有 `override:dispatcher-instructions` 扩到 18 个——dispatcher system prompt、8 组 skill 各自的 description / instructions 覆盖，以及 `config:developer-list`。登记了 zod schema 的键（当前是 `config:developer-list`，要求 JSON 整数数组）在保存前与写入前各校验一次，未登记 schema 的键仍按任意文本放行。这是 `facilities-site` 应用仓库的行为，本仓库只换 tag。

**0.0.7 的应用侧变化**：白名单新增 `override:guest-instructions`（游客对话 system prompt），总数到 19 个。该键未登记 zod schema，按任意文本放行。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变。

**0.0.8 的应用侧变化**：白名单新增 `override:dispatcher-think` 与 `override:guest-think`（dispatcher / 游客对话的思考深度），总数到 21 个。两键都登记了 zod schema：内容先按 JSON 解析，再校验为 `off` / `low` / `medium` / `high` / `max` 之一，所以保存时必须是 JSON 字符串（例如 `"high"`；不带引号的 `high` 会在 JSON 解析阶段失败）。同样只换 tag，清单不变。读取方是 `faary` 的 `agent-worker`（0.0.11 起，dispatcher / guest 在 `USE_FACILITIES=true` 时读取；0.0.12 起按 JSON 字符串解析，与本站点要求一致；0.0.13 修复 activity async 后动态覆盖才真正生效，0.0.11 会回退 worker 默认值），见 [think level note](2026-12-04-add-faary-agent-worker-think-level.md)。

**0.0.9 的应用侧变化**：白名单新增 `post-writing`（帖子创作）技能的一对覆盖键 `override:skill-post-writing-description` / `override:skill-post-writing-instructions`，总数到 23 个、技能从 8 组到 9 组；`description` 用 `short-chunk`、`instructions` 用 `article`。两键都未登记 zod schema，按任意文本放行。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变。读取方是 `faary` 的 `agent-worker` 里的 `post-writing` 内置技能（应用仓库 note `2026-12-08-post-writing-skill.md`，不在本仓库）；本仓库的 worker 0.0.20 起已包含该技能（见 [0.0.20 note](2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)），这两个键从本次升级起可被读取。

**0.0.10 的应用侧变化**：白名单新增 dispatcher 派发的 worker 子任务 agent 的两个覆盖键 `override:worker-instructions`（system prompt，`size_type: article`、未登记 zod schema，按任意文本放行）与 `override:worker-think`（思考深度，`size_type: one-line`、复用 `thinkLevel` schema，须保存为 JSON 字符串），总数到 25 个；两项放在 guest 键之后、技能键之前，列表顺序只影响界面展示。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变。读取方是 `xxx.agent` 新增的 `WorkerWorkflow`（应用仓库 note `2026-12-08-worker-sub-task-agent.md`，不在本仓库）：它用自己的 `FacilitiesInstructionProvider`（`built_in` 为 `worker_instructions.md`）与 `THINK_FACILITIES_KEY`，不再复用 dispatcher 的键。本仓库的 worker 0.0.20 起已包含 `WorkerWorkflow`（见 [0.0.20 note](2026-12-08-upgrade-faary-agent-worker-0.0.20-and-worker-subtask.md)），这两个键从本次升级起可被读取。

**0.0.11 的应用侧变化**：白名单新增 `tiktok-live-shopping`（美区 TikTok Shop 直播带货）技能的一对覆盖键 `override:skill-tiktok-live-shopping-description` / `override:skill-tiktok-live-shopping-instructions`，总数 25 → 27 个、技能从 9 组到 10 组；`description` 用 `short-chunk`、`instructions` 用 `article`，两键都未登记 zod schema，按任意文本放行；两项排在 `post-writing` 技能键之后，列表顺序只影响界面展示。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变。读取方是 `faary` 的 `agent-worker` 0.0.23 新增的同名内置技能（应用仓库 note `2026-12-11-tiktok-live-shopping-skill.md`，不在本仓库）：dispatcher 与 worker 的 skills provider 里各有一份，`USE_FACILITIES=true` 时这两个键生效；guest 没有 skills provider，不受影响。两个镜像同批交付，站点先应用也不会出错（worker 升级前只是没人读这两个键）。

**0.0.12 的应用侧变化**：白名单新增 `override:crontab-instructions`（定时任务相关的 instructions 覆盖），总数 27 → 28；`size_type` 为 `article`、未登记 zod schema，按任意文本放行，追加在 `override:skill-tiktok-live-shopping-instructions` 之后。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；同 tag 另含 `1f213e0` 与 `9364ce3` 两个只改文档 / `.agents` 技能资料的提交，无运行时变化。读取方是 `xxx.agent` 的 `CrontabContext`（`FacilitiesKey.crontab_instruction_override`，worker 0.0.25 起已有该键，见 [0.0.25 note](2026-12-14-upgrade-faary-agent-worker-0.0.25-and-crontab-dispatcher.md)），`USE_FACILITIES=true` 时逐轮读取；站点升级前只能用 `redis-cli` 改它。

**0.0.13 的应用侧变化**：首页功能模块区新增一张「Grafana 监控」卡片，在新标签页打开 `https://eks-board.faary.ai`（原生 `<a>`，带 `target="_blank"` 与 `rel="noopener noreferrer"`），与 Redis 配置卡片并列；首页仍是纯静态页面，不依赖登录态或后端数据，可编辑键白名单（28 个）与校验逻辑不变。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；同 tag 另含更新两份 note 与 `PROJECT_STRUCTURE.md` 的文档提交，无其他运行时变更。该链接硬编码在应用首页；目标域名 `eks-board.faary.ai` 的 Cloudflare 路由不在本仓库，EKS 上的监控栈也尚未安装（见 [kube-prometheus-stack note](2026-12-15-add-facilities-kube-prometheus-stack.md)），卡片是否可达取决于后续的人工配置与安装。

**0.0.14 的应用侧变化**：白名单新增 `override:memory-card-instructions`（MemoryCard 指令覆盖），总数 28 → 29；`size_type` 为 `article`、未登记 zod schema，按任意文本放行，追加在 `override:crontab-instructions` 之后。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；同 tag 另含一份上游 note 文档提交，无其他运行时变化。读取方是 `xxx.agent` 的 `MemoryCardContext`（`FacilitiesKey.memory_card_instruction_override`，worker 0.0.34 起，dispatcher / worker 在 `USE_FACILITIES=true` 时每轮读取，见 [0.0.34 note](2026-12-15-upgrade-faary-agent-worker-0.0.34-and-site-0.0.14.md)）；站点升级前只能用 `redis-cli` 改它。

**0.0.15 的应用侧变化**：白名单按 `xxx.agent` 的 `FacilitiesKey` 补齐缺失的 `override:skill-account-launch-description`（`short-chunk`）与 `override:skill-account-launch-instructions`（`article`），总数 29 → 31、技能从 10 组到 11 组；两键都未登记 zod schema，按任意文本放行，位置在 onboarding 技能键之后、account-diagnosis 之前。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；同 tag 另含上游 note 文档提交，无其他运行时变化。读取方是 `faary` 的 `agent-worker` 0.0.48 新增的同名内置技能（见 [0.0.48 note](2026-12-21-upgrade-faary-agent-worker-0.0.48-and-site-0.0.15.md)）；站点先应用也不会出错（worker 升级前只是没人读这两个键）。

**0.0.16 的应用侧变化**：白名单按 `xxx.agent` 的 `FacilitiesKey` 补齐 `override:skill-video-analysis-description`（`short-chunk`）与 `override:skill-video-analysis-instructions`（`article`），总数 31 → 33、技能从 11 组到 12 组；两键都未登记 zod schema，按任意文本放行，位置在 `creator-analysis` 技能键之后。同样只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；读取方是 `faary` 的 `agent-worker` 0.0.61 新增的同名内置技能（见 [0.0.61 note](2026-12-23-upgrade-faary-agent-worker-0.0.61-and-site-0.0.16.md)）；站点先应用也不会出错（worker 升级前只是没人读这两个键）。

**0.0.17 的应用侧变化**：白名单移除随 `xxx.agent` worker 0.0.63 退役的 `content-performance-review` 技能的一对覆盖键（`override:skill-content-performance-review-description` / `-instructions`），总数 33 → 31、技能从 12 组回到 11 组；其余键、格式校验与 UI 不变。本次只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；与 worker 0.0.63 同轮发布（见 [0.0.63 note](2026-12-24-upgrade-faary-agent-worker-0.0.63-and-site-0.0.17.md)）。白名单移除不会删除 Valkey 里已存在的旧键，但 worker 0.0.63 已不再读取它们。

**0.0.18 的应用侧变化**：白名单新增 `override:shoppable-video-instructions`（TikTok Shop 带货视频 instructions 覆盖，`size_type: article`、未登记 zod schema，按任意文本放行），总数 31 → 32 个键、技能仍 11 组；同 tag 另含 `docker_build.sh` 省略 version 时自动 patch+1 的构建脚本变更（运行时不变）。本次只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；与 worker 0.0.64 同轮发布（见 [0.0.64 note](2026-12-24-upgrade-faary-agent-worker-0.0.64-and-site-0.0.18.md)）。读取方是 worker 0.0.64 的 `ShoppableVideoContext`，站点升级前只能用 `redis-cli` 改它，站点先应用也不会出错。

**0.0.19 的应用侧变化**：白名单新增 `override:skill-tiktok-shop-affiliate-video-description`（`short-chunk`）与 `override:skill-tiktok-shop-affiliate-video-instructions`（`article`），总数 32 → 34、技能从 11 组到 12 组；两键都未登记 zod schema，按任意文本放行，位置排在 `tiktok-live-shopping` 技能键之后。本次只换 tag，清单（镜像、环境变量、探针、资源、安全上下文）不变；与 worker 0.0.65 同轮发布（见 [0.0.65 note](2026-12-25-upgrade-faary-agent-worker-0.0.65-and-site-0.0.19.md)）。读取方是 worker 0.0.65 新增的同名内置技能 `tiktok-shop-affiliate-video`；站点先应用也不会出错（worker 升级前只是没人读这两个键）。

**Service 与容器同号**：镜像监听 3000，Service 也用 3000，不做 `80 → 3000` 的端口映射。Cloudflare 侧的 Public Hostname 按这个端口配置即可；同号少一层映射，NetworkPolicy 的端口也更直观。

**入口**：集群侧只负责让 cloudflared 能访问 `site:3000`。Cloudflare 侧（Zero Trust → Networks → Tunnels → 同一个 tunnel 的 Public Hostname）需要人手工加一条 `HTTP http://site.facilities.svc.cluster.local:3000` 并配置 Cloudflare Access；tunnel 是 remotely-managed 的，路由不在本仓库。站点自身没有登录，又能改写 Valkey，因此在 Access 配好之前不要把它接到公网 hostname 上。

**应用边界**：`facilities` 不是 `development` 单元，按[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)只由人确认后执行；本变更只交付配置与只读校验，没有在集群创建或修改任何对象。

## Alternatives considered

- **保留 Service `80` → `targetPort: 3000`**——对外仍是 80，Cloudflare 侧入口更“常规”；但镜像监听 3000，Cloudflare 路由还没配置、没有兼容包袱，同号少一层映射，NetworkPolicy 也不用解释“Service 80 / Pod 3000”的差异；落选。
- **用 pod sysctl `net.ipv4.ip_unprivileged_port_start=0` 以 nonroot 绑 80**——能保留 80，但多引入一个 kubelet 允许的 sysctl 与运行用户约束；镜像本身以 nonroot 监听 3000，没有理由再绕；落选。
- **放进 `faary` 命名空间**——省一份 Service/NetworkPolicy 配置，但站点是调试工具，与业务负载共享回收边界；`faary` 的 `services-networkpolicy.yaml` 还要为它改 podSelector，误伤面更大；落选。
- **用 Ingress / LoadBalancer / NodePort 暴露**——集群没有 Ingress Controller，入口约定是 Cloudflare Tunnel + Access；LoadBalancer 会开公网入口并绕过 Access；落选。
- **同时放行 `facilities` 命名空间到 3000**——站点不需要被同单元访问，Valkey 也不会反向调站点；只放行 cloudflare 才能让“选中即隔离”真正收紧到唯一入口；落选。
- **2 副本 + PodDisruptionBudget**——这是内部工具，停机可接受；单副本省资源，也避免多副本时编辑界面的并发问题被放大；落选。
- **在应用里加登录**——应用当前没有 auth；入口由 Cloudflare Access 统一挡住更省事，且与 Temporal UI 的既有模式一致；应用内 auth 需要另立决策；落选。
- **用 HTTP `GET /` 做探针**——能同时验证 SSR 链路，但每 10 秒触发一次渲染、放大日志；站点无健康端点，TCP 探针已能覆盖“进程起来并监听”这一层；落选（后续应用加了 `/healthz` 可再改）。
- **给 Deployment 加 initContainer 等 Valkey 就绪**——站点启动不依赖 Valkey（编辑器请求时才连），等下去只会拖慢启动；落选。

## Consequences

- `facilities` 从 1 个 Deployment + 1 个 Service 变成 2 个 Deployment + 2 个 Service + 1 个 NetworkPolicy；新增资源占用为 100m CPU request、128Mi 内存 request / 512Mi limit。
- 站点与 Valkey 同命名空间，`REDIS_URL` 用短名 `valkey:6379`；若未来 Valkey 改名或迁出，只需改这一处。
- 站点能改写白名单里的 34 个键（dispatcher prompt / think、guest prompt / think、worker prompt / think、crontab instructions、memory card instructions、shoppable video instructions、12 组 skill 覆盖、developer list），Valkey 的持久化由 StatefulSet 的 AOF + PVC 负责（2026-12-10 起，见 [stateful note](2026-12-10-add-facilities-stateful-valkey.md)）：Pod 重建后站点编辑的键仍在；删除 StatefulSet 不删 PVC。
- 2026-12-07 起 `faary` 的 worker 0.0.17 让 content override 键（dispatcher / guest 指令、10 组 skill 覆盖）对**所有**会话生效、不再要求 `config:developer-list`（见 [global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)）：在站点上保存这些键等于改线上 prompt，影响包括匿名游客在内的全部会话；`config:developer-list` 现在只决定是否追加 Temporal run 链接。
- 以 nonroot 运行并丢掉全部 capabilities，没有特权端口，攻击面更小；代价是镜像必须保持非 root 构建，`runAsNonRoot: true` 会把这变成启动期的硬失败。
- 安全边界是两层：集群内靠 NetworkPolicy（且需要 VPC CNI 开启 network policy 才生效，未开启时任何 Pod 都能访问 3000），集群外靠 Cloudflare Access。站点自己不做认证，也不记审计；能访问 Access 的人就能改 Valkey。
- `--list-prune` 现在会报告 `NetworkPolicy` 类型；集群里被删除的 `site-allow-cloudflared` 会出现在候选里（仍只列出、不删除）。
- 镜像首个入库 tag 为 `0.0.4`；2026-12-03 升到 `0.0.6`（白名单扩到 18 个键、新增格式校验），2026-12-04 升到 `0.0.7`（新增游客对话 system prompt，白名单 19 个键）、同日再升到 `0.0.8`（新增 dispatcher / guest think level，白名单 21 个键）、2026-12-08 升到 `0.0.9`（新增 `post-writing` 技能覆盖，白名单 23 个键、9 组技能）、同日再升到 `0.0.10`（新增 worker 子任务 agent 的指令 / think 覆盖，白名单 25 个键）、2026-12-11 升到 `0.0.11`（新增 `tiktok-live-shopping` 技能覆盖，白名单 27 个键、10 组技能）、2026-12-14 升到 `0.0.12`（新增 `override:crontab-instructions`，白名单 28 个键）、2026-12-15 升到 `0.0.13`（首页新增指向 `https://eks-board.faary.ai` 的 Grafana 监控入口卡片，白名单与校验逻辑不变）、同日再升到 `0.0.14`（新增 `override:memory-card-instructions`，白名单 29 个键）、2026-12-21 升到 `0.0.15`（补齐 `account-launch` 技能的一对覆盖键，白名单 31 个键、11 组技能）、2026-12-23 升到 `0.0.16`（补齐 `video-analysis` 技能的一对覆盖键，白名单 33 个键、12 组技能）、2026-12-24 升到 `0.0.17`（移除 `content-performance-review` 技能的一对覆盖键，白名单 31 个键、11 组技能）、同日再升到 `0.0.18`（新增 `override:shoppable-video-instructions` 带货视频 instructions 覆盖，白名单 32 个键、11 组技能）、2026-12-25 升到 `0.0.19`（补齐 `tiktok-shop-affiliate-video` 技能的一对覆盖键，白名单 34 个键、12 组技能），tag 变化见 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)。`imagePullPolicy: IfNotPresent` 下换 tag 才会重拉；以后升级按该文件的约定发新 tag，复用旧 tag 时要 `kubectl -n facilities rollout restart deploy/site`。
- 后续模块（监控、发布、日志）应扩展现有 `site` Deployment/Service，而不是再建一个同名站点；新模块若需要新的后端地址，继续加环境变量。

## Verification

2026-12-02 在 orbstack 集群（kubectl v1.32.3，内置 kustomize v5.5.0）做只读校验：

- `kubectl kustomize namespaces/facilities` 渲染出 6 个对象（Namespace、2 个 Service、2 个 Deployment、1 个 NetworkPolicy）；新增对象都带 `managed-by: facilities`，`site` 的容器端口、`PORT` 与 NetworkPolicy 端口都是 3000，`runAsNonRoot: true` / `drop: [ALL]` 已进入渲染结果；
- `kubectl apply --dry-run=client -k namespaces/facilities -n facilities` 通过：`service/site`、`deployment.apps/site`、`networkpolicy.networking.k8s.io/site-allow-cloudflared` 均 created (dry run)；
- `kubectl apply -k namespaces/facilities -n facilities --dry-run=server` 通过：同样三个对象 created (server dry run)，现有 `valkey` 对象 unchanged；
- 未创建或修改任何集群对象；`apply.sh` 只跑过只读的 `--list-prune` 与 `--dry-run`，没有执行真实 apply。

镜像内部是否真的以 nonroot 运行无法在本仓库验证；`runAsNonRoot: true` 会在镜像仍为 root 时让 Pod 直接失败，属于快速失败的护栏。

2026-12-03 仅把 tag 从 `0.0.4` 换到 `0.0.6` 后重跑只读校验：`kubectl kustomize namespaces/facilities` 渲染出的 `site` 镜像为 `0.0.6`，`kubectl apply --dry-run=client/server` 通过；未创建或修改任何集群对象。

2026-12-04 把 tag 从 `0.0.6` 换到 `0.0.7` 后重跑只读校验：`kubectl kustomize namespaces/facilities` 渲染出的 `site` 镜像为 `0.0.7`，`kubectl apply --dry-run=client/server` 通过（server dry-run 在 orbstack context 下，`site` 对象尚未部署所以显示 created；未创建或修改任何集群对象）。

2026-12-04 同日把 tag 从 `0.0.7` 换到 `0.0.8` 后重跑只读校验：`kubectl kustomize namespaces/facilities` 渲染出的 `site` 镜像为 `0.0.8`，`kubectl apply --dry-run=client/server` 通过（server dry-run 在 orbstack context 下，`site` 对象仍未部署所以显示 created；未创建或修改任何集群对象）。

2026-12-08 把 tag 从 `0.0.8` 换到 `0.0.9` 后重跑只读校验：`kubectl kustomize namespaces/facilities` 渲染出的 `site` 镜像为 `0.0.9`，`kubectl apply --dry-run=client/server` 通过（server dry-run 在 orbstack context 下，`deployment.apps/site` 显示 configured、其余对象 unchanged）；`kubectl diff -k namespaces/facilities -n facilities` 只显示 `site` 的镜像 tag 从 `0.0.8` 变为 `0.0.9`（另有 `last-applied-configuration` 注解与 `generation` 的联动差异）。未创建或修改任何集群对象，也没有执行真实 apply。

2026-12-08 再把 tag 从 `0.0.9` 换到 `0.0.10`（集群里实际仍是 `0.0.8`，`0.0.9` 未被 apply）后重跑只读校验：`kubectl kustomize namespaces/facilities` 渲染出 9 个对象，`site` 镜像为 `0.0.10`；`kubectl apply --dry-run=client -k namespaces/facilities -n facilities` 与 `./namespaces/facilities/apply.sh --dry-run`（server dry-run）通过，`deployment.apps/site` 显示 configured、其余对象 unchanged；`kubectl diff -k namespaces/facilities -n facilities` 只有 `site` 的镜像从 `0.0.8` 变为 `0.0.10`（另有 `generation` 1 → 2 的联动差异）。未创建或修改任何集群对象，也没有执行真实 apply。

2026-12-11 把 tag 从 `0.0.10` 换到 `0.0.11` 后做只读校验：`kubectl kustomize namespaces/faary` 与 `kubectl kustomize namespaces/facilities` 渲染通过，`facilities` 渲染出的三个镜像里 `site` 为 `facilities/site:0.0.11`；`kubectl apply --dry-run=client` / `--validate=false` 与 `kubectl apply --dry-run=server`、`kubectl diff -k` 都没跑成——本机 orbstack 集群（`k8s.orb.local:26443`）不可达，discovery 阶段超时后报 `unable to recognize "namespaces/faary": Get "https://k8s.orb.local:26443/api?timeout=32s": EOF`，与上一版相同。未创建或修改任何集群对象，也没有执行真实 apply。

2026-12-15 把 tag 从 `0.0.12` 换到 `0.0.13` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.13`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

2026-12-15 再把 tag 从 `0.0.13` 换到 `0.0.14` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.14`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

2026-12-21 把 tag 从 `0.0.14` 换到 `0.0.15` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.15`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

2026-12-23 把 tag 从 `0.0.15` 换到 `0.0.16` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.16`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

2026-12-24 把 tag 从 `0.0.16` 换到 `0.0.17` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.17`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

2026-12-24 再把 tag 从 `0.0.17` 换到 `0.0.18` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.18`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

2026-12-25 把 tag 从 `0.0.18` 换到 `0.0.19` 后做只读校验：`kubectl kustomize namespaces/facilities` 渲染通过且 `site` 镜像为 `facilities/site:0.0.19`，`git diff --check` 通过；未对集群执行 apply 或 diff，也没有创建或修改任何集群对象。

## Related

- 镜像 tag：[`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md)
- 单元说明：[`README.md`](../../../../README.md) 的「`facilities` 单元」与「`cloudflare` 单元」两节
- Valkey 的引入决策：[valkey note](2026-12-01-add-facilities-valkey.md)
- 应用边界：[非 development 不自动 apply](../process/2026-11-29-no-auto-apply-non-development.md)
- Cloudflare Tunnel 的既有决策：[tunnel note](2026-11-29-add-cloudflare-tunnel.md)
- think level 键的读取方：[think level note](2026-12-04-add-faary-agent-worker-think-level.md)
- 同批的 `tiktok-live-shopping` 技能与 worker 0.0.23：[0.0.23 note](2026-12-11-upgrade-faary-agent-worker-0.0.23-and-site-0.0.11.md)
- content override 键对所有会话生效：[global override note](../architecture/2026-12-07-faary-facilities-content-override-global.md)
- NetworkPolicy 已全部移除（2026-12-08）：[remove NetworkPolicy note](../simplification/2026-12-08-remove-networkpolicies.md)。
- 同批 worker 0.0.31 与 site 0.0.12 升级：[0.0.31 note](2026-12-14-upgrade-faary-agent-worker-0.0.31-and-site-0.0.12.md)。
 - site 0.0.13 首页 Grafana 入口指向的监控栈：[kube-prometheus-stack note](2026-12-15-add-facilities-kube-prometheus-stack.md)。
- 同批 worker 0.0.34 与 site 0.0.14 升级（MemoryCard 指令覆盖）：[0.0.34 note](2026-12-15-upgrade-faary-agent-worker-0.0.34-and-site-0.0.14.md)。
- 同批 worker 0.0.48 与 site 0.0.15 升级（account-launch 技能覆盖）：[0.0.48 note](2026-12-21-upgrade-faary-agent-worker-0.0.48-and-site-0.0.15.md)。
- 同批 worker 0.0.61 与 site 0.0.16 升级（video-analysis 技能覆盖）：[0.0.61 note](2026-12-23-upgrade-faary-agent-worker-0.0.61-and-site-0.0.16.md)。
- 同批 worker 0.0.63 与 site 0.0.17 升级（移除 content-performance-review 技能覆盖）：[0.0.63 note](2026-12-24-upgrade-faary-agent-worker-0.0.63-and-site-0.0.17.md)。
- 同批 worker 0.0.64 与 site 0.0.18 升级（新增 shoppable-video instructions 覆盖）：[0.0.64 note](2026-12-24-upgrade-faary-agent-worker-0.0.64-and-site-0.0.18.md)。
- 同批 worker 0.0.65 与 site 0.0.19 升级（新增 tiktok-shop-affiliate-video 技能覆盖）：[0.0.65 note](2026-12-25-upgrade-faary-agent-worker-0.0.65-and-site-0.0.19.md)。
