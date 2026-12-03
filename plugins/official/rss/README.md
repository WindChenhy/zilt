# rss（Zilt 官方插件）

RSS 2.0 / Atom 拉取参考插件，零外部依赖。网络访问仅经反向 `zilt/http`
（manifest 声明 `https://**`，仅接受 https URL）。

## 命令

- `fetchFeed({ url, maxItems? })` → `{ title, description, items: [{ title, link, description, publishedAt? }] }`

`maxItems` 默认 20、上限 50；解析器支持 RSS 2.0 `<channel><item>` 与
Atom `<feed><entry>`，处理 XML 实体与 CDATA，并去除描述中的 HTML 标签。
