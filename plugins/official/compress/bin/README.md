# `compress` 二进制目录说明

`compress` 是纯 Zig 编写的原生插件（源码位于 `../src/`），**不依赖 Node.js**。

- 执行 `zig build` 后，构建系统会把当前平台的可执行文件安装到 `zig-out/plugins/official/compress/bin/`（`compress.exe` / `compress`），并把 `zilt-plugin.json` 同步放在 `zig-out/plugins/official/compress/`。
- 本源码目录下的 `bin/` 不预置编译产物，仅保留本说明文件以保持目录结构清晰。
