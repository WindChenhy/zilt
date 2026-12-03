# backup（Zilt 官方插件）

appData 文件 JSON 归档参考插件。全部文件访问经反向 `zilt/fs`（manifest 仅声明
`appData/**`）；路径必须是 appData 下的相对路径，绝对路径、`..`、反斜杠、盘符/UNC
与 NUL 一律拒绝。

## 命令

- `createBackup({ paths, name? })` → `{ path, files, bytes }`
  - 最多 128 个文件；逐文件经 `zilt/fs` 读取后写 `appData/backups/<safe-name>.json`
  - 归档结构：`{ version: 1, createdAt, files: [{ path, data_b64 }] }`
- `listBackups()` → `{ backups: [{ path, bytes }] }`
