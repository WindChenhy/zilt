# Spec B：`registry v2` 按平台预编译 `targets` 分发与离线 `publish` 支持

> 本 Spec 由当前对话与路线规划综合生成，**按用户要求仅保存在本地仓库，不发布到 Issue Tracker、不添加标签**。
> 本阶段为后续 2 个 Spec 中的第 2 个（按平台预编译产物分发），前置依赖 Spec A（原生 Zig 官方插件打样）已提供原生二进制插件样本。

## Problem Statement

当前插件分发链路只能安装“源码/git 快照”：

1. `zilt plugin add` 对 registry 短名安装只支持通过 `git clone` 拉取 `repo` 对应的工作树，不能按用户当前操作系统和 CPU 架构直接下载并安装一份**已预编译好的原生插件压缩包**。这意味着原生插件（如 Zig 编译的 `vault` 或平台专属二进制）若通过 git 分发，用户要么下载全部平台的二进制，要么在本地没有对应编译环境/源码依赖时无法安装。
2. `registry v2` 的 `Version.checksum` 已被 1.0 冻结定义为工作树哈希（`treeHashPath`），不能直接拿来当 zip 压缩包的字节哈希使用（zip 内含预编译二进制时，其工作树哈希与源码仓库不同）。如果强行改 `checksum` 定义，就会违反 1.0 API 冻结契约。
3. 引入 zip 预编译包解压时，必须防范 **Zip Slip 路径穿越**（`../`、绝对路径、Windows 盘符与反斜杠、符号链接逃逸）、Zip 炸弹（超大解压尺寸/文件数）和 CRC 损坏；同时必须保留包内可执行文件的执行权限（Linux/macOS 下解压出的二进制无 `+x` 权限会无法运行）。
4. 需要保持所有未使用 `targets` 的存量 registry v2 条目、渲染输出、`plugin add`（git 通道）、`plugins.lock.json` 树哈希规范及 `plugin verify` 行为**完全向后兼容**。

## Solution

在完全不改变 `Version.checksum`（工作树哈希）冻结定义的前提下，为 `registry v2` 的版本条目增加**可选 `targets` 数组**：每个元素描述一个目标平台（`<os>-<arch>`，如 `windows-x64`、`macos-arm64`，以及可选 macOS 通用包 `macos-universal`）对应的预编译 zip 包下载地址（`url`，绝对 http(s) URL 或相对 registry 位置的路径）、压缩包字节哈希（`sha256`，`"sha256:<64hex>"`）以及可选的解压后目录工作树哈希交叉校验值（`tree_sha256`）。

安装链路（`plugin add <name>`，以及升级走 registry 时）行为如下：

- 当所选版本声明了非空 `targets` 时，CLI 先根据当前平台标识查找匹配项（精确 `<os>-<arch>` 优先；macOS 上其次匹配 `macos-universal`）：
  - **匹配命中**：走预编译包安装通道——解析下载地址（相对路径以 registry 所在位置为基准解析）→ 下载/读取 zip 字节 → 校验 zip 字节 `sha256`（不匹配则拒绝，不落盘）→ 用内置纯 Zig 安全解包器解压到目标目录所在盘上的临时目录（严格防 Zip Slip/炸弹/符号链接，恢复 Unix 执行权限，支持 store 与 raw deflate 两种压缩方式并校验 CRC32）→ 校验解压目录含合法 `zilt-plugin.json` 且 `name` 与索引一致 → 若 target 提供 `tree_sha256` 则额外校验解压目录 `treeHashPath` → 执行权限声明确认（与现有 `addFromGit` 的 `--yes`/env 策略一致）→ 落盘到 `plugins/<name>` → 以实际落盘目录重算 `treeHashPath` 作为 `tree_sha256` 写入 `plugins.lock.json`（lock 的既有 `tree_sha256` 语义与 `plugin verify` 无需任何修改即可正常工作），并纯追加写入可选字段 `target` 与 `archive_sha256`（非空才输出）→ 打印/输出安装摘要（含所用 `target`）。
  - **未匹配到当前平台的 target**：若该版本同时有可用于源码回退的 `repo`（非空）与合法版本级 `checksum` → 回退现有的 git clone 安装通道（打印明确回退提示）；若无可回退来源 → 明确报错提示当前平台无预编译包，拒绝安装（退出码非零）。
- 当版本未声明 `targets`（空数组/缺省）时：完全走现有逻辑，渲染输出也逐字节保持原样。

`zilt plugin publish` 增加**离线、确定性**的可选参数 `--target <os-arch>=<本地 zip 文件路径>`（可重复多次）与可选 `--target-url-prefix <前缀>`：在离线生成新版本 v2 条目时，读取指定本地 zip 文件计算其字节 `sha256`，生成对应的 `targets` 条目（`url` 取 `<target-url-prefix>/<文件名>`，未指定前缀时取 zip 文件名相对路径）；版本原有 `checksum`（源码 `treeHashPath`）照常生成。`verifyTransition` 增加对已发布 `targets` 的防篡改保护（已存在的 target 条目不可被改 `url`/`sha256`、不可被删除；允许为新版本携带新 target，也允许向已发布版本**追加**新平台 target 而不允许修改旧 target）。

## User Stories

1. 作为 **registry 维护者**，我希望在 `registry v2` 的版本条目里声明可选 `targets` 列表，以便让同一个版本号同时提供源码安装和不同平台的预编译二进制包。
2. 作为 **registry 维护者**，我希望 `targets` 中每项包含 `target`、`url`、`sha256`（zip 字节 sha256）和可选 `tree_sha256`，以便在不改变版本级 `checksum` 含义的前提下实现精确哈希校验。
3. 作为 **registry 维护者**，我希望 `url` 支持相对路径（以 registry JSON 所在位置为基准解析）和绝对 http/https URL，以便把 zip 和 `registry.json` 放在同一个静态仓库/Pages 目录里一起分发，零额外托管成本。
4. 作为 **安装者（终端用户/开发者）**，我希望执行 `zilt plugin add <name>` 时，若该插件版本有适配我当前 OS/CPU 架构的预编译包，就自动下载并安装它，而不需要本机有 `git` 或 Zig 编译环境。
5. 作为 **安装者**，我希望在 macOS Apple Silicon 上优先选 `macos-arm64`、没有时可选 `macos-universal`、再没有时回退通用源码（若可用），以便在不同芯片 Mac 上都能装到正确二进制。
6. 作为 **安装者**，我希望如果某个版本没有适配我平台的预编译包、但它有可用 `repo` 源码来源时，能自动回退到现有的源码 git 安装方式并给出提示，以便最大程度可用。
7. 作为 **安装者**，我希望如果既没有匹配预编译包又无法源码回退时，安装命令明确报错并返回非零退出码，且不修改我的 `plugins/` 目录和 `plugins.lock.json`，以便失败不留半装状态。
8. 作为 **安全审计者**，我希望下载或读取到的 zip 字节先用 SHA-256 与索引中声明的 `sha256` 比对，哈希不符立即中止且绝不解压到安装目录，以便防止下载链路或镜像被篡改后植入恶意二进制。
9. 作为 **安全审计者**，我希望解包器拒绝包含 `..` 路径段、绝对路径、Windows 盘符（`C:`）、以 `/` 或 `\` 开头的路径，以及任何含反斜杠 `\` 的条目名，以便恶意 zip 不能把文件写到插件目录之外（防 Zip Slip）。
10. 作为 **安全审计者**，我希望解包器拒绝 Unix 文件类型为非普通文件/目录的条目（特别是符号链接 `S_IFLNK` 和设备文件），以便解压后不能通过符号链接把后续文件链接写到目录外。
11. 作为 **安全审计者**，我希望解包器对压缩包内文件总大小（如上限 256 MiB）、单文件大小（如上限 64 MiB）、文件数量（如上限 10000）设置硬上限，并且解压时边解边限制字节数，以便防止 Zip 炸弹耗尽磁盘/内存。
12. 作为 **安全审计者**，我希望解包器支持 `method 0`（store）与 `method 8`（deflate raw）并逐个条目校验 CRC32 和声明解压长度（不符则中止整个安装），以便包损坏或截断时不会被安装。
13. 作为 **Linux/macOS 用户**，我希望从 zip 安装出的二进制文件保留可执行权限（从 zip 的 Unix mode 位恢复，若无 mode 信息则对 `bin/` 下文件或 manifest `entry` 文件赋予 `0755` 执行权限），以便安装后无需手动 `chmod +x` 就能被宿主拉起。
14. 作为 **安装者**，我希望解压后的插件目录根直接包含 `zilt-plugin.json`（若根目录缺失 `zilt-plugin.json` 则拒绝安装并提示“包根目录必须包含 zilt-plugin.json”），以便目录结构预期明确，不猜多级嵌套。
15. 作为 **安装者**，我希望安装前校验解压出来的 manifest 合法且其 `name` 与索引插件名一致（不一致拒绝安装），以便防止恶意包冒充其他插件名落盘。
16. 作为 **安装者**，我希望安装预编译包时照样享受权限确认保护（声明的 fs/http 权限非空且未加 `--yes` 或环境变量允许时拒绝自动安装），以便预编译包不绕过权限治理。
17. 作为 **安装者**，我希望安装完成后 `plugins.lock.json` 中的 `tree_sha256` 与落盘目录实际工作树哈希一致（使得现有 `zilt plugin verify` 无需修改即可验证通过），同时记录可选 `target` 与 `archive_sha256` 供审计追溯。
18. 作为 **安装者**，我希望未声明 `targets` 的所有现有插件依然按原 `git clone` 方式安装，`plugins.lock.json` 中不出现 `target`/`archive_sha256` 字段（非空才输出规则），以便行为与旧版本逐字节兼容。
19. 作为 **升级用户**，我希望通过 registry 安装的预编译插件执行 `zilt plugin update`（或重装覆盖）时，能使用新的预编译包版本并沿用权限 diff 确认和目录回滚替换逻辑（升级前旧目录保留备份，失败不丢旧版本），以便平滑升级。
    - 实现备注：`update` 若走现有 `updateOne` 较复杂，可将 `plugin add` 扩展可选 `--force`（允许替换已存在目录，沿用可回滚替换保护并做权限 diff 提示）供重装/更新共用；同时 `updateOne` 在来源为 registry 时若选中版本有匹配 `targets` 也接入同一安装执行器。本 Spec 以实现统一安装执行器并覆盖 `plugin add`（含 `--force` 可选覆盖）和 `plugin update`（registry 来源）为准。
20. 作为 **registry 发布者**，我希望执行 `zilt plugin publish <dir> --target windows-x64=./dist/vault-windows-x64.zip --target macos-arm64=./dist/vault-macos-arm64.zip` 时，工具离线计算每个 zip 的真实 `sha256` 并生成规范 `targets` 数组写入新版本，以便不需要手工计算和粘贴哈希。
21. 作为 **registry 发布者**，我希望用 `--target-url-prefix <前缀>` 指定发布后的下载 URL 前缀（未指定时默认用 zip 文件名相对路径），以便发布时灵活对接 GitHub Releases 绝对 URL 或同目录相对文件。
22. 作为 **registry 发布者**，我希望 `publish --target` 在 zip 文件不存在、target 名格式非法（只允许小写 `[a-z0-9-]+` 且形如 `<os>-<arch>` 或 `macos-universal`）、重复 target 名时直接失败退出且不写出半截 registry 文件，以便保持发布原子性与确定性。
23. 作为 **registry 审核者**，我希望 `registry verify`（含 `--prev`）继续兼容带 `targets` 的索引，并且 `verifyTransition` 拒绝篡改或删除已发布版本中已有的 `targets` 条目（改 url/sha256 或删除已有 target 视为篡改），以便平台预编译包同样受到供应链防回滚/防篡改保护。
24. 作为 **工具链使用者**，我希望 `zilt plugin info <name>` 输出中能展示版本支持的平台 `targets` 列表，以便安装前查看某插件提供哪些平台预编译包。
25. 作为 **Zilt 维护者**，我希望解压器和 target 选择逻辑都有独立纯函数单测（含手工构造的恶意 Zip Slip、符号链接、超大文件头、CRC 错误等负向测试向量），以便安全边界不依赖人工审查 zip 文件。
26. 作为 **Zilt 维护者**，我希望有一套离线端到端测试（使用本地 HTTP server 或本地文件 registry + 真实预编译的 `vault` 二进制打成 zip）走通 `publish --target` → `registry verify` → `plugin add` → `plugin verify` 完整链路，以便 CI 自动验证预编译分发闭环。

## Implementation Decisions

### A. `registry v2` Schema 与解析/渲染（registry 模块）

- `Version` 新增可选字段 `targets: []const TargetArtifact = &.{}`（内部结构体切片）。
- `TargetArtifact` 字段契约：
  - `target: []const u8`：平台标识，合法字符为小写字母/数字/`-`（长度 3..32），且必须匹配 `<os>-<arch>` 形态（`os` ∈ `windows|linux|macos`，`arch` 非空小写标识如 `x64|arm64`）或精确 `macos-universal`。
  - `url: []const u8`：非空、无空白/控制字符、≤2048 字节（绝对 `http://`/`https://` URL 或相对路径；相对路径解析基准与 `repo` 相同，复用 `resolveRepo` 逻辑）。
  - `sha256: []const u8`：zip 文件字节的 SHA-256，格式复用现有 `validChecksum` 规则（`"sha256:"` + 64 位 hex）。
  - `tree_sha256: []const u8 = ""`：可选解压后目录工作树 `treeHashPath` 校验值（非空时也必须满足 `validChecksum` 格式）。
- 解析规则：在 `Version` 解析处读取 `vo.get("targets")`：
  - 不存在或为 `.null` → `&.{}"`（向后兼容）。
  - 非数组 → v2 报新错误 `InvalidTargets`（v1 忽略或同样报 `InvalidTargets` 均可，统一报 `InvalidTargets`）。
  - 每个元素必须是 object；`target`/`url`/`sha256` 必填且通过格式校验，`tree_sha256` 可选格式校验；同一版本 `versions` 数组内**不允许重复 `target` 名**（重复报 `InvalidTargets`）。
  - **已发布的 `checksum` 规则完全不变**（v2 中 `checksum` 依然按原 `validChecksum` 规则处理；`addFromRegistry` 中原有的“registry v2 条目缺 checksum 拒绝安装”检查：**对走 `targets` 通道命中的版本，不强制要求 `v.checksum` 非空（因为预编译包由 target.sha256 保证完整性），但若 `v.checksum` 非空且最终回退到 git 源码安装时，仍严格按原逻辑校验 `v.checksum`**。注意：由于 v2 `parse` 当前在 `checksum` 为空字符串时调用 `validChecksum("")` 会报 `InvalidChecksum`，所以**目前 v2 schema 本身要求 `checksum` 必须合法存在**。为保持 `parse` 对该冻结规则零改动，本阶段规定：**带 `targets` 的版本同样照常填写合法的 `checksum`（`publish` 自动生成源码 `treeHashPath`），安装走预编译包时跳过 git `checksum` 比对、改用 `target.sha256` 校验包并自行计算落盘树哈希写 lock；仅当回退走 git 安装时才比对 `v.checksum`**。这样 `parse` 的 v2 `checksum` 强制合法规则一个字都不用改，彻底守住冻结！）
- 渲染规则：在 `RenderVersion` 增加 `targets: ?[]const RenderTarget = null`；当 `v.targets.len == 0` 时设为 `null`，在 `.emit_null_optional_fields = false` 下**不输出 `targets` 键**，确保未使用 `targets` 的索引渲染输出与旧版逐字节一致。非空时按 `target` 名字典序排序输出（其中 `tree_sha256` 为空时用 `?[]const u8` 为 `null` 省略输出），保证 `render` 确定性。
- `verifyTransition(prev, next)` 增强：
  - 保留原有所有校验（`sequence`、`repo`、`checksum`、`rev` 不变等）一字不动；
  - 对 `prev` 每个版本的每个 `target` 条目 `pt`：在 `next` 对应版本 `nv.targets` 中必须存在同名 `target` 条目，否则返回 `VersionTampered`（或 `TargetRemoved` 新错误名——统一返回 `VersionTampered` 最简单复用现有语义）；且 `url`、`sha256` 必须与 `prev` 完全一致（不一致返回 `VersionTampered`）。允许 `next` 多出新的 `target` 名（纯追加新平台包，不修改已发布内容）。
- 平台匹配纯函数：
  - `pub fn currentTargetTriple() []const u8`：按 `builtin.os.tag`（`.windows`→`windows`，`.macos`→`macos`，其他→`linux`）+ `builtin.cpu.arch`（`.x86_64`→`x64`，`.aarch64`→`arm64`，其他 arch 用 `@tagName` 字符串）返回 `<os>-<arch>`。
  - `pub fn selectTarget(targets: []const TargetArtifact, triple: []const u8) ?TargetArtifact`：优先精确等于 `triple`；若未命中且 `triple` 为 `macos-x64` 或 `macos-arm64`，其次查找 `macos-universal`；否则返回 `null`。（另支持通过 `AddOpts.target_override: ?[]const u8 = null` / `--target=<triple>` 显式指定目标平台，便于测试交叉目标逻辑。）

### B. 纯 Zig 安全 zip 解包模块（新增独立工具模块，可单测）

- 位置：新建独立源码模块（放 `src/tools/zip_unpack.zig` 或 `src/zilt/` 下的纯逻辑模块，只要能被 CLI 与测试引用且不依赖 GUI），只依赖 `std`（使用项目已验证的 `std.compress.flate.Decompress.init(&in_reader, .raw, &.{})` 与 `std.hash.Crc32.hash`）。
- 输入/输出接口：
  - `pub fn unpackZip(alloc: std.mem.Allocator, zip_bytes: []const u8, dest_dir_path: []const u8) !void`（供安装落盘使用，写磁盘目录）；
  - 内部核心解析为纯字节函数（或输出 `[]const Entry{ path, mode, is_dir, data }` 的 `parseEntries` 内存接口 + `unpackZip` 薄 IO 写盘层——**采用内存解析接口 `parseZipEntries(alloc, zip_bytes) ![]Entry` 为主 seam**：所有安全校验在返回内存条目列表前完成，方便用纯字节构造测试无需建目录；安装时再写盘并应用 mode。为防内存峰值，`zip_bytes` 本身已受下载大小上限（如 ≤ 128 MiB）限制，单条解压大小与总解压大小在流式/限制读取中检查）。
- 格式支持范围：标准 ZIP32（EOCD 签名 `0x06054b50` 从末尾最多 65557 字节窗口内定位，拒绝多盘分卷 `disk_number != 0` / `total_entries != entries_on_disk`；中央目录签名 `0x02014b50`；本地文件头签名 `0x04034b50`）。
  - 压缩方式仅允许 `0`（store）和 `8`（deflate，raw 流解压）；其他 method（如 bzip2/zstd/加密）报 `UnsupportedCompression`。
  - **加密标志拒绝**：通用标志位 `flags & 0x1 != 0`（加密）直接报 `UnsupportedCompression`（或 `EncryptedEntry` 错误）；flags 含 data descriptor（`0x08`）时**以中央目录记录的 `comp_size`/`uncomp_size`/`crc32` 为准**读取本地数据（本地头 size 字段可能为 0），解压后严格比对中央目录值。
- 安全检查规则（违反即报错并中止整个解析/安装）：
  - 条目路径非空，长度 ≤ 512 字节，不含 NUL 或任何控制字符（`<0x20`）；**包含 `\` 直接拒绝**；以 `/` 开头或以 `/` 结尾（目录条目允许以 `/` 结尾，去除尾 `/` 后判段）；含盘符（第 2 个字符为 `:`）拒绝；按 `/` 切分路径段后任一段为空（双斜杠）、`.` 或 `..` → 拒绝（报 `UnsafePath`）。
  - Unix mode（`external_attr >> 16`）：若 `mode & 0o170000`（S_IFMT）非 0，则只允许 `0o040000`（目录）或 `0o100000`（普通文件），其他类型（符号链接 `0o120000`、FIFO 等）报 `UnsupportedEntryType`。结合目录条目（文件名以 `/` 结尾）共同判定 `is_dir`。
  - 上限约束：条目总数 ≤ 10000；单条目声明 `uncomp_size` ≤ 64 MiB；所有条目累计声明 `uncomp_size` ≤ 256 MiB；解压过程中实际产出字节不得超过声明的 `uncomp_size`（使用 `streamRemaining` 前包一层限长 reader 或先解压进限容 buffer 并在结束时核对精确字节数与 CRC32）。解压后计算 CRC32（`std.hash.Crc32.hash`）与中央目录 `crc32` 不等 → 报 `ChecksumMismatch`。
  - 重复条目名（归一化去尾 `/` 后路径完全相同的普通文件出现两次）→ 拒绝报 `DuplicatePath`（防止覆盖混淆攻击）。
- 写盘与权限恢复：
  - `unpackZip` 把 `Entry` 写入 `dest_dir_path`（先建目录，写文件用临时名或直接顺序写入——因为已验证无 `..` 与符号链接且目录是自己新建的临时目录，顺序写入安全）；
  - 非 Windows 平台：目录设 `0755`；普通文件若 mode 中有执行位（`mode & 0o111 != 0`）设 `0755`，否则设 `0644`；此外安装器在落盘前**额外对 manifest 声明的所有当前平台 `entry` 文件确保执行权限**（Linux/macOS 下 `chmod 0755`），确保二进制插件一定可执行。

### C. 下载、安装、lock 与 update 集成（CLI 与 lock 模块）

- 下载/读取 zip 字节：新增内部辅助 `fetchArchiveBytes(alloc, resolved_loc)`：
  - 本地路径：读取文件（大小上限 128 MiB）；
  - `http://` 或 `https://` URL：复用现有 `std.http.Client.fetch` 模式（与 `fetchBytes` 一致，带 200..299 状态码检查），限制响应体上限 128 MiB（`Writer.Allocating` 加容量上限保护或使用 `Io.LimitedWriter` / 检查 body 长度超限报错）。
- 目标解析：相对 `target.url` 通过 `registry_mod.resolveRepo(alloc, src.reg, target.url)` 解析（与 `repo` 相同的 registry 位置基准解析；若 `resolveRepo` 强制拼接成 `.git` 后缀则不能复用——实现时读 `resolveRepo` 代码确认是否改后缀，若有 `.git` 特化则写一个对应的 `resolveUrlBase(alloc, base_loc, url)` 纯函数做同样的相对路径拼接但不加 `.git`）。
- 预编译安装执行函数（同时供 `plugin add` 与 `plugin update` 调用）：
  - 输入：registry 上下文信息、选中 `Version`、命中的 `TargetArtifact`、安装选项（`dest_root`、`--yes`、`--json`、`--force`/`update` 模式）、`ProvInfo`。
  - 临时目录位置：建在 `o.dest_root` 下（与 `addFromGit` 的 `.zilt-add-tmp` 一致，如 `.zilt-zip-tmp-<pid>`），保证与最终 `dest` 同盘可用 `rename`；用完 `defer deleteTree` 清理。
  - 步骤：下载字节 → SHA-256 比对 `target.sha256`（不符报错）→ 解压到 `tmp`（解压失败 `deleteTree(tmp)` 后返回错误码 1）→ 校验 `tmp/zilt-plugin.json` 合法且 `name == 插件名` → 若 `target.tree_sha256` 非空则 `treeHashPath(tmp)` 比对一致 → 非 Windows 确保 manifest 当前平台 `entry` 有执行位 → 计算 `tree = treeHashPath(tmp)` 和 `manifest_sha256` → **权限与覆盖检查**：
    - `dest` 已存在且非更新/`--force` 模式：与现有 `addFromGit` 一致报错 `已存在`；
    - 若是更新/`--force` 模式：执行权限 diff（新旧 manifest `permissions` 对比，有新增权限且未 `--yes`/`ZILT_PLUGIN_PERMISSIONS=allow` 时中止不改动磁盘；无新增权限直接允许），落盘采用**可回滚替换**：旧目录重命名为 `<dest>.zilt-old-<pid>` → 新目录重命名为 `<dest>` → 成功后删除旧目录（任何中间步骤失败则尝试把旧目录改回 `<dest>`）。
  - 写 lock：调用 `lock_mod.upsert` + `writeAtomic`，字段：
    - 既有 `tree_sha256` 写落盘实算哈希；`manifest_sha256`、`permissions`、`version`、`rev`（`v.rev`）、`registry`/`registry_sha256`/`registry_key`/`constraint` 正常填写；
    - 新增可选字段 `target`（命中的 target 名）与 `archive_sha256`（`"sha256:<hex>"` zip 哈希）——在 `plugin_lock.zig` 的 `Plugin` 结构体添加这两个字段（默认 `""`），`parse` 支持读取，`render` 仅在非空时输出（放在可选字段序列化段，遵循“非空才写”规则）。
- `plugin add` 接线（`addFromRegistry`）：
  - 选中版本后，若 `v.targets.len > 0`：计算当前目标 triple（支持 `--target <triple>` 参数覆盖，便于交叉测试）→ `selectTarget` 命中 → 先做权限确认（与现有确认逻辑一致）→ 调预编译安装函数；
  - `selectTarget` 未命中 → 打印回退提示并走现有 `addFromGit` 逻辑（保留 `v.checksum` 校验）。
  - 若 `v.targets.len == 0` → 完全走原逻辑。
- `plugin update` 接线（`updateOne`）：当 `updateOne` 走 registry 分支解析出 `Version` 且该版本 `targets` 非空且能匹配当前平台 target 时，走预编译安装更新通道（同样做权限 diff 与可回滚替换）；否则维持原有 git 更新逻辑。（若 `updateOne` 耦合较深，则把共用的落盘替换与权限 diff 抽成小函数复用，保持原 git update 测试全过。）
- `plugin publish` 接线：
  - 参数解析增加 `--target <triple>=<本地 zip 路径>`（同时支持 `--target=...`）与 `--target-url-prefix <url>`（支持 `=` 与空格两种写法）。
  - 校验：每个 `<triple>` 格式合法且不重复；每个 zip 文件存在可读；若指定了 `--target` 则校验 zip 解包合法且根含 `zilt-plugin.json`（提前发现问题）；计算 zip 字节 SHA-256 格式化为 `"sha256:{x}"`；`url` = 若 `target_url_prefix` 非空则 `<prefix 去尾 '/'>/<zip 文件名 basename>`，否则为 `<zip 文件名 basename>`。写入 `Version.targets`。
  - 未提供 `--target` 时 `publish` 行为与输出完全不变。`publish` 离线、版本严格递增、签名预计算原子写入等既有规则保持不变。
- `plugin info`：在输出插件版本信息时若 `v.targets.len > 0`，列出其 `target` 名称与 `url`（或仅 target 列表，简洁一行）。

### D. 文档与治理兼容说明

- 在 `docs/API_FREEZE.md` §6 的 lock 兼容补充说明中，追加说明 `plugins.lock.json` 新增可选字段 `target`、`archive_sha256`（遵循既有“非空才写、树哈希规范不变”规则），以及 `registry v2` 版本条目可选追加 `targets` 字段（不改变 `checksum` 树哈希定义与 v2 必填规则，`verifyTransition` 在既有规则上追加对已有 target 的防篡改保护）。同步 `docs/ZILT.md` §4.7/§4.8 与 `docs/PLUGIN_API.md` 生成器说明段落（并在 `gen_plugin_api.zig` 中补充对应说明后重生成，保证 `check-plugin-api` 通过）。
- `website/guide/plugins.md` 简要补充通过 registry 安装预编译二进制插件的说明。

## Testing Decisions

### 测试原则
- 解包器安全规则通过**纯字节内存构造测试**验证（不依赖外部 zip 工具即可精确构造畸形字段、伪造路径名、构造 symlink mode、设置错误 CRC），直接断言错误名与解压后文件集合，不测内部指针。
- registry 解析/渲染/选择/target 防篡改走纯函数单测；端到端分发闭环通过真实 CLI 二进制 + 本地临时 registry + 真实编译出的 `vault` 二进制打包 zip 进行 Node 脚本级集成测试（不依赖外网，可用本地文件路径或 `127.0.0.1` 本地 HTTP 服务）。

### Seams 与用例

1. **Seam 1：安全 zip 解包纯函数 `parseZipEntries` Zig 单元测试**
   - 正例：
     - 构造 store（method 0）zip 包含 `zilt-plugin.json` 与 `bin/tool`（mode `0755`），解析成功、字节内容正确、`is_dir`/`mode` 正确；
     - 构造 deflate（method 8）zip：测试中用 `std.compress.flate` 压缩器或预先用 Node/Python/系统工具生成一段固定 raw deflate 测试向量嵌入测试常量，验证解压结果字节一致且 CRC32 校验通过；目录条目（以 `/` 结尾）正常处理；带 data descriptor 标志（flag `0x08`）的条目以中央目录尺寸为准解析成功。
   - 负例（全部断言返回声明的具体 error）：
     - Zip Slip：文件名 `../evil.txt`、`sub/../../evil.txt`、`/abs.txt`、`C:/win.txt`、`C:evil.txt`、含反斜杠 `a\\b.txt`、含空段 `a//b.txt`、含 `.` 段 `./a.txt` → 全部拒绝；
     - 符号链接条目（mode `0o120777`）与特殊设备文件 → 拒绝；
     - 加密条目（flag `0x1`）与不支持的 method（如 99）→ 拒绝；
     - 声明 `uncomp_size` 超限（>64 MiB）或累计超限 → 拒绝；
     - CRC32 不匹配 / 解压后字节数与声明不符（截断流） → 拒绝；
     - 重复文件路径条目 → 拒绝；
     - 损坏 EOCD/中央目录魔数、分卷磁盘号非 0 → 拒绝。

2. **Seam 2：registry targets 解析、渲染、选择与 verifyTransition 纯函数单测**
   - 合法 `targets`（单平台、`macos-universal`、多平台乱序）解析成功；渲染后再次 parse 语义一致；**不带 `targets` 的既有 v2 registry 样例渲染结果与改动前逐字节相等**（可直接用 `render` 对现有测试 fixture 渲染并断言不包含 `"targets"` 子串且既有断言全过）。
   - 非法 `target` 名、`sha256` 非 64 hex 或缺 `sha256:` 前缀、`tree_sha256` 格式错、重复 `target`、未知多余结构报错（按 spec 允许键白名单或明确字段校验，目标校验严格即可）→ `InvalidTargets`。
   - `selectTarget`：`windows-x64` 精确命中；macOS 上 `macos-arm64` 未声明时回退 `macos-universal`；全不命中返回 `null`。
   - `verifyTransition`：已有 target 改 `sha256` → 拒绝（`VersionTampered`）；删除已有 target → 拒绝；修改已有 target `url` → 拒绝；新增一个全新平台 target 并提高 `sequence`（或 sequence 不变）→ 通过。

3. **Seam 3：`plugin_lock` 可选字段兼容单测**
   - 旧 lock（无 `target`/`archive_sha256`）解析并 `render` 后**不输出**这两个键（逐字节向后兼容）；写入非空 `target`/`archive_sha256` 的 lock `render` 后重新 `parse` 能还原，且 `tree_sha256` 不变。

4. **Seam 4：端到端离线分发集成测试（新增 Node 脚本 `scripts/plugin-targets-e2e.mjs` 并接入 CI 插件检查步骤）**
   - 前提：`zig build` 已构建出 `zilt` CLI 和 `vault` 原生二进制（`zig-out/plugins/official/vault/bin/vault[.exe]`）。
   - 步骤（全部在系统临时目录进行，测试结束自动清理）：
     1. 准备一个虚拟源码插件目录（带 `git init` 提交或指向临时 git 仓库以便 `publish` 提取 `rev`——或者直接用 `vault` 源码目录复制一份不带原生大文件的目录初始化 git 仓库并提交）与包含**真实 `vault` 编译二进制**和 `zilt-plugin.json` 的分发根目录（模拟打包产物目录，把 `zilt-plugin.json` 放根、`bin/vault[.exe]` 放 `bin/`）；
     2. 用 Node 写一个小工具函数把该分发目录打成 **zip 文件**（使用 store method 0 即可，手工写本地文件头 + 中央目录 + EOCD 并在 Node 里算 CRC32，或调用系统 zip——用 Node 手写 ~40 行 store-zip 打包器最可靠零外部依赖，同时给二进制文件设置 Unix mode `0o100755` external_attr 以验证权限恢复）；
     3. 运行 `zilt plugin publish <src_dir> --registry=<tmp>/registry.json --target <当前平台 triple>=<zip路径>` 生成 v2 索引；断言生成的 JSON 中 `targets[0].sha256` 与 Node 独立计算的 zip sha256 完全一致；运行 `zilt plugin registry verify <registry.json>` 确认通过；
     4. 在另一个干净应用临时目录执行 `ZILT_PLUGIN_REGISTRY=<registry.json> zilt plugin add <插件名> --yes --json`（显式带 `--dir` 到临时应用 plugins 目录，不污染仓库根 `plugins/` 和仓库根 lock——先核实 `plugin add` 的 `--dir` 参数会同时改变 lock 路径还是只改目录：读 `plugin_cli.zig` 中 `lock_mod.default_path` 用法！**注意：前面 `writeLockEntry` 用的是 `lock_mod.default_path` 常量而不是基于 `o.dest_root` 的相对路径！这意味着如果在仓库根跑 `plugin add --dir <tmp>` 可能会改写仓库根的 `plugins.lock.json`！实现时必须仔细核实并规避：测试时以临时目录作为 `cwd` 运行 CLI（让 `lock_mod.default_path` 相对于临时 cwd 解析），或修正 lock 路径跟随 dest_root（不改既有行为时优先用临时 cwd 运行 CLI 验证）**）；
     5. 断言安装目录下出现了 `bin/vault`（或 `.exe`）且文件字节与真实编译产物一致；断言 `plugins.lock.json` 的 `tree_sha256` 与实际落盘目录重算值一致，并含 `target`/`archive_sha256` 字段；
     6. 运行 `zilt plugin verify` 断言通过；
     7. 负向测试 1：篡改 registry 中 `targets[0].sha256`（改为另一个合法 64hex 值）后在新目录 `plugin add` → 非零退出，报哈希不匹配，且未写入目标插件目录与 lock；
     8. 负向测试 2：构造一个含 `../evil.txt` 的恶意 zip（Node 手写 zip 时允许自定义文件名），正确更新 registry 中它的 `sha256`（证明即使 zip 哈希合法，Zip Slip 内容仍被解包器拒绝），执行 `plugin add` → 非零退出且临时目录外**没有出现 `evil.txt`**；
     9. 负向测试 3：平台不匹配回退验证——构造 `targets` 只含 `nonexistent-os-x64`（合法格式名如 `macos-x64` 在当前 Windows 上即不匹配）的版本，无可用 git repo（或保留 repo 验证回退）→ 验证回退 git 或明确报错行为符合 Spec；再用不带 `targets` 的普通 git 版本执行 `plugin add` → 正常 git 安装且 lock 不含 `target`/`archive_sha256`；
     10. `plugin info <name>` 输出包含 target 平台名。
   - 将 `node scripts/plugin-targets-e2e.mjs` 加入 CI 各桌面平台 `Plugin v2 checks` 步骤（放在 `zig build` 与基础测试之后）。

## Out of Scope

1. 构建 CI 自动交叉编译全平台插件二进制矩阵并自动上传 Release 的发布流水线搭建（本 Spec 提供离线 `publish --target` 工具与消费端安装闭环，发布者自行在 CI/本地生成 zip 后调用 `publish` 汇总）。
2. 压缩包内多平台二进制混装（同一个 zip 同时放 Windows/macOS/Linux 三套 exe）——每个 `target` 条目对应一个面向特定平台的包（`macos-universal` 为包含通用 Mach-O 或双架构入口的例外）。
3. `tar.gz` / `.tar.zst` / 7z 等非 zip 包格式支持（后续可按需扩展 `format` 字段，本期只支持 zip）。
4. 断点续传下载、多镜像并发测速下载（复用单次 HTTP fetch，超时与重试按宿主 HTTP 默认行为）。
5. 私有 registry 的认证下载令牌/签名 URL 管理（支持无需认证的公开 https 与内网 HTTP 链接即可）。

## Further Notes

- 本设计刻意保持了 `Version.checksum`（版本级源码树哈希）与 `plugin_lock.Plugin.tree_sha256`（安装落盘后工作树哈希）两个既有概念**原封不动**：`targets` 只是新增了一个独立的“下载来源与校验方式”，包完整性由 `target.sha256`（zip 字节 SHA-256）保证，落盘完整性依然由 `treeHashPath` 写入 `lock.tree_sha256` 并由现有 `plugin verify` 保护。这是满足 1.0 API 冻结契约的最小侵入路径。
- 对于 `publish` 生成带 `targets` 的版本条目，`checksum` 仍按源码目录正常生成填写，因此 `parse` 中“v2 条目必须有合法 `checksum`”的冻结规则无需放宽，进一步消除了规则分叉风险。
- **实施完成记录（已落地验证）**：
  - 安全解包器新增于 `src/tools/zip_unpack.zig`（纯字节 `parseZipEntries` + `writeEntriesToDir`），7 组正负单测（store/deflate 往返、13 种 Zip Slip 形态、符号链接/加密/method、大小/CRC/重复/分卷）全部通过；`plugin_lock` 与 `plugin_registry` 新增 targets 单测全部通过。
  - `plugin_cli.zig` 已实现 `targets` 安装（包 `sha256` 校验、安全解压、可回滚替换、权限确认与 diff、`lock` 非空写 `target`/`archive_sha256` 与实算 `tree_sha256`）、`plugin update` 的 targets 升级、`plugin add --target <triple>` 覆盖与 `--force`、离线 `publish --target` / `--target-url-prefix`、`info` 展示 targets 和 `verifyTransition` 防篡改。
  - 新增 `scripts/plugin-targets-e2e.mjs`（9 个端到端场景）在本地全部通过，且仓库原有 `plugin-registry-e2e.mjs` 全量通过（`ALL PASS`）；脚本已接入三端 CI 的 `Plugin v2 checks` 步骤；`PLUGIN_API.md`、`API_FREEZE.md`、`ZILT.md` 与插件指南已同步，三道文档治理门禁通过。
