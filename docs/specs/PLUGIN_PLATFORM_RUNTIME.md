# Spec：插件平台支持声明、跨端调用统一与 JS 运行时解耦（v1 阶段）

> 本 Spec 按 `to-spec` 模板由当前对话调研结论综合生成，**按用户明确要求仅保存在本地仓库，不发布到 Issue Tracker、不添加 triage 标签**。
> 对应前序调研结论中“适合 Zilt 的路线”的第一、二步与元数据支撑部分；后续阶段的业务插件批量扩充与二进制下载分发不在本 Spec 范围内（见 Out of Scope）。

## Problem Statement

框架作者（用户）正在把 Zilt 官方插件生态扩充到约 30 个，但当前插件平台支持模型和运行链路存在四个结构性问题：

1. **平台支持只有一个粗略字符串数组，表达不了“支持到什么程度”**：manifest 的 `platforms` 只列 `windows` / `linux` / `macos`，既没有 `full` / `partial` / `none` 的支持等级与边界备注，也不能表达“某个命令只在部分平台可用”。作者只能把代码限制硬塞进笼统描述里，文档站也没有可自动生成的五端（Windows / macOS / Linux / iOS / Android）平台支持表。
2. **“支持哪些平台”与“怎么启动进程”职责混在一起**：`Platforms` 枚举只含桌面三端，进程外插件在手机上无法 spawn 子进程；而移动端已有的 `nativePlugins`（C ABI 原生插件表）与桌面进程外插件是两套互不相通的调用方式——前端调桌面插件用 `invoke('<name>.<cmd>')`，调移动原生插件却必须改用另一套 `nativePlugins.invoke(plugin, command, args)` API，无法写出“一套调用代码跨桌面和手机”的应用。
3. **JS 插件入口硬编码依赖系统 PATH 中的 `node`，且缺环境时诊断模糊**：`.mjs` / `.js` 入口在宿主内固定拼成 `"node"` 启动，即使应用随包捆绑了 Node 运行时或通过环境变量指定了运行时也无法使用；只有 bwrap 沙箱分支会解析解释器路径，其他模式找不到 `node` 时仅记录笼统的 `"spawn failed"`，插件目录入口文件缺失时也同样只报 `"spawn failed"`，排查成本高。
4. **官方插件平台状态在仓库内未如实标注**：现有 10 个官方插件全部未声明移动端与桌面的支持边界，文档中的沙箱表格仍残留“AppContainer 未实装”的旧描述（实际 0.11.3 已实装），官方插件索引与生成文档缺乏统一的平台支持维度。

## Solution

在不破坏 Zilt 1.0 API 冻结契约（原有 10 个冻结 manifest 字段、错误名只增不改、树哈希与 registry v2 校验语义、菜单与反向 RPC 契约）的前提下，提供一套纯追加的平台支持底座：

1. **三层职责清晰的平台声明**：保持 `platforms` + `entry` 仅描述“进程外子进程入口支持的平台与启动路径”；新增**可选**顶层字段 `platformSupport`，用 `level`（`full` / `partial` / `none`）与 `notes` 表达五端支持程度，并允许单个命令 spec 声明可选 `platforms` 子集表达命令级平台范围。未声明新字段的存量插件行为与语义完全不变。
2. **索引与文档自动生成五端支持矩阵**：官方插件索引生成器读取并解析五端有效支持等级（含默认推导），输出完整支持矩阵到官方插件 `INDEX.json` 及总/分插件 README 平台支持表；插件 API 参考生成器同步字段说明、示例与官方插件平台表，接入既有的确定性漂移门禁。
3. **前端 `invoke` 统一逻辑调用路由**：保持前端唯一入口 `window.zilt.invoke('<plugin>.<command>', args)` 不变。当后端（应用自定义命令与桌面进程外插件）未命中并返回 `UnknownCommand` 时，若方法名严格符合插件调用格式，则查询当前平台已注册的原生插件表；仅当原生插件表中确实存在同名插件且声明了该命令时，透明转交原生插件异步调用并把最终结果返回给同一个 Promise；否则原样抛出原始 `UnknownCommand` 错误。桌面现有调用行为字节级兼容。
4. **JS 运行时解析顺序解耦与可诊断启动**：`.mjs` / `.js` 入口的运行时程序按“宿主显式注入的运行时路径（来自环境变量 `ZILT_PLUGIN_NODE`）→ 宿主可执行文件旁的捆绑运行时目录约定路径（存在时）→ 系统 PATH 中的 `node`”顺序解析，并将解析结果统一用于所有沙箱模式（保留 AppContainer 的 `--preserve-symlinks` 参数与 bwrap 路径绑定逻辑）；启动前校验入口文件存在性，失败时在插件日志与错误详情中给出包含具体缺失路径/解释器的明确诊断，而非只有 `"spawn failed"`。
5. **现有 10 个官方插件如实补全平台标注**：为现有 10 个官方插件补充 `platformSupport`（桌面三端 `full`，`ios` / `android` 为 `none` 并注明进程外插件仅支持桌面），让生成的支持表和 `INDEX.json` 立即反映真实现状。

## User Stories

1. 作为 **Zilt 框架作者（插件生态维护者）**，我希望插件 manifest 有一个可选的 `platformSupport` 字段声明五端支持等级，以便不再用单一字符串数组含糊表达平台覆盖范围。
2. 作为 **插件开发者**，我希望用 `full`、`partial`、`none` 三档表达支持程度，以便区分“完整支持”“部分受限”与“不支持”，与主流桌面框架（Tauri 2）的支持表语义对齐。
3. 作为 **插件开发者**，我希望当某个平台标为 `partial` 时 manifest 校验强制要求填写非空 `notes` 说明限制边界，以便用户在安装前就能看到受限原因，而不是运行时踩坑。
4. 作为 **插件开发者**，我希望能够不为所有平台都写完整 `platformSupport`（未列出的平台按确定性默认规则推导），以便只写需要特别说明的平台差异，降低编写负担。
5. 作为 **插件开发者**，我希望老插件完全不改 manifest 也能按原语义推导支持等级（进程外声明的平台默认 `full`，其余默认 `none`），以便存量第三方插件零迁移成本。
6. 作为 **插件开发者**，我希望声明了进程外入口的平台（`platforms`）不能在 `platformSupport` 中被自相矛盾地标为 `none`，以便 manifest 不会给出冲突信息。
7. 作为 **插件开发者**，我希望能在 `provides.commands` 的对象元素里为单个命令声明可选 `platforms` 子集，以便精确表达“插件整体支持某平台，但个别命令只支持部分平台”。
8. 作为 **插件开发者**，我希望命令级 `platforms` 未声明时自动继承顶层平台支持矩阵，以便大多数无差异命令不必重复声明。
9. 作为 **插件开发者**，我希望命令级 `platforms` 里的元素必须是合法平台名、非空且不重复，否则被拒绝装载，以便拼写错误能在开发期 `plugin check` 时立刻暴露。
10. 作为 **插件开发者**，我希望事件对象（`provides.events`）不允许携带 `platforms` 字段而保持原有白名单严格性，以便事件契约不被无意扩张。
11. 作为 **插件开发者**，我希望若某命令声明支持一个顶层支持等级为 `none` 的平台会被判为自相矛盾并拒绝，以便命令级和插件级声明保持一致。
12. 作为 **宿主/工具开发者**，我希望有一套纯函数的查询辅助接口（查询某平台有效 `level`、判断某命令在某平台是否可用），以便 CLI、索引脚本和测试共用同一套推导规则，不需要各处重写默认逻辑。
13. 作为 **应用开发者（前端业务方）**，我希望在桌面调用 `window.zilt.invoke('<name>.<cmd>', args)` 走进程外插件的逻辑完全不变，以便现有桌面应用无需任何改动。
14. 作为 **应用开发者（前端业务方）**，我希望同一行 `window.zilt.invoke('<name>.<cmd>', args)` 代码在移动端遇到同名已注册原生插件时自动路由到该原生插件并返回最终结果，以便我能用一套调用代码覆盖桌面进程外插件和移动端静态插件。
15. 作为 **应用开发者**，我希望只有当原生插件表中确实存在该插件且声明了该命令时才发生移动端转发，以避免把不存在的命令静默转成错误的成功返回。
16. 作为 **应用开发者**，我希望未命中任何插件/命令时仍然收到原有的 `UnknownCommand` 错误（同一个 Error 对象与 message），以便既有的 `catch` / 错误处理代码和 API 冻结测试不受影响。
17. 作为 **应用开发者**，我希望内置 `window.zilt.*` 路由调用（`__zilt.*` 命名空间）绝不进入插件 fallback 流程，以确保没有任何递归或意外转发到原生插件表的风险。
18. 作为 **应用开发者**，我希望开启 Isolation Pattern（IPC 密封）时 `invoke` 的密封流程与插件路由仍然正常工作，以便平台路由增强不削弱安全隔离模型。
19. 作为 **应用打包者**，我希望可以通过设置环境变量 `ZILT_PLUGIN_NODE` 指定 JS 插件运行时的可执行文件路径，以便应用使用自己指定版本的 Node 而不是用户 PATH 里随机版本的 Node。
20. 作为 **应用打包者**，我希望当宿主可执行文件旁边按约定目录放了捆绑 Node 运行时且未设置显式环境变量时，宿主优先使用这个捆绑运行时，以便实现“应用开箱自带运行时，用户无需装 Node”。
21. 作为 **应用打包者**，我希望当既没有显式配置也没有捆绑运行时文件时，宿主依旧回退到系统 PATH 中的 `node`，以便现有开发环境和未配置捆绑的用户保持原有用法。
22. 作为 **应用打包者**，我希望解析出的运行时路径在所有沙箱模式（cooperative / job / AppContainer / bwrap / sandbox-exec）下都一致生效，同时保留 AppContainer 需要的 `--preserve-symlinks` 启动参数，以便不同沙箱模式下行为一致。
23. 作为 **应用开发者/排障者**，我希望插件入口文件缺失时在插件日志中看到明确的“入口不存在 + 完整路径”，以便立刻发现类似构建产物未生成或未复制的问题。
24. 作为 **应用开发者/排障者**，我希望 JS 运行时缺失导致 spawn 失败时日志中包含尝试使用的解释器路径与解决建议（设置 `ZILT_PLUGIN_NODE` 或放置捆绑运行时），而不是只有一句 `"spawn failed"`。
25. 作为 **Zilt 框架作者**，我希望 `zilt plugin info` / `plugin check` 等基于 manifest 解析的工具天然接受并校验 `platformSupport`，以便工具链与运行时对同一份声明的理解一致。
26. 作为 **生态目录与文档读者**，我希望 `INDEX.json` 的每个官方插件条目包含推导后的完整五端支持矩阵（结构化数据可直接被网页渲染消费），以便后续插件市场页直接渲染平台筛选与支持表。
27. 作为 **文档读者**，我希望 `plugins/official/README.md` 和各插件 README 中出现由脚本自动生成的五端平台支持表与备注，以便不读源码也能快速判断插件支持哪些平台及限制。
28. 作为 **Zilt 维护者**，我希望生成的索引、README 与 `PLUGIN_API.md` 继续受到确定性漂移门禁（`--check` 与 `check-plugin-api`）保护，以便后续新增 `platformSupport` 声明时不会忘记同步文档。
29. 作为 **Zilt 维护者**，我希望新增可选字段在治理模块中单独登记为 1.0 之后的兼容追加项，且不篡改 1.0 原始 10 个冻结字段数组，以便治理边界可追溯且通过 `check-governance`。
30. 作为 **CI 维护者**，我希望前端 `invoke` 跨端 fallback 的外部 Promise 行为有自动化测试并加入现有 CI 插件检查步骤，以便未来改动 `runtime_js` 时不会把递归防护、未命中回退或原生结果透传改坏。

## Implementation Decisions

### A. Manifest 契约与纯逻辑解析（插件 manifest 模块）

- **平台枚举职责分离**：保留现有进程外平台枚举（仅 `windows` / `linux` / `macos`）和 `Entry` 不变；新增支持矩阵专用五端平台枚举（`windows`、`macos`、`linux`、`ios`、`android`），支持字符串互转；新增支持等级枚举（`full`、`partial`、`none`）。
- **新增可选顶层字段 `platformSupport`**：加入 manifest 顶层 `known_fields` 白名单（避免被未知字段守卫拒绝）；缺省为未声明状态。元素形状契约如下（Schema 契约示意）：
  ```json
  "platformSupport": {
    "windows": { "level": "full" },
    "linux":   { "level": "partial", "notes": "Wayland 下仅支持基础模式" },
    "ios":     { "level": "none", "notes": "仅提供桌面进程外插件" }
  }
  ```
- **平台条目校验规则**：
  - `platformSupport` 必须是 JSON object；键必须属于五个支持平台名之一，否则报 `UnknownField`（与 `contributes` 未知键策略一致）。
  - 每个平台值必须是 object，仅允许 `level` 与 `notes` 两个键，未知键报 `UnknownField`；缺少 `level` 报 `MissingField`；`level` 不是 `full` / `partial` / `none` 报新增的 `InvalidPlatformSupport` 错误。
  - `notes` 若存在必须为字符串，长度上限 240 字节（超出报 `InvalidPlatformSupport`）。
  - `level == "partial"` 时必须提供去除首尾空白后非空的 `notes`，否则报新增的 `PlatformSupportNotesRequired` 错误。
  - **与进程外声明的一致性**：进程外 `platforms` 数组中声明的平台，在 `platformSupport` 中显式给出 `level == "none"` 时拒绝（报 `InvalidPlatformSupport`）。
- **默认推导规则（统一一条规则覆盖“未声明”与“部分声明”两种情况）**：
  - 有效 `level`：若 `platformSupport` 显式给出了该平台，返回其 `level`；否则，若该平台在进程外 `platforms` 中则返回 `full`，否则返回 `none`。
  - `notes`：显式声明的 `notes`；未显式声明或缺省时为 `null`。
  - 这套规则保证未写 `platformSupport` 的存量 manifest 的有效矩阵与今天行为 100% 等价。
- **命令级 `platforms`**：
  - `CommandSpec` 增加可选平台数组字段（缺省为未声明 `null`）；在命令对象白名单校验中仅对 `command` 种类放行键 `platforms`，`event` 种类携带 `platforms` 仍报 `UnknownField`。
  - 命令 `platforms` 值必须是非空字符串数组；元素必须属于五个支持平台名；不允许重复元素（非法值、空数组或重复元素报 `InvalidPlatforms`）。
  - 一致性：命令 `platforms` 中列出的每个平台，其按上述默认规则计算的顶层有效 `level` 不得为 `none`（否则报 `InvalidPlatformSupport`）。即：若想让命令在某平台可用，该平台本身在插件顶层必须至少不是 `none`（进程外平台默认 `full`，或已在 `platformSupport` 中显式声明非 `none`）。
- **纯函数查询辅助接口**（供宿主、工具与测试调用）：
  - 查询平台有效支持信息（返回等级 + 可选 `notes`）；
  - 查询某命令在某平台是否可用（命令不存在返回 false；命令声明了 `platforms` 则判断平台是否在列表中，否则判断平台有效 `level != none`）。

### B. 治理登记与 1.0 冻结兼容

- 1.0 原始 10 项冻结 manifest 字段列表保持原样不改（它们是历史冻结基准）；在治理模块中**新增独立的“1.x 兼容追加可选 manifest 字段”常量数组**登记 `platformSupport`（并登记命令 spec 的追加可选键说明，若治理结构适合），在治理自测中对追加数组做无重复校验。
- 既有 10 个冻结字段在 `known_fields` 与文档中的存在性检查保持通过。
- 按治理变更纪律同步更新 API 冻结说明文档（保留原有 10 项冻结表述，新增“v1.x 纯追加可选字段”小节列出 `platformSupport` 与命令级 `platforms` 及向后兼容承诺）、弃用文档（明确本次纯追加不涉及弃用变更、窗口与行为不变，或在不干扰既有矩阵校验的前提下追加合规说明段落）及插件平台 API 说明文档。
- 生成文档中的 `1.0 冻结字段（10 项）` 表述改为明确区分“1.0 冻结 10 项”与“后续追加可选字段”，不混淆历史基准；顺带把生成文档里沙箱矩阵 Windows 行残留的“AppContainer 未实装”过时文字修正为与当前沙箱策略模块一致的 AppContainer + Job Object 描述。

### C. 前端 `window.zilt.invoke` 统一跨端路由（前端运行时 IPC 脚本）

- **插入位置**：直接修改 `window.zilt = { invoke: ... }` 中原 `invoke` 函数的 Promise executor，保持 `window.zilt` 顶层键集合、键名、字面量结构与冻结（`Object.freeze`）顺序完全不变。
- **具体做法**：`resolvers.set(id, ...)` 时 `resolve` 保持原函数不变，`reject` 使用包装函数 `onInvokeReject`（保留原始 `reject` 闭包）：
  1. 同步快速判断（纯函数 `nativeRouteMatch(method, err)`）：
     - `err` 存在且 `err.message === 'UnknownCommand'`；
     - `method` 严格匹配 `^([a-z][a-z0-9-]{0,31})\.([A-Za-z0-9_-]{1,64})$`（因此 `__zilt.*`、含多个点号的字符串、大写/非法前缀一律不匹配）。
     - 任一不满足：**立即同步调用原始 `reject(err)`**，与现有未命中路径完全同构（零额外异步跳转）。
  2. 匹配后异步执行原生候选探测（纯决策与异步执行分离，便于测试）：
     - 通过内部 `builtin('__zilt.nativePlugins', { action: 'list' })` 查询当前平台已注册的原生插件列表（该调用方法名首段为 `__zilt`，含下划线不匹配插件正则，不会再次进入 fallback，绝无递归）。
     - 解析列表（兼容 JSON 字符串或已解析数组），查找 `item.name === target.plugin` 的项；检查其 `commands`（字符串数组）是否包含 `target.command`。
     - 未找到、列表为空、列表查询失败或返回非预期形状：调用原始 `reject(err)` 原样抛回原始错误。
     - 找到匹配项：转交 `window.zilt.nativePlugins.invoke(target.plugin, target.command, args)`（复用现有成熟的 `requestId` 事件配对、`nativePluginResult` 订阅清理与 Promise 逻辑，天然携带当前调用窗口上下文），其 Promise resolve 时调用原 `resolve(value)`、reject 时调用原 `reject(err2)`。
  3. `args` 原样透传给原生插件（不额外包装）；正常命中应用命令或进程外插件时后端正常 resolve，`reject` 包装器根本不会触发，**正常调用零额外开销**。
- 运行时 `invoke` 层不新增、不替换任何 1.0 错误名；平台支持情况对调用前的静态判断由 A 的纯函数查询接口和 C 的索引支持矩阵承担。

### D. JS 插件运行时解析与启动诊断（插件宿主进程模块）

- **`Options` 新增可选字段** `js_runtime_path: ?[]const u8 = null`（显式解释器可执行文件路径；`null` = 未指定）。四个桌面宿主后端（Windows GUI、Windows headless、Linux、macOS）在构造 `Options` 时通过统一的辅助函数读取进程环境变量 `ZILT_PLUGIN_NODE` 填入该字段（空字符串视为未设置；该辅助函数按平台安全读取环境变量并归入宿主生命周期 allocator）。
- **纯函数路径选择（可单测、无 IO）**：定义纯函数按优先级从候选列表选出运行时路径：显式 `js_runtime_path`（非空）→ 捆绑运行时路径（由调用方计算约定路径并检查存在后传入，未找到为 `null`）→ 默认字符串 `"node"`。
- **捆绑运行时约定路径计算**：由插件宿主所在模块提供一个带 IO 的辅助函数，基于宿主当前可执行文件目录解析以下候选（取第一个存在的文件；Windows 检查 `.exe` 后缀）：
  1. `<exe_dir>/runtimes/node/node`（Windows 为 `node.exe`）——固定运行时目录布局；
  2. `<exe_dir>/node`（Windows 为 `node.exe`）——便携单目录布局。
  若显式 `js_runtime_path` 已提供则跳过 IO 查找直接采用。
- **argv 构造统一**：`.mjs` / `.js` 分支统一把第一个参数从字面量 `"node"` 换成解析后的 `runtime_bin`；AppContainer 沙箱下保持 `{ runtime_bin, "--preserve-symlinks", "--preserve-symlinks-main", entry_path }`，其他模式保持 `{ runtime_bin, entry_path }`。
  - `sandboxSpawnArgv` 的 bwrap 分支保持原有逻辑（已传绝对路径时按原代码逻辑跳过 PATH 查找；需确保绝对路径解释器目录也能正确进入 bwrap 绑定列表——检查现有 bwrap `wrapArgvExtra` 对含路径解释器的处理：现有代码只在 `argv[0]` 无 `/` 时解析绝对路径并添加 `extra` 绑定目录，当传入的是自定义绝对路径 `js_runtime_path` 时，必须同步把该解释器的目录/父级目录作为只读绑定传给 `wrapArgvExtra`，否则 bwrap 内找不到非系统路径下的解释器！修正 `sandboxSpawnArgv` 使其在 `kind == .bwrap` 且 `argv[0]` 已是绝对路径时也提取绑定目录，而不替换调用方指定的路径）。
- **启动前入口存在性检查**：在拉起子进程前检查最终 `entry_path` 是否为存在文件；不存在时：
  - 记录插件诊断日志（包含 `entry not found: <完整路径>`）；
  - 将实例错误详情设置为包含缺失路径的明确文本，并将实例状态/错误处理与现有 spawn 失败路径一致地收敛（置为 `stopped`、返回原风格的启动失败错误，不引入破坏调用方的未声明 panic）；
  - 确保宿主监督器不会把“入口文件不存在”当成可无限重试的瞬时崩溃——沿用现有 `setError` + `stopped` 分支（与 `spawn_appcontainer` 不可用分支一致，不增加自动重启计数风暴；具体以现有 spawn 失败分支行为为准）。
- **spawn 失败日志增强**：`.mjs` / `.js` 分支 spawn 抛错时，保留原有 `inst.setError("spawn failed")` 和返回的原始 error（兼容现有断言），但在 `inst.logLine` 中写入包含运行时路径与脚本路径的详细原因及提示（例如解释器不存在时提示安装 Node、设置 `ZILT_PLUGIN_NODE` 或放置捆绑运行时到 `runtimes/node/`）。

### E. 官方插件索引与支持表生成（官方索引 Node 生成器）

- 为每个官方插件计算**解析后的五端完整支持对象**（键固定按 `windows`、`macos`、`linux`、`ios`、`android` 顺序；每项含 `level` 与仅非空时输出的 `notes`），存入 `INDEX.json` 各插件条目的可选字段 `platformSupport`（`INDEX.json` 顶层 `schema: 1` 保持不变；本次在追加字段引入后同步保持 schema 兼容性——字段为对象纯追加，老读者忽略未知字段即可；为稳妥起见保留 `schema: 1` 不升版本）。
- 索引生成器对官方插件执行与 Zig manifest 解析器一致的轻量校验（`partial` 必须有非空 `notes`、非法 level 拒绝），保证 Node 生成器与 Zig 解析器不会语义漂移；校验失败直接抛错中止生成。
- `plugins/official/README.md`：保留现有“权限与命令总表”不动，在下方新增“## 平台支持矩阵”小节，表格列为 `| 插件 | Windows | macOS | Linux | iOS | Android | 说明 |`，单元格分别为 `✅`（full）/ `⚠️`（partial）/ `—`（none），“说明”列汇总各平台的非空 `notes`（格式 `<平台>: <notes>`，无备注则 `-`）。
- 每个官方插件子目录的 `README.md`：新增“## 平台支持”小节，列出五端表格（平台 / 支持等级 / 说明），无备注显示 `-`；权限清单中的运行时代理说明保持原样（10 个存量插件仍是 `.mjs` 且经 `zilt/fs`/`zilt/http`）。
- 现有 10 个官方插件 `zilt-plugin.json` 全部追加：
  - `windows` / `macos` / `linux` → `{ "level": "full" }`；
  - `ios` / `android` → `{ "level": "none", "notes": "进程外插件仅支持桌面三端" }`。
- 在 `plugins/official/README.md` 顶部说明或“验证”附近补充一句运行时前提提示（现有 `.mjs` 入口需要可用的 Node 运行时，宿主解析顺序为 `ZILT_PLUGIN_NODE` → 捆绑 `runtimes/node` → 系统 PATH）。

### F. 文档、测试脚本与 CI 接线

- 插件 API 文档生成器同步：字段表增加 `platformSupport` 与命令 `platforms` 说明；示例 JSON 加 `platformSupport` 片段；第 3 节说明 `invoke` 的原生同名回退路由语义与 `UnknownCommand` 保留规则；沙箱矩阵 Windows 行更新为 AppContainer + Job Object；第 9 节官方插件表新增“平台支持”列（或紧跟一张五端支持表，采用更紧凑的五端支持表小节）；第 10 节冻结表述更新为“1.0 冻结 10 项 + 兼容追加可选字段”。修改后运行生成命令重写参考文档并通过漂移检查。
- 人类文档同步：在插件指南与 `docs/ZILT.md` 插件章节补充 `platformSupport`、命令级 `platforms`、`ZILT_PLUGIN_NODE` 解析顺序与统一 `invoke` 路由说明；在网站指南中说明移动端同名 `nativePlugins` 自动转发与 `nativePlugins.list` 的关系（不改动冻结 API 计数相关行，确保 `check-docs` 通过）。
- CI 接线：在现有 `Plugin v2 checks` 的 CI 步骤中（Windows、Linux、macOS 各 job 运行 `test-official-plugins.mjs` 的位置）追加运行新增的前端插件路由行为测试脚本；同步在生成器的“验证”说明中登记新脚本（保持生成文件确定性）。

## Testing Decisions

### 测试原则
- 优先使用**现有最高层 seam**，只测外部可观察行为（解析后返回值 / 错误名、Promise resolve/reject 结果、生成的文本与 JSON 产物），不测内部私有变量或脆弱的字符串片段实现细节。
- 遵循 API 冻结纪律：原有 `UnknownCommand` 错误名与返回结构必须有显式负向回归断言；旧 manifest 解析结果不变必须有回归断言。
- 纯逻辑单测不读写全局环境变量、不起外部子进程（避免并行测试竞态及在无 Node 环境下拖垮 `zig build test`）。

### 测试 Seams 与对应测试（3 个已有主 seam + 1 个 Node VM 行为 seam）

1. **Seam 1：插件 manifest `parse` 与查询辅助纯函数（现有 `zig build test` 内单测，最高纯逻辑 seam）**
   - 模块：插件 manifest 解析模块。
   - 覆盖：
     - 完整五端 `platformSupport` + 命令级 `platforms` 解析成功；查询辅助函数返回正确 `level`/`notes`/`commandSupportsPlatform`。
     - 缺省推导：不写 `platformSupport` 时，进程外平台推导为 `full`、未列平台（含 `ios`/`android`）推导为 `none`；写了部分键时其余平台按统一规则回落。
     - 负向校验全部命中声明的精确 `error`：`partial` 无 notes / 空白 notes → `PlatformSupportNotesRequired`；非法 level、超长 notes、非对象值、进程外平台标 `none`、命令支持 `none` 平台 → `InvalidPlatformSupport`；未知平台键或条目内未知键 → `UnknownField`；缺 `level` → `MissingField`；命令 `platforms` 为空数组 / 非字符串元素 / 未知平台名 / 重复项 → `InvalidPlatforms`；事件对象写 `platforms` → `UnknownField`。
     - 兼容性回归：原有 10 个冻结字段的最小/完整 manifest 用例继续全部通过。
   - Prior art：manifest 模块底部现有 `test "parse: ..."` 与 `withArena` 测试辅助函数模式。

2. **Seam 2：插件宿主 JS 运行时选择与启动 argv 纯函数（现有 `zig build test` 内单测）**
   - 模块：插件宿主运行时模块。
   - 覆盖：
     - 纯选择函数：显式路径优先于捆绑路径；无显式但有捆绑时选捆绑；两者皆空时回退 `"node"`；显式为空字符串时不被当成有效值。
     - argv 构造：非 AppContainer 模式生成 `{ bin, entry }`；AppContainer 模式生成 `{ bin, "--preserve-symlinks", "--preserve-symlinks-main", entry }`。
     - bwrap 绑定参数构造（把纯决策部分抽为可测纯函数或直接断言构造出的绑定目录数组）：`argv[0]` 为自定义绝对路径时提取正确的解释器目录与父目录作为只读绑定，且不改动调用方传入的解释器路径；`argv[0]` 为裸 `"node"` 时保持原有 PATH 解析分支。
   - Prior art：宿主模块底部现有 `Host sandbox argv selection` 与 `v0.8.2` 纯 argv 测试。

3. **Seam 3：生成物确定性门禁与官方插件 mock-host 测试（现有 Node 脚本 seam）**
   - 运行官方索引生成器（无参重生成 + `--check` 零漂移断言）。
   - 运行现有官方插件 mock-host 测试（断言 10 个插件业务逻辑、权限代理与源码守卫无回归）。
   - 运行 `zig build check-plugin-api`、`zig build check-governance`、`zig build check-docs`、`zig build test` 全部门禁。
   - 用真实 CLI 构建后执行 `zilt plugin check`（对声明了 `platformSupport` 的官方插件验证 Zig 装载期解析接受新字段）与 `zilt plugin list --json` 冒烟。

4. **Seam 4（新增，聚焦一个外部行为面）：前端 `window.zilt.invoke` 在 Node `vm` 沙箱中的端到端 Promise 行为测试**
   - 形式：新增一个独立 Node 脚本（零第三方依赖，仅用 `node:vm` / `node:fs` / `node:assert`），从 IPC 源码中的 `runtime_js` 组合段落提取并还原运行时 JS 字符串，放入带模拟 `window` / `document` / `post` / 事件回包的 `vm` context 中真实执行整段运行时脚本，然后在沙箱内通过 `window.zilt.invoke(...)` 发调用，测试**外部 Promise 结果**。
   - 模拟宿主行为：`post` 收到 `{kind:'invoke'}` 消息时，脚本可按用例设定用 `__ziltDeliver({zilt:1, kind:'resolve'|'reject', ...})` 回复，或在原生插件调用时用 `kind:'event', name:'nativePluginResult'` 异步回结果。
   - 覆盖用例：
     1. 桌面场景（原生 `list` 返回 `[]`）：`invoke('foo.bar', {a:1})` 后端回 `UnknownCommand` → Promise **reject**，且 rejection 是 message 为 `'UnknownCommand'` 的 `Error`。
     2. 原生命中场景（原生 `list` 返回 `[{"name":"foo","commands":["bar"]}]`，调用原生 invoke 后端 emit `nativePluginResult` `{requestId, ok:true, result:{echo:1}}`）：`invoke('foo.bar', {a:1})` → Promise **resolve 为 `{echo:1}`**；并断言原生侧收到的 `command` 为 `'bar'`、`plugin` 为 `'foo'`、payload 透传 `{a:1}`。
     3. 原生有插件但无命令（`list` 有 `foo` 但 `commands` 只有 `baz`）：`invoke('foo.bar')` → 仍 **reject `UnknownCommand`**，且不发起原生 invoke。
     4. 非插件格式方法（`__zilt.fs`、`foo.bar.baz`、`BadName.x`、无点号 `hello`）：后端回 `UnknownCommand` → 立即 **reject `UnknownCommand`**，且**从不发起 `__zilt.nativePlugins` list 查询**（断言 list 调用计数为 0，证明无递归与无误伤）。
     5. 应用命令/进程外插件正常命中：后端直接 resolve `{ok:2}` → 原样 resolve `{ok:2}`，原生 list 调用计数为 0（正常路径零开销验证）。
     6. 非 `UnknownCommand` 错误（如 `ScopeDenied`）：即使 `method` 符合插件格式 → 原样 reject 该错误，且不查询原生 list。
     7. 开启 `window.__ZILT_ISO__` 或检查脚本在 `__ZILT_FREEZE__` 冻结后 `window.zilt.invoke` 仍可正常路由（验证 `Object.freeze(window.zilt)` 之后调用不受影响）。
   - CI 接线：加入现有 CI 各 OS 的 `Plugin v2 checks` 步骤。

## Out of Scope

1. **具体业务官方插件的批量扩充**（包括新增 19~20 个如 `excel` / `pdf` / `mcp-bridge` / `vault` 等业务插件）不在本 Spec 范围；本 Spec 交付的是支撑它们标注平台、统一调用和脱离硬编码 `node` 的底座能力。`vault` Zig 插件打样留待后续独立 Spec（届时同步放开索引生成器对 `bin/<name>.mjs` 的硬编码假设）。
2. **`registry v2` 的按平台预编译包（`targets`）下载与 zip 安装**：现有 `plugin add` 仅支持本地路径与 git clone，且 `checksum` 冻结为工作树 `treeHashPath` 哈希。引入 HTTP zip 下载器、解压与独立包哈希需要触及 1.0 冻结的树哈希规范与新增下载通道，留作后续独立 Spec 专项设计。
3. **修改 `Platforms` 进程外枚举以加入 `ios` / `android`**、或尝试让 iOS/Android 通过 `plugin_host` spawn 子进程——明确不做。
4. **修改 `nativePlugins.invoke` 现有的 `requestId` / `nativePluginResult` 异步事件模型或 C ABI 签名**：本 Spec 在 JS 层复用现有封装，不改原生桥 ABI。
5. **扩展 manifest 的 `permissions` 种类（如新增 `net` / `device` / `window` 权限 kind）或新增 `zilt/*` 反向 RPC 方法**：保持 3 个冻结反向 RPC 与 2 类权限 scope 不变。
6. **在 `platformSupport` 声明 `ios`/`android` 非 `none` 时自动替你生成移动端 `nativePlugins` 实现或自动写入移动壳工程**：`platformSupport` 是元数据声明，实际原生插件注册仍由应用按现有 `nativePlugins` 机制完成。

## Further Notes

- **测试 Seams 说明**：本 Spec 选择了 3 个代码库已有的高层 seam（manifest 纯逻辑解析、宿主运行时纯函数选择/argv 构造、官方索引/CLI 与四道 Zig 门禁）加 1 个新增的同层外部行为 seam（在 Node `vm` 中执行真实 `runtime_js` 测 `window.zilt.invoke` 的 Promise 输入输出）。这是最少且最高层的测试切面集合，不在内部实现细节上新开 seam。
- **实现后的补充验证记录（已落地）**：
  - 在 Seam 2 的宿主模块测试中，额外增加了一个真实子进程 spawn 测试（`sandbox_mode = .off` cooperative 下验证：指定不存在的解释器返回 `FileNotFound` 绝不回退 PATH `node`；指定存在的可执行文件作为解释器则真实 spawn 并进入握手阶段报 `HandshakeFailed`）。注：本机外层执行沙箱会拦截测试进程派生的完整 Node 运行时（触发 Node `ncrypto::CSPRNG` 断言）及 AppContainer 子进程，因此验证采用非 Node 系统可执行文件作为解释器目标。
  - 四道治理门禁（`check-plugin-api` / `check-governance` / `check-docs` / `zig build test` 中除本机预存 AppContainer 用例外的全部用例）与全部 Node 测试（索引 `--check`、官方插件 mock-host、前端路由 VM 测试）均已在本地通过。
- **为什么不改后端 `ipc.dispatch` 做原生回退**：`nativePlugins.invoke` 在原生侧采用异步派发 + `nativePluginResult` 事件回结果；在后端同步 `dispatch` 中调用只会拿到中间 pending 状态，且在前端 `runtime_js` 外层包装可以无损复用已冻结稳定的 Promise/事件配对代码并保证桌面零回归。
- **向后兼容承诺汇总**：未声明 `platformSupport` 的旧 manifest 解析通过；旧插件 `platforms` 与 `entry` 校验一字不改；桌面 `invoke` 正常与异常路径不变；`INDEX.json` 保留 `schema: 1`（纯追加对象字段）；`plugins.lock.json` 与树哈希规范完全不变。
