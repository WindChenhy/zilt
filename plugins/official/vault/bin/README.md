# `vault` 二进制目录说明

`vault` 是纯 Zig 编写的原生插件（源码位于 `../src/`），**不依赖 Node.js**。

- 执行 `zig build` 后，构建系统会把当前平台的可执行文件安装到 `zig-out/plugins/official/vault/bin/`（`vault.exe` / `vault`），并把 `zilt-plugin.json` 同步放在 `zig-out/plugins/official/vault/`。
- 因此在应用中加载官方 Zig 插件时，请使用 `zig-out/plugins/official/vault` 作为插件路径（或在打包时将上述产物目录复制到应用插件目录）。
- 本源码目录下的 `bin/` 不预置编译产物，仅保留本说明文件以保持目录结构清晰。
