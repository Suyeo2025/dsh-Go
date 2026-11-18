# 共享对话分类

[English](README.en.md)

为 dsh-Go 与 DSH Web 提供同一份主机权威的会话文件夹。分类只整理会话，不创建磁盘目录，不改变 cwd、工作区、聊天日志或其他插件的标签。

## 使用

- Web：侧栏「对话分类」与设置中的同名入口打开同一面板。支持新建、改名、标记、顺序、移入/移出分类和打开会话；不替换官方工作区侧栏。
- App：支持此协议的版本连接后，先备份旧本机分类，再一次性导入主机。导入成功之后，两端操作都以主机提交结果为准。
- 空分类和暂时不在会话目录中的成员引用均保留。删除分类不会删除会话。
- 名称、颜色/emoji、成员和分类顺序共享；折叠、筛选、当前页面等本地视图状态不共享。
- 只有主机 owner 可以读取、修改、订阅分类。受限分享连接不能读取名称、数量或成员，即使错误授予了通用权限也不绕过此检查。

## 数据安全

存储使用 DSH `storageDomain` 的独立 `session_folders` 单记录。请求是明确命令，不允许客户端拿整份旧列表覆盖主机。写盘成功后才确认并广播；同 revision 的冲突需刷新后由用户重做。

旧分类的导入来源 ID 永久消费，重复连接、响应丢失、重启都不会重复导入，分类在 Web 删除后也不会因旧备份复活。同名但不同来源的分类保留为不同 ID，不猜测合并。导入不会抢走主机上已有的会话归属。

存储损坏、写盘失败、认证拒绝均显式报错，不会被解释成“没有分类”。共享状态断网时只读，不做离线写队列。首次接入共享前的旧本机功能继续保留，并明确标识尚未同步。

该服务针对一个权威 Host writer。不要在共享同一 DSH_HOME 存储根的多个主机进程中同时启用它；JSON 原子替换不等于多进程事务。

## 构建和验证

需要 Node 24.9+、DSH 0.2.2-rc.1 的兼容 API。官方 Host peer 由 DSH 运行环境提供；纯本地开发可以只读链接兼容的已安装 peer，不修改其源码。

```sh
npm ci --ignore-scripts --legacy-peer-deps
npm run build
npm test
```

安装脚本不执行，构建从源码显式运行。不要在正在加载的生产插件目录中构建或删除 `lib`；先在源码 checkout 构建、测试，再通过 DSH 插件管理器安装该本地包。Web 产物使用官方 ModuleLoader，不需要另起 Vite 服务器。

测试覆盖真实 Cordis/Typert/Gateway/RemoteAccess/storageDomain/JSON 组合、owner/restricted、持久性、并发 CAS、写失败、幂等与导入防复活；Web 状态机与 Dart 客户端共用快照协议夹具。测试不得使用真实用户会话来做破坏性操作。

## 协议和回滚

Remote：`sessionFolders/get`、`sessionFolders/apply`、`sessionFolders/follow`。快照为 `{protocolVersion:1,serverId,revision,folders}`。`apply` 接收具备原始 baseRevision 与稳定 mutationId 的显式操作，支持 create/update/delete/assign/reorder/restore/import。RPC、存储与浏览器共享 `src/remote.mjs` 的严格定义；Dart 使用相同测试夹具检查兼容边界。

回滚时仅停用该插件，不删除 `session_folders` 存储或 App 迁移备份。已迁移 App 不因插件暂时不可用而退回另一份可写本机权威；它会保留缓存、显示不可同步，待恢复连接。

新插件安装不等于用户手机中的旧分类已导入。实际迁移必须由兼容 App 在用户设备上执行并得到主机回执；开发机不能代替真机声称完成。
