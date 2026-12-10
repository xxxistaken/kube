# Agent Note: 把 agent-assets 的 CDN 前缀切到 faary.ai/s/

Status: implemented

## Problem

`faary` 的 `agent-assets` 用 `AGENT_ASSETS_CDN_PREFIX` 生成并解析资产地址：`cdn_address = <归一化前缀><资产 key>`，`ReadMarkdown` 在 `address.key` 为空时再从 `cdn_address` 剥掉同一前缀得到 key。2026-12-08 起清单把该前缀设为 `https://gateway.faary.ai/s/`，见 [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)。资产短链应当挂在品牌主域名 `faary.ai` 下，与对外展示、消息里出现的地址一致，所以本次把前缀换成 `https://faary.ai/s/`。

只读探测（2026-12-09，本机）显示两个主机当时都没有资产路由：`GET https://faary.ai/s/<22 字符 key>` 返回 `307`、`location: /en/s/<key>`，跟随后由 website 应用（响应头 `x-vinext-build-id: d79bb049…`、HTML 体）返回 `404`；`gateway.faary.ai` 的同名路径早前探测也是 `307` → `/en/s/…` 并带 `x-vinext-*` 头。也就是说当时 `/s/` 落在 website 的 locale 前缀跳转上，不是能把 key 解成内容或跳转的路由。（该路由随后由 website 侧补上，2026-12-10 验证已可渲染资产，见 Testing。）改前缀本身不会让地址变得可用：真正的 `/s/<key>` 路由（Cloudflare Worker 或 website 路由）是这次变更之外的前置条件，不在本仓库；它后来独立完成，现在地址已可用（见 Testing 的 2026-12-10 复核）。

## Decision

1. **前缀改为 `https://faary.ai/s/`**：只改 [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml) 里 `AGENT_ASSETS_CDN_PREFIX` 的普通环境变量值（不是 Secret），`replicas`、主镜像 tag、迁移镜像 tag、探针与 Secret 引用都不变。
2. **地址与回退语义不变**：应用仍把值归一化成「去尾斜杠再加一个」，`https://faary.ai/s/` 归一化后不变；`cdn_address` 形如 `https://faary.ai/s/<资产 key>`，`ReadMarkdown` 的 `key` 优先 / 前缀剥离回退（0.0.5 起的规则）与错误码都不变。前缀值的含义与服务端行为无关，改值只影响生成与剥离用的字符串。
3. **旧前缀地址不能再作为回退输入**：回退按当前前缀剥离，换前缀后以前存下的 `https://gateway.faary.ai/s/<key>` 不再匹配，只传这种 `cdn_address` 会退回 `InvalidArgument: address.key is required`；要读回旧资产就传 `key`（0.0.7 起是 12 位 base62，此前是 22 位 base64url 编码的 UUID），或先把地址前缀改写掉。这是环境级前缀的固有性质，不是本次新增的行为。
4. **路由不在本仓库，清单注释写清现状**：`/s/<key>` 由 Cloudflare / website 侧提供，现已生效——`/s/<key>` 按 `Accept-Language` 跳到 `/<locale>/s/<key>`，再由 website 渲染 Markdown 资产；清单注释写当前行为与失败模式（key 不存在或不是 12 位 base62 时 `404`，key 区分大小写）。
5. **同一变更内同步文档与既有 note**：[`README.md`](../../../../README.md) 的 agent-assets 小节、[`PROJECT_STRUCTURE.md`](../../../../PROJECT_STRUCTURE.md) 与 [`IMAGE_TAG_HISTORY.md`](../../../../IMAGE_TAG_HISTORY.md) 的当前状态描述都改成新前缀；[0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md) 与[初装 note](2026-12-08-add-faary-agent-assets.md) 里的前缀值作为事实同步更新并链回本 note，它们关于「配置前缀以启用回退」的决策不变。
6. **本次不 apply**：`faary` 是线上单元，按应用边界只由人确认后执行 `./namespaces/faary/apply.sh`；本仓库只交付配置。

## Alternatives considered

**继续用 `gateway.faary.ai/s/`**：它就是现状；两个主机的 `/s/` 当时同样落到 website 的 locale 跳转，所以继续用它并不比新值更可用，只是让资产短链停在品牌域名之外。落选。

**等 `/s/` 路由落地后再换前缀**：可以避免「清单指向一个还打不开的地址」，但前缀只影响服务返回的字符串，等路由就绪再改清单会把两件事串在同一轮里、排查更绕；先按用户要求把品牌域名对齐，路由落地即生效。落选。

**写成不带尾斜杠的 `https://faary.ai/s`**：应用归一化后会补上斜杠，两种写法渲染出的地址相同；但清单里写全更直观，也与历史写法保持一致（值即归一化结果）。落选。

**改成 ConfigMap / Secret 引用**：前缀是公开地址，不是凭据，也不需要按环境轮换；多一个对象或一层引用只会让「当前前缀是什么」更难一眼看清。落选。

**本次顺带迁移存量 `cdn_address`**：服务端不存储 `cdn_address`——它由 key 现算，`assets.content` 只存外部链接 URL，Markdown 正文在 R2——所以没有可改的表字段；旧地址只存在于调用方手里，服务端无法批量重写。落选（正确做法是调用方需要时改用 `key`）。

## Consequences

- apply 后新生成的 `cdn_address` 是 `https://faary.ai/s/<key>`。该路由由 website 提供、现已生效：跟随 locale 跳转后返回 `200` 的 Markdown 资产页，key 不存在或不是 12 位 base62 时 `404`。路由本身不在本仓库。
- 只保存了旧 `https://gateway.faary.ai/s/<key>` 的调用方读回时需改用 `key` 或替换前缀；换前缀之后新写入的地址不受影响，两者在库里都只是字符串。
- 回滚只需把该环境变量改回旧值再 apply；没有 schema、Secret、镜像或迁移变化，回滚不会留下不一致状态。
- 前缀变化对服务端判定「地址是否属于本部署」有直接影响：`cdn_address` 不匹配时错误仍是 `address.key is required`，没有新增错误码，排查时要知道当前前缀。

## Testing

2026-12-09 只读校验（本机，未 apply 任何对象）：

- `kubectl kustomize namespaces/faary` 渲染成功，`AGENT_ASSETS_CDN_PREFIX` 的值为 `https://faary.ai/s/`，其余 env 与 Secret 引用不变；
- `./namespaces/faary/apply.sh --dry-run` 只走到 server dry-run：本机 `orbstack` context 的 openapi 下载失败（`https://k8s.orb.local:26443/openapi/v2` 返回 EOF），没有拿到 server 侧校验结果，与清单内容无关；
- 外部探测：`GET https://faary.ai/s/<22 字符 key>` → `307`（`location: /en/s/<key>`），跟随到 `/en/s/<key>` → `404`（`content-type: text/html`，`x-vinext-build-id: d79bb049a983faaf47f214aa1a51b972`）；`https://faary.ai/` 跟随跳转后为 `200`；`gateway.faary.ai/s/<key>` 早前探测为 `307` → `/en/s/<key>`，后续多次 TLS 连接被对端提前关闭（本机出口不稳定，未取得稳定结果）。

2026-12-10 路由复核（本机，只读 `GET`）：

- `https://faary.ai/s/4NkVVQIjSdgf` → `307`（`location: /en/s/4NkVVQIjSdgf`）→ 跟随到 `https://faary.ai/en/s/4NkVVQIjSdgf` → `200`（`text/html`，页面标题「TikTok 涨粉诊断」，正文由 Markdown 渲染出 `h1` / `h2` 结构），路由已可用；
- 失败模式：`https://faary.ai/s/AAAAAAAAAAAA`（格式合法但不存在）与 `https://faary.ai/s/bad-key`（格式不合法）跟随 locale 跳转后都是 `404`（页面标题 `404: This page could not be found.`）；
- 大小写：把真实 key 全部小写后（`/s/4nkvvqijsdgf`）也是 `404`，与 base62 / S3 key 区分大小写一致。

生产集群的 `kubectl diff -k namespaces/faary -n faary` 与真正 apply 由人用正确 context 执行。

## Related

- [0.0.5 升级 note](2026-12-08-upgrade-faary-agent-assets-cdn-address-fallback.md)：`cdn_address` 回退规则与最初配置前缀的决定。
- [初装 note](2026-12-08-add-faary-agent-assets.md)：服务部署配置与 Secret 键。
- [0.0.6 升级 note](2026-12-08-upgrade-faary-agent-assets-meta-only.md)：`meta_only` 读元数据的语义。
- [`namespaces/faary/agent-assets.yaml`](../../../../namespaces/faary/agent-assets.yaml)：清单原文。
