# Agent Note: faary Secret `secrets` 的模型接入键 `aiClient` / `aiBase` / `aiKey` / `aiModel`

Status: implemented

## Problem

线上业务 `xxxistaken-agent` 的 `dispatcher` worker 要用一个 OpenAI 兼容 API 调模型：它需要 base URL、API 密钥与模型名三个参数（CLI/env 为 `--ai-base` / `--ai-key` / `--ai-model`，环境变量 `AI_BASE` / `AI_KEY` / `AI_MODEL`，见 `src/xxxistaken_agent/worker/dispatcher.py`）。`faary` 命名空间的 Secret `secrets` 此前只有数据库相关的键（`rdsTemporalPassword` 与 `rdsFaary*` 等；键集在 2026-11-30 按服务拆分过，见 [faary RDS 凭据 note](2026-11-30-split-faary-rds-secrets.md)），没有约定 AI 接入信息的来源。

如果部署时把 base URL、模型名写进清单、把密钥另放一处，同一份接入配置就分成两个来源：换 provider、换模型或轮换密钥时要同时改多处，漏改只会表现为运行时的 400/401；密钥一旦写进仓库清单就是永久的历史泄露。所以需要像数据库凭据一样，把各项都收进同一个由人在集群侧维护的 Secret，并约定键名，让部署清单只做 `secretKeyRef`。2026-12-03 起 dispatcher 还按 `AI_CLIENT` 选择 openai / gemini 客户端，同组新增 `aiClient`（选择逻辑见 [note](2026-12-03-enable-facilities-and-ai-client-for-dispatcher.md)）。

## Decision

`faary` 命名空间 Secret `secrets` 含四个模型接入键，由人在集群侧写入（`aiBase` / `aiKey` / `aiModel` 于 2026-11-30 添加，`aiClient` 于 2026-12-03 登记），本仓库只记录键名与用途、不保存值：

| 键 | 内容 | 消费方 |
| --- | --- | --- |
| `aiClient` | 模型客户端类型：`openai` 或 `gemini` | 业务 worker `dispatcher` → `AI_CLIENT` |
| `aiBase` | OpenAI 兼容 API 的 base URL；只在 `aiClient=openai` 时使用 | 业务 worker `dispatcher` → `AI_BASE` |
| `aiKey` | 上述 API 的密钥 | 业务 worker `dispatcher` → `AI_KEY` |
| `aiModel` | 要使用的模型名 | 业务 worker `dispatcher` → `AI_MODEL` |

- **键名**沿用 Secret 现有的 camelCase 风格（`rdsTemporalPassword`、`rdsFaaryAccountUri`），全小写开头。
- **归属**：与现有键相同——Secret 由人在集群侧维护，`apply.sh` 不创建也不回收，`--list-prune` 不报告它。
- **消费方式**：worker 的 Deployment 用 `secretKeyRef` 把三个键注入它读取的环境变量（变量名由应用决定，这里是 `dispatcher.py` 的 `envvar`）：

  ```yaml
  env:
    - name: AI_CLIENT
      valueFrom:
        secretKeyRef:
          name: secrets
          key: aiClient
    - name: AI_BASE
      valueFrom:
        secretKeyRef:
          name: secrets
          key: aiBase
    - name: AI_KEY
      valueFrom:
        secretKeyRef:
          name: secrets
          key: aiKey
    - name: AI_MODEL
      valueFrom:
        secretKeyRef:
          name: secrets
          key: aiModel
  ```

  `faary` 的 `agent-worker-dispatcher` Deployment 已按上表注入这四个键，见 [agent-worker Deployments note](2026-11-30-add-faary-agent-worker-deployments.md)。

- **`aiClient` 只接受两个值**：应用侧是 `click.Choice(["openai", "gemini"])`；键缺失会让容器停在 `CreateContainerConfigError`，值非法会让进程启动即退出。
- **`aiBase` 是完整的 base**：worker 原样传给 `AsyncOpenAI(base_url=…)`，客户端不会补版本段；按 provider 文档写全（通常以 `/v1` 结尾）。`gemini` 分支不使用它。
- **轮换**：改 Secret 后要重启/滚动更新 worker 才生效（环境变量不热更新）；换模型只改 `aiModel`，换 provider 则 `aiClient` / `aiBase` / `aiKey` / `aiModel` 一起改。
- **文档落点**：键表与注入示例集中在 [`SECRETS.md`](../../../../SECRETS.md)，README 的 Secret 一节只保留清单侧约定并链接过去；`namespaces/faary/temporal-values.yaml` 的前提注释同步提到（Temporal 不使用它们）；PROJECT_STRUCTURE 的 `namespaces/faary/` 行只给指针。

## Alternatives considered

- **只把密钥放 Secret，base URL 与模型名写在部署清单里**——base URL 与模型名不是凭据，放清单更透明；但它们和密钥是同一份接入配置，分两处容易只改一半（换了 provider 却忘了改 base），多个 Deployment 之间也会漂移。落选：三项同源，一起改。
- **用一个键存 JSON（`{"base": …, "key": …, "model": …}`）**——Secret 键更少，但容器侧要解析 JSON，而 OpenAI 客户端要的是三个独立参数，解析出错只会在运行时暴露。落选。
- **把值写进仓库（ConfigMap 或独立的 Secret 清单）**——base URL 与模型名入库尚可接受，密钥入库不可接受；还会与本仓库「`secrets` 由集群侧维护」的边界冲突。落选。
- **按消费方各存一份（如 `dispatcherAiKey`）**——目前只有 `dispatcher` 一个消费方，多份只会漂移；真要按服务隔离，届时另立决策。落选。
- **用全大写 `AI_BASE` / `AI_KEY` / `AI_MODEL` 作键名，与容器环境变量同名**——与 Secret 既有 camelCase 风格不一致，也把「应用读哪个变量名」固化进 Secret；不同进程可以用不同变量名读同一个键。落选。

## Consequences

- 部署 worker 只需要四个 `secretKeyRef`，AI 接入信息集中在一个对象里；换模型或轮换密钥只改 Secret 并滚动重启。
- `aiKey` 是明文凭据：能读该 Secret、或 `kubectl exec` 进挂了它的 Pod 的人都能拿到密钥。仓库、文档、日志、Issue 都不得出现其值——本 note 与 README 只记录键名与形状。
- `aiClient` 以外都不做校验：`aiBase` 写错（缺版本段、provider 不认的路径）或 `aiModel` 写错会在模型调用时报 400/404，`aiKey` 错是 401。排查先看 Pod 里注入的环境变量与 provider 文档，不要打印密钥。
- 环境变量不热更新：轮换密钥后不重启，旧 Pod 会一直用旧密钥，直到 provider 侧吊销它。
- Temporal 与其它现有工作负载都不读这四个键，新增它们不影响已装组件。
