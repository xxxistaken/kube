# Agent Note: faary 的 gRPC 认证 token、account 的 CODE_HASH_KEY 与 0.0.2 镜像

Status: implemented

## Problem

`account` / `message` / `tools` 三个服务在 `APP_ENV=production` 下会在启动时校验必填环境变量 `GRPC_AUTH_TOKEN`（各自的配置校验代码读取它），`agent-worker` 调 `message:50050` 的 gRPC 时也要带 message 服务端校验的同一个 token。此前 Secret `secrets` 里没有任何 gRPC token 键，清单也没有注入，所以按 0.0.1 镜像启动会在配置校验阶段退出、worker 到 message 的调用会被拒——这一点记在 [account / message / tools note](2026-11-30-add-faary-account-message-tools-services.md) 的「已知限制」里。同时本次上线要把 `account` 与 `agent-worker` 两个镜像升到 `0.0.2`。

## Decision

Secret `secrets`（集群侧维护，不由本仓库创建）新增 3 个键，按**被调服务**各一份：

| 键 | 使用方 | 环境变量 |
| --- | --- | --- |
| `grpcTokenFaaryAccount` | `account` 主容器的服务端校验，以及调 account 的 `message` 的客户端 token | `GRPC_AUTH_TOKEN`（account）、`GRPC_CLIENT_TOKEN`（message） |
| `grpcTokenFaaryMessage` | `message` 主容器的服务端校验，以及调 message 的 agent-worker 进程的客户端 token | `GRPC_AUTH_TOKEN`（message）、`MESSAGE_SERVICE_TOKEN`（activities / bridge） |
| `grpcTokenFaaryTools` | `tools` 主容器的服务端校验，以及调 tools 的 agent-worker 进程的客户端 token | `GRPC_AUTH_TOKEN`（tools）、`TOOLS_SERVICE_TOKEN`（activities） |

清单侧共八处 `secretKeyRef`：

- `namespaces/faary/account.yaml`、`message.yaml`、`tools.yaml` 的主容器各加 `GRPC_AUTH_TOKEN`，分别指向 `grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools`；三个 `migrate` init 容器不注入（只连数据库）。
- `namespaces/faary/agent-worker-activities-deployment.yaml` 与 `agent-bridge-deployment.yaml` 在既有 `MESSAGE_SERVICE` 之后各加 `MESSAGE_SERVICE_TOKEN`，指向 `grpcTokenFaaryMessage`——与 message 服务端 `GRPC_AUTH_TOKEN` 是**同一个键**，两端从同一处取值，轮换时不会错位。`dispatcher` / `sub-task-demo` 不引用 `MESSAGE_SERVICE`，不加。
- `agent-worker-activities-deployment.yaml` 另在 `MESSAGE_SERVICE_TOKEN` 之后加 `TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN` ← `grpcTokenFaaryTools`（2026-12-01 追加：activities 也要调 tools 的 gRPC，客户端 token 与 tools 服务端 `GRPC_AUTH_TOKEN` 同一个键）；`agent-bridge` / `dispatcher` / `sub-task-demo` 不引用 tools，不加。
- `account.yaml` 另加 `CODE_HASH_KEY` ← `secrets/faaryAccountCodeHashKey`（同日追加：用户在 Secret 里新增该键后要求注入；production 必填的验证码哈希密钥，init 迁移容器不注入）。
- `message.yaml` 另加 `GRPC_CLIENT_TOKEN` ← `secrets/grpcTokenFaaryAccount`、`ACCOUNT_GRPC_ADDR=dns:///account-headless:50050`（2026-11-30 为 `account:50050`，2026-12-01 改为 headless 地址，并加 `ACCOUNT_STUB_ENABLED=false`）与 `WEBSITE_URL=https://faary.ai`（同日追加：`message` 作为客户端调 account 的 gRPC，客户端 token 与 account 服务端 `GRPC_AUTH_TOKEN` 同一个键；`WEBSITE_URL` 是 production 必填项，最初用占位域名 `https://example.com`，2026-12-01 改为品牌正式域名）。

镜像同时更新（ECR `783037964060.dkr.ecr.us-east-1.amazonaws.com/faary/`）：

| 镜像 | 旧 | 新 | 影响的清单 |
| --- | --- | --- | --- |
| `account` | `0.0.1` | `0.0.2` | `account.yaml` 的主容器与同镜像的 `migrate` init 容器 |
| `agent-worker` | `0.0.1` | `0.0.2` | 四个 Deployment（activities / dispatcher / sub-task-demo / bridge）；2026-12-01 已升到 `0.0.4`，见 [worker note](2026-11-30-add-faary-agent-worker-deployments.md) |

`message` / `tools` 仍是 `0.0.1`，`agent-worker-migration` 仍是 `0.0.1`：用户只要求升这两个镜像，其余本次不动。init 迁移容器与主容器同镜像（见 account / message / tools note），所以 account 的两处一起改成 `0.0.2`，避免同一 Pod 里跑两个 tag。

## 应用侧必填变量与 account 的 SMS adapter

`APP_ENV=production` 下三个服务校验的必填变量现在都已注入：`GRPC_AUTH_TOKEN`（三个服务）、`account` 的 `CODE_HASH_KEY`、`message` 的 `GRPC_CLIENT_TOKEN` 与 `WEBSITE_URL`。`WEBSITE_URL` 最初用占位域名，2026-12-01 已改为 `https://faary.ai`。仍有一个非变量层面的障碍：`account` 的 `SMS_STUB_ENABLED=false` 会走到“没有 production SMS adapter”的硬错误，这是应用侧实现，本仓库不处理。

## Alternatives considered

**三个服务共用同一个 gRPC token 键**——只需一个键、轮换一次，但任一个服务的 token 泄漏就会让三个服务都可被调用，且用户明确给了 `grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools` 三个键名。落选。

**只给 `message` 注入 `GRPC_AUTH_TOKEN`，`account` / `tools` 等应用侧放宽校验**——会改写应用行为，且用户明确要求三个服务都配。落选。

**agent-worker 侧新建一个独立的客户端 token 键（如 `grpcTokenFaaryMessageClient`）**——服务端与客户端两份值要人工保持一致，轮换时容易只改一半，表现为 `Unauthenticated`。落选：两端引用同一个键。

**把 `MESSAGE_SERVICE_TOKEN` 也加进 `dispatcher` / `sub-task-demo`**——这两个进程不引用 `MESSAGE_SERVICE`、也不调 message；多注入只会扩大 Secret 暴露面。落选。

**token 写进 ConfigMap 或明文写进清单**——Secret 的意义就是不入库、不落明文；本仓库只记录键名与形状。落选。

**把 `GRPC_AUTH_TOKEN` 也注入 `migrate` init 容器**——迁移只连数据库、不启动 gRPC server，注入了也不会被读取，反而多一处 Secret 引用。落选。

**顺便把 `message` / `tools` 也升到 `0.0.2`**——用户只列了 `account` 与 `agent-worker` 两个镜像；未经确认改另外两个会带上未 review 的代码。落选（它们本次只是注入 `GRPC_AUTH_TOKEN`，镜像仍是 `0.0.1`）。

## Consequences

- 三个服务现在能通过 `GRPC_AUTH_TOKEN` 这一项配置校验；`message` 服务端的校验与 activities / bridge 的客户端 token 来自同一个 Secret 键，轮换时改一处、重启五个 Deployment（`account` / `message` / `tools` / `agent-worker-activities` / `agent-bridge`）即可。
- `grpcTokenFaary*` 是新的凭据面：能读 Secret 或 `kubectl exec` 进这些 Pod 的人就能拿到并调用对应服务的 gRPC。键值不入库，本仓库只记录键名。
- 环境变量不热更新：改 Secret 后必须重启上述工作负载，否则旧 Pod 继续用旧 token（轮换期间会有一段时间校验失败）。
- `account:0.0.3` / `agent-worker:0.0.4` 仍是可变 tag：重新 push 同名 tag 后 `IfNotPresent` 不会重拉，需要 `kubectl -n faary rollout restart deploy/<name>` 或改 tag。
- 本仓库无法确认 0.0.3 / 0.0.4 镜像里是否真的按这些变量名读取 token（也确认不了是否已 push 到 ECR）；首次应用后要看主容器日志与 worker 到 `message:50050` 的调用结果。
- `account` 的 production 必填变量已补齐（`GRPC_AUTH_TOKEN` 与 `CODE_HASH_KEY`），但它还没有 production SMS adapter，预计仍起不来；`message` 的 production 必填变量也已补齐，`WEBSITE_URL` 已于 2026-12-01 从占位域名改为 `https://faary.ai`。`message` 到 `account` 的调用现在两端 token 同一个键，轮换只改一处。
- 仍未 apply：`faary` 是线上单元，按 [no-auto-apply note](../process/2026-11-29-no-auto-apply-non-development.md) 只由人执行 `./namespaces/faary/apply.sh`。

## Verification

2026-11-30：

- `kubectl kustomize namespaces/faary` 渲染通过：三处 `GRPC_AUTH_TOKEN` 分别指向 `grpcTokenFaaryAccount` / `grpcTokenFaaryMessage` / `grpcTokenFaaryTools`，`agent-worker-activities` 与 `agent-bridge` 各有一处 `MESSAGE_SERVICE_TOKEN` → `grpcTokenFaaryMessage`，`account` 的两处镜像为 `account:0.0.2`，四个 Deployment 的镜像为 `agent-worker:0.0.2`，`message` / `tools` / `agent-worker-migration` 仍为 `0.0.1`；
- `kubectl create --dry-run=client` 与 `kubectl apply --dry-run=server` 对渲染结果通过（只校验 schema，未创建对象）；
- 给 `account` 主容器加 `CODE_HASH_KEY`（`secretKeyRef secrets/faaryAccountCodeHashKey`）后重新渲染，client 与 server dry-run 通过（2026-11-30）；
- 给 `message` 主容器加 `GRPC_CLIENT_TOKEN`（`secretKeyRef secrets/grpcTokenFaaryAccount`）与 `ACCOUNT_GRPC_ADDR=account:50050` 后重新渲染，client 与 server dry-run 通过（2026-11-30）；
- 给 `message` 主容器加 `WEBSITE_URL=https://example.com` 后重新渲染，client 与 server dry-run 通过（2026-11-30）；
- 把 `message` 的 `WEBSITE_URL` 从 `https://example.com` 改为 `https://faary.ai` 后重新渲染，client 与 server dry-run 通过（2026-12-01）；
- 给 `agent-worker-activities` 加 `TOOLS_SERVICE=tools-headless:50050` 与 `TOOLS_SERVICE_TOKEN` → `secrets/grpcTokenFaaryTools` 后重新渲染，`kubectl kustomize namespaces/faary` 中两处值符合预期、`TOOLS_SERVICE_TOKEN` 指向 `grpcTokenFaaryTools`，client dry-run 通过（2026-12-01）；
- **未在线上 apply，也未拉取 0.0.2 镜像**：token 校验的实际行为、镜像是否包含对应改动，都要在人工应用后验证。
