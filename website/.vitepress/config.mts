import { defineConfig } from 'vitepress'

const repo = 'https://github.com/WindChenhy/zilt'

export default defineConfig({
  lang: 'zh-CN',
  title: 'Zilt',
  description: 'Zig + 系统 WebView 跨平台桌面与移动应用框架：极小体积、严格 ACL、差分回滚更新、MCP 可驱动。',
  base: '/zilt/',
  cleanUrls: true,
  lastUpdated: true,
  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/zilt/favicon.svg' }],
    ['meta', { name: 'theme-color', content: '#f7a41d' }],
  ],
  themeConfig: {
    logo: '/zilt/logo.svg',
    siteTitle: 'Zilt',
    nav: [
      { text: '首页', link: '/' },
      { text: '开发指南', link: '/guide/getting-started' },
      { text: '平台能力', link: '/guide/platform-matrix' },
      { text: '社区', link: '/community/' },
      {
        text: '资源',
        items: [
          { text: '下载 Release', link: `${repo}/releases/latest` },
          { text: '完整技术手册 ZILT.md', link: `${repo}/blob/main/docs/ZILT.md` },
          { text: '插件 API 参考', link: `${repo}/blob/main/docs/PLUGIN_API.md` },
          { text: '路线图 ROADMAP', link: `${repo}/blob/main/docs/ROADMAP.md` },
          { text: '安全策略 SECURITY', link: `${repo}/blob/main/SECURITY.md` },
        ],
      },
    ],
    sidebar: {
      '/guide/': [
        {
          text: '入门与核心',
          collapsed: false,
          items: [
            { text: '快速开始', link: '/guide/getting-started' },
            { text: '命令与前后端 IPC', link: '/guide/commands-ipc' },
            { text: '安全模型与权限 ACL', link: '/guide/security-acl' },
          ],
        },
        {
          text: '生态与发布',
          collapsed: false,
          items: [
            { text: '插件体系', link: '/guide/plugins' },
            { text: '打包、签名与自动更新', link: '/guide/packaging-updates' },
            { text: '平台能力矩阵与边界', link: '/guide/platform-matrix' },
          ],
        },
      ],
      '/community/': [
        {
          text: '社区',
          collapsed: false,
          items: [
            { text: '社区门户与参与指南', link: '/community/' },
            { text: '开发指南：快速开始', link: '/guide/getting-started' },
          ],
        },
      ],
    },
    socialLinks: [
      { icon: 'github', link: repo },
    ],
    search: {
      provider: 'local',
      options: {
        translations: {
          button: { buttonText: '搜索文档', buttonAriaLabel: '搜索文档' },
          modal: {
            noResultsText: '没有找到相关内容',
            resetButtonTitle: '清除查询',
            footer: { selectText: '选择', navigateText: '切换', closeText: '关闭' },
          },
        },
      },
    },
    editLink: {
      pattern: `${repo}/edit/main/website/:path`,
      text: '在 GitHub 上编辑此页',
    },
    lastUpdatedText: '最后更新',
    outline: { label: '本页目录' },
    docFooter: { prev: '上一页', next: '下一页' },
    darkModeSwitchLabel: '外观',
    sidebarMenuLabel: '菜单',
    returnToTopLabel: '回到顶部',
    footer: {
      message: '基于 MIT 许可证发布 · 托管于 GitHub Pages',
      copyright: 'Copyright © 2026 WindChenhy 与 Zilt 贡献者',
    },
  },
})
