# Agent Note: gateway-site 空字符串环境变量导致每次 apply 都 configured

Status: implemented

## Problem

`deployment.apps/gateway-site` 每次执行 `kubectl apply -k namespaces/faary -n faary` 都输出 `configured`，即使仓库清单与线上对象语义上完全一致；`kubectl diff` 又是空的，无法从常规 diff 看出改了什么。反复 apply 产生空操作 patch，掩盖了真正有意义的变更提示。

排查时用 `kubectl apply --dry-run=server -v=10` 抓 PATCH body，看到它每次都重建容器并带上：

```json
{"spec":{"template":{"spec":{"containers":[{"env":[{"name":"S3_PREFIX","value":""}],"name":"gateway-site"}]}}}}
```

根因是 Deployment 清单里显式写了 `S3_PREFIX: ""`：Kubernetes `EnvVar.Value` 的 JSON tag 带 `omitempty`，API server 存进去后读回时省略 `value` 字段（只剩 `{"name":"S3_PREFIX"}`）。客户端是 unstructured，保留显式空串，于是三方合并每次都认为该 env 项要从“无 value”改成“value: \"\"”；写入后服务端又按 omitempty 省略 value，循环不收敛。`kubectl diff` 的 merged 对象同样经过服务端序列化，所以 diff 为空。

该镜像（`gateway-site:0.0.3`）源码里是 `process.env.S3_PREFIX ?? ""`，不设置等价于空前缀。

## Decision

从 `namespaces/faary/gateway-site.yaml` 删除 `S3_PREFIX` 环境变量声明，保留注释说明“未设置即空前缀”，并在注释里写明为什么不能写 `value: ""`。本单元其余清单没有 `value: ""` 的环境变量；以后新增空值环境变量同样应省略而不是写空串。

## Alternatives considered

**保持现状。** patch 是无害空操作，但每次 apply 都报 configured，真实的漂移会被淹没，且每次 apply 都会触发一次 API server 写（即使内容不变）。拒绝。

**改成非空前缀。** 会改变对象存储 key 的语义，不是排障修复。拒绝。

**改用 server-side apply。** 需要迁移线上对象的管理方式，且非开发单元只能由人执行；与本次只消除误导性输出无关。暂不采用。

## Consequences

- 部署删除一个与环境变量默认值等价的环境变量声明，运行时行为不变。
- 该 Deployment 下次由人 apply 后应回归 `unchanged`；在真正 apply 前，仓库侧的修复尚未反映到线上（本单元属于线上环境，不自动 apply）。
- 记录了一个易踩的坑：Deployment 环境变量不要显式写成空字符串，否则 client-side apply 永远不收敛。
