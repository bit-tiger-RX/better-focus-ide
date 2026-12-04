# 正式版检查与自动替换

日期：2026-12-04

## 目标

BetterFocusIDE 在运行期间发现 GitHub 上更新的**正式版**时，用灵动岛卡片询问用户。卡片展示该 Release 的正文。用户点「更新」后，应用下载该 Release 的 dmg，替换 `/Applications/BetterFocusIDE.app`，退出旧进程并打开新包。

正式版继续使用现在的 ad-hoc 签名、不带加固运行时。本设计不引入 Developer ID、公证或 Sparkle。

## 已定行为

- 只认 GitHub 的正式版。草稿和 prerelease（现有 `alpha-*`）不提示。在打出第一只正式版之前，后台检查不出现任何界面。
- 进程成功启动后查一次，之后每 24 小时再查。菜单「检查更新」立刻再查一次。
- 点「稍后」后，这一只正式版不再因启动或定时检查弹出。更新的正式版会再问。菜单里的手动检查仍会展示这一只。
- 只替换路径恰好是 `/Applications/BetterFocusIDE.app` 的那一只。从构建目录或其他位置启动时不下载、不覆盖。
- 替换前清掉隔离标记。新进程若没有接上套接字，在访达里选中该 app，方便用户右键「打开」。

## 不做什么

- 不提供关闭自动检查的设置项。
- 不更新 `~/Applications`、`.build/` 或其他副本。
- 不展示 alpha，也不在 alpha 与正式版之间做通道切换。
- 不在未确认时下载安装包。
- 不把更新记入通知历史，不占用待处理圆点。
- 不使用 `NSAlert.runModal()` 报告后台检查结果。重复启动仍保持静默退出。

## 发布约定

检查端和发版端共用这一条约定。对不上的 Release，检查端当作「没有可安装的正式版」。

| 项 | 值 |
|---|---|
| 仓库 | `bit-tiger-RX/better-focus-ide` |
| 接口 | `GET https://api.github.com/repos/bit-tiger-RX/better-focus-ide/releases/latest` |
| 标签 | `v` + `CFBundleShortVersionString`，例如短版本 `1.0.0`、标签 `v1.0.0` |
| 安装包 | `BetterFocusIDE-1.0.0.dmg` |
| 正文 | Release 的 `body`，给用户看的更新说明 |
| GitHub 标记 | 不是 draft，不是 prerelease |

`releases/latest` 本身会跳过草稿和 prerelease。标签仍必须是下面定义的正式版三段版本号；只取消 prerelease 勾选、标签仍是 `alpha-0.4` 的 Release 不提示。

比较用短版本号，不用 `CFBundleVersion`。同一短版本不重复提示。发版时短版本必须比上一只正式版更大。

## 版本比较

本地版本读 `Bundle.main` 的 `CFBundleShortVersionString`。

远程版本取 `tag_name`。接受 `v1.2.3` 或 `1.2.3`。比较前去掉至多一个前缀 `v`。必须是 `主.次.修订` 三段非负整数，不允许预发布后缀、构建元数据或多出来的段。`1.2` 这种缺段的标签拒绝。

按整数从左到右比较。远程大于本地才算有更新。远程小于或等于本地时不提示降级。

## 组件

各块只做一件事。`NotchService` 只负责把更新卡片插进现有卡片路由，不自己请求网络，也不解包。

| 组件 | 职责 |
|---|---|
| `UpdateVersion` | 解析标签、与本地短版本比较 |
| `UpdateFeed` | 请求 `releases/latest`，选出 dmg，返回「有正式版 / 没有 / 失败」 |
| `UpdateStateStore` | 读写「稍后」记住的版本 |
| `UpdateScheduler` | 启动延迟、24 小时、手动检查；保证同时只有一次检查 |
| `UpdateController` | 卡片状态：询问、下载、失败 |
| `NotchUpdateView` | 灵动岛上的说明和按钮 |
| `UpdateInstaller` | 下载、挂载、校验、暂存、拉起替换脚本、退出 |

建议放在 `Sources/BetterFocusIDE/Services/Update/` 与 `Sources/BetterFocusIDE/UI/NotchUpdateView.swift`。`UpdateVersion` 放在 `Models/`。

### 检查

`UpdateFeed` 使用 `URLSession`。请求头：

- `Accept: application/vnd.github+json`
- `User-Agent: BetterFocusIDE/<本地短版本>`

不附带 token，不读钥匙串。接口超时 20 秒。

结果：

| HTTP 与正文 | 含义 |
|---|---|
| 200，标签可解析，且大于本地版本 | 有更新。资产优先取文件名等于 `BetterFocusIDE-<版本>.dmg` 的那一个；没有同名文件时，取第一个以 `.dmg` 结尾的资产 |
| 200，版本小于或等于本地 | 已是最新正式版 |
| 200，标签不是三段正式版，或没有任何 `.dmg` | 没有可安装的正式版 |
| 404 | 还没有正式版，与「已是最新」同样对待 |
| 超时、断网、其他状态码、JSON 无法解析 | 检查失败 |

下载地址用该资产的 `browser_download_url`。

### 何时检查

`AppDelegate.applicationDidFinishLaunching` 在套接字 `.started` 且灵动岛已 `show()` 之后，安排 8 秒后的第一次检查。8 秒内退出则取消。

第一次检查结束（成功或失败）后开始 24 小时计时。到点再查，查完再计下一个 24 小时。手动检查会取消当前的 24 小时计时，在这次手动检查结束后重新计 24 小时。

进程每次启动都查，不因为上次检查发生在 24 小时内就跳过。24 小时只约束同一次进程里的重复检查。

启动后的 8 秒内如果用户先点了「检查更新」，取消这次延迟检查，立刻查。手动检查在上一次检查或下载尚未结束时直接忽略。

菜单项标题为「检查更新」，加在 `AppDelegate.buildMenu()` 里「设置…」之上。菜单栏图标和气泡右键都走这份菜单。状态栏图标被设置关掉时，气泡右键仍可检查。

### 「稍后」

状态文件：`~/Library/Application Support/BetterFocusIDE/update-state.json`

```json
{ "skippedVersion": "1.2.0" }
```

只存三段版本号，不存网址。文件在应用包外面，替换 app 不会把它清掉。

启动和定时检查：远程版本大于本地，且等于 `skippedVersion` 时不弹卡片。远程版本更大时照常弹。手动检查不受这个字段影响。点「稍后」把当前远程版本写入该字段。点「更新」不写。检查失败不改该字段。

这不是设置项，不进 `SettingCatalog`，`resetAll()` 不碰它。

## 卡片

`NotchService.ActiveCard` 增加 `.update`。

让位规则：

- 提问、权限、通知、进度卡在屏时，更新卡片排队，不抢走当前卡。
- 可以替换历史面板。
- 更新卡片正在显示时，若提问、权限、通知或进度到来，当前卡让位，更新仍留在队列里；让出的卡撤下后，若用户还没选「稍后」且还没开始退出，再把更新卡片展开。
- 不自动收起，不显示图钉，不写 `pinByDefault`。
- 沿用 `clickGuard`。守卫期内忽略「更新」和「稍后」。
- 回车等于「更新」，Esc 等于「稍后」。下载过程中 Esc 等于「取消」。

文案：

- 标题：`发现新版本 1.2.0`
- 副标题：`当前 0.3.0`
- 正文：Release `body` 原文，放在可滚动区域里。超过 8000 个字符时截断并加上「……」。不请求 GitHub 的 HTML 渲染。
- 按钮：`更新`、`稍后`

运行位置不是 `/Applications/BetterFocusIDE.app` 时，仍展示标题、副标题和正文。「更新」换成不可点的说明：`请先把 BetterFocusIDE 放进「应用程序」再更新`。不下载。

下载中：标题改为 `正在下载 1.2.0`。有 `Content-Length` 时副标题写 `已下载 3.2 MB / 9.7 MB`，否则写 `正在下载…`。只保留 `取消`。取消会停下任务、删掉未下完的文件，回到询问态。

下载超时 5 分钟。安装包落在临时目录 `BetterFocusIDE-update/<版本>.dmg`。

失败时卡片留在询问态。副标题换成失败原因，正文仍是原来的更新说明。按钮仍是「更新」和「稍后」，「更新」再试一次。

手动检查的短结果不占灵动岛，沿用菜单动作已经在用的 `showAlert`：

| 结果 | 标题 | 正文 |
|---|---|---|
| 已是最新，或还没有正式版 | 已是最新正式版 | 当前没有更新的正式版。 |
| 没有可安装的 dmg，或标签不合约定 | 没有可安装的正式版 | 最新正式版没有可用的安装包。 |
| 检查失败 | 检查更新失败 | 暂时无法连接 GitHub。 |

后台检查遇到这三行时只写日志，主题 `update`，不弹窗、不展开岛。

## 安装

用户点「更新」并且运行路径就是 `/Applications/BetterFocusIDE.app` 时才进入安装。路径先 `resolvingSymlinksInPath()` 再 `standardized`，必须与该字符串完全一致。

安装在退出之前做完这些事，任何一步失败都留在卡片上，不退出：

1. 下载 dmg。
2. 在临时目录建一个空的挂载点，执行 `hdiutil attach -readonly -nobrowse -mountpoint <该目录>`。只 detach 这个挂载点。
3. 在挂载根目录找到 `BetterFocusIDE.app`。旁边指向「应用程序」的符号链接忽略。找不到，或找到多于一个 `.app`，则失败。
4. `codesign --verify --deep --strict` 校验挂载出来的 app。校验失败则失败。
5. 读取该 app 的 `CFBundleShortVersionString`，必须等于这次要装的三段版本号。
6. `ditto` 到临时目录里的暂存 app。
7. detach 挂载点。
8. 对暂存 app 执行 `xattr -dr com.apple.quarantine` 和 `xattr -dr com.apple.provenance`。
9. 把下面的替换脚本写到临时文件，权限 `0700`，用 `Process` 脱离当前进程启动。脚本参数：旧进程 pid、暂存 app 路径、`/Applications/BetterFocusIDE.app`。
10. `NSApp.terminate`。

脚本使用 `set -euo pipefail`，并把每一步追加到 `~/Library/Application Support/BetterFocusIDE/logs/update.log`。

脚本步骤：

1. 最多等 30 秒，直到旧 pid 不存在。超时则退出，不移动「应用程序」里的包。
2. 再等 1 秒，让套接字锁放开。这与现有重启方式里 `pkill` 之后的 `sleep 1` 相同。
3. 若 `/Applications/BetterFocusIDE.app.bak` 已在，先把它移到临时目录，避免挡住这次备份。这次被挪走的更旧备份留在临时目录，成功后不追回。
4. 把 `/Applications/BetterFocusIDE.app` 改名为同级的 `BetterFocusIDE.app.bak`。改名失败则 `open` 原来的 app（它还在原处），然后退出。
5. `ditto` 暂存 app 到 `/Applications/BetterFocusIDE.app`。`ditto` 失败则把 `.bak` 移回原名，再 `open` 旧包。
6. 对新包再清一次 `com.apple.quarantine` 和 `com.apple.provenance`。
7. `open /Applications/BetterFocusIDE.app`。若 `open` 本身返回非零，把 `.bak` 移回原名并 `open` 旧包。
8. 最多等 20 秒，反复用 `connect` 探测 `~/Library/Application Support/BetterFocusIDE/agent-events.sock`。连上则删除 `.bak` 和这次的临时 dmg、暂存目录，然后退出。
9. 20 秒内连不上：保留 `.bak` 和新包，执行 `open -R /Applications/BetterFocusIDE.app`，让访达选中新包。用户右键「打开」即可。不自动再启动旧包，避免和已经拷好的新包抢同一位置。

新进程在套接字 `start()` 返回 `.started` 后，若同级存在 `BetterFocusIDE.app.bak`，删掉它。这样用户稍后才右键打开时，备份仍会被清掉。删除失败只记日志。

## 日志

主题 `update`。记录检查结果、远程版本、是否因「稍后」跳过、下载字节数、校验结果、退出前的暂存路径。不记录 Release 正文，不记录任何凭据。

## 文档

实现时同步：

- `README.md` 与 `README.en.md` 各加一小节，说明正式版才会提示、菜单可以立即检查、确认后替换「应用程序」里的 app，以及第一次若被系统拦住则在访达中右键打开。
- `knowledge/technologies/active/sprint2611/version-update/01-开发经验.md` 写下最终行为、接口、签名与隔离标记的处理、否决过的 Sparkle。

## 测试

`BetterFocusIDETests` 覆盖纯逻辑，不挂载 dmg，不访问网络：

- `v1.2.3`、`1.2.3` 解析成功；`alpha-0.3`、`v1.2.3-rc.1`、`1.2`、空字符串解析失败。
- `0.9.0 < 0.10.0`，`0.3.0 < 1.0.0`，相等不是更新。
- 资产选择：同名 dmg 优先；否则第一个 `.dmg`；没有 dmg 则为不可安装。
- 运行路径只有标准化后的 `/Applications/BetterFocusIDE.app` 允许安装。
- `skippedVersion` 等于远程版本时后台跳过、手动不跳过；远程更大时后台也不跳过。

做出第一只符合发布约定的 dmg 之后，从 `/Applications/BetterFocusIDE.app` 做一次手工验证：点更新，旧进程退出，新短版本启动，套接字仍只有一个监听者。同一轮覆盖三条失败：dmg 里没有 app、`codesign --verify` 失败、运行路径不是「应用程序」。不为测试增加运行时的 feed 开关。

## 验收

- 只有 prerelease 时，启动和定时检查没有界面；菜单检查显示「已是最新正式版」。
- 存在更高的正式版时，启动约 8 秒后展开更新卡片，正文是 Release body。
- 点「稍后」后，重启并再等定时检查，同一版本不再出现；菜单检查仍会出现。
- 点「更新」后，旧的「应用程序」副本被替换，灵动岛以新短版本回来。
- 从 `.build/debug/BetterFocusIDE.app` 运行时，卡片说明要先放进「应用程序」，且该目录下的调试包没有被改写。
- 提问卡在屏时，更新不覆盖它；提问结束后更新卡片再出现。
- 后台断网只有日志，没有弹窗。
