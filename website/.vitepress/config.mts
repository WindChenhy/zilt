import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { defineConfig, type DefaultTheme } from 'vitepress'

const repo = 'https://github.com/WindChenhy/zilt'

interface LocaleTexts {
  home: string
  guide: string
  platform: string
  community: string
  resources: string
  resRelease: string
  resManual: string
  resPluginApi: string
  resRoadmap: string
  resSecurity: string
  groupCore: string
  groupEco: string
  groupReference: string
  groupTutorials: string
  groupHowto: string
  groupConcepts: string
  groupTroubleshooting: string
  tutorialsOverview: string
  tutorialNotes: string
  tutorialReact: string
  testingDebugging: string
  performance: string
  integrationPatterns: string
  learningPath: string
  firstApp: string
  cheatsheet: string
  faq: string
  gettingStarted: string
  commandsIpc: string
  securityAcl: string
  plugins: string
  pluginAuthoring: string
  officialPlugins: string
  packaging: string
  groupDesktop: string
  windowsWebviews: string
  dataNetwork: string
  menusTray: string
  mobileMcp: string
  groupDesktop: string
  windowsWebviews: string
  dataNetwork: string
  menusTray: string
  mobileMcp: string
  platformMatrix: string
  communityHome: string
  communityGroup: string
  englishNote: string // suffix marking links to English pages
  editLinkText: string
  lastUpdatedText: string
  outlineLabel: string
  prev: string
  next: string
  darkMode: string
  sidebarMenu: string
  returnTop: string
  langMenuLabel: string
  searchButton: string
  footerMsg: string
}

interface LocaleSpec {
  label: string
  lang: string
  desc: string
  texts: LocaleTexts
}

const enShared: Partial<LocaleTexts> = {
  resRelease: 'Download Release',
  resManual: 'Full Technical Manual (ZILT.md)',
  resPluginApi: 'Plugin API Reference',
  resRoadmap: 'Roadmap',
  resSecurity: 'Security Policy',
  commandsIpc: 'Commands & IPC',
  securityAcl: 'Security & ACL',
  plugins: 'Plugins',
  packaging: 'Packaging & Updates',
  groupDesktop: 'Windows & System APIs',
  windowsWebviews: 'Windows & WebViews',
  dataNetwork: 'Data, Files & Network',
  menusTray: 'Tray, Menus & Hotkeys',
  mobileMcp: 'Mobile, MCP & Debugging',
  englishNote: '(English)',
}

const specs: Record<string, LocaleSpec> = {
  root: {
    label: '简体中文',
    lang: 'zh-CN',
    full: true,
    desc: 'Zig + 系统 WebView 跨平台桌面与移动应用框架：极小体积、严格 ACL、差分回滚更新、MCP 可驱动。',
    texts: {
      home: '首页', guide: '开发指南', platform: '平台能力', community: '社区', resources: '资源',
      resRelease: '下载 Release', resManual: '完整技术手册 ZILT.md', resPluginApi: '插件 API 参考', resRoadmap: '路线图 ROADMAP', resSecurity: '安全策略 SECURITY',
      groupCore: '入门与核心', groupEco: '生态与发布',
      gettingStarted: '快速开始', commandsIpc: '命令与前后端 IPC', securityAcl: '安全模型与权限 ACL',
      plugins: '插件体系', packaging: '打包、签名与自动更新', platformMatrix: '平台能力矩阵与边界',
      communityHome: '社区门户与参与指南', communityGroup: '社区', englishNote: '（英文）',
      editLinkText: '在 GitHub 上编辑此页', lastUpdatedText: '最后更新', outlineLabel: '本页目录',
      prev: '上一页', next: '下一页', darkMode: '外观', sidebarMenu: '菜单', returnTop: '回到顶部',
      langMenuLabel: '语言', searchButton: '搜索文档',
      footerMsg: '基于 MIT 许可证发布 · 托管于 GitHub Pages',
    },
  },
  en: {
    label: 'English', lang: 'en', full: true,
    desc: 'Zig + system WebView cross-platform desktop & mobile framework: tiny binaries, strict ACL, delta updates with rollback, MCP-ready.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Home', guide: 'Guide', platform: 'Platforms', community: 'Community', resources: 'Resources',
      groupCore: 'Getting Started & Core', groupEco: 'Ecosystem & Release',
      platformMatrix: 'Platform Matrix & Boundaries',
      communityHome: 'Community Hub & Guidelines', communityGroup: 'Community',
      editLinkText: 'Edit this page on GitHub', lastUpdatedText: 'Last updated', outlineLabel: 'On this page',
      prev: 'Previous page', next: 'Next page', darkMode: 'Appearance', sidebarMenu: 'Menu', returnTop: 'Back to top',
      langMenuLabel: 'Languages', searchButton: 'Search docs',
      footerMsg: 'Released under the MIT License · Hosted on GitHub Pages',
    },
  },
  'zh-tw': {
    label: '繁體中文', lang: 'zh-TW', full: true,
    desc: 'Zig + 系統 WebView 跨平台桌面與行動應用框架：極小體積、嚴格 ACL、差分回滾更新、MCP 可驅動。',
    texts: {
      home: '首頁', guide: '開發指南', platform: '平台能力', community: '社群', resources: '資源',
      resRelease: '下載 Release', resManual: '完整技術手冊 ZILT.md', resPluginApi: '外掛 API 參考', resRoadmap: '藍圖 ROADMAP', resSecurity: '安全策略 SECURITY',
      groupCore: '入門與核心', groupEco: '生態與發佈',
      gettingStarted: '快速開始', commandsIpc: '命令與前後端 IPC', securityAcl: '安全模型與權限 ACL',
      plugins: '外掛體系', packaging: '打包、簽名與自動更新', platformMatrix: '平台能力矩陣與邊界',
      communityHome: '社群入口與參與指南', communityGroup: '社群', englishNote: '（英文）',
      editLinkText: '在 GitHub 上編輯此頁', lastUpdatedText: '最後更新', outlineLabel: '本頁目錄',
      prev: '上一頁', next: '下一頁', darkMode: '外觀', sidebarMenu: '選單', returnTop: '回到頂部',
      langMenuLabel: '語言', searchButton: '搜尋文件',
      footerMsg: '以 MIT 授權條款發佈 · 託管於 GitHub Pages',
    },
  },
  ja: {
    label: '日本語', lang: 'ja', full: true,
    desc: 'Zig + システム WebView クロスプラットフォームフレームワーク：極小サイズ、厳密な ACL、差分更新とロールバック。',
    texts: {
      ...enShared as LocaleTexts,
      home: 'ホーム', guide: '開発ガイド', platform: '対応環境', community: 'コミュニティ', resources: 'リソース',
      resRelease: 'Release をダウンロード', resManual: '完全マニュアル（ZILT.md）', resPluginApi: 'プラグイン API リファレンス', resRoadmap: 'ロードマップ', resSecurity: 'セキュリティポリシー',
      groupCore: '入門と基礎', groupEco: 'エコシステムと公開',
      gettingStarted: 'クイックスタート', commandsIpc: 'コマンドと IPC', securityAcl: 'セキュリティと ACL',
      plugins: 'プラグイン', packaging: 'パッケージングと更新', platformMatrix: 'プラットフォーム能力と制限',
      communityHome: 'コミュニティガイド', communityGroup: 'コミュニティ', englishNote: '（英語）',
      editLinkText: 'GitHub でこのページを編集', lastUpdatedText: '最終更新', outlineLabel: 'このページの内容',
      prev: '前のページ', next: '次のページ', darkMode: 'テーマ', sidebarMenu: 'メニュー', returnTop: 'トップへ戻る',
      langMenuLabel: '言語', searchButton: 'ドキュメントを検索',
      footerMsg: 'MIT ライセンスで公開 · GitHub Pages でホスト',
    },
  },
  ko: {
    label: '한국어', lang: 'ko', full: false,
    desc: 'Zig + 시스템 WebView 프레임워크: 초소형 바이너리, 엄격한 ACL, 델타 업데이트와 롤백.',
    texts: {
      ...enShared as LocaleTexts,
      home: '홈', guide: '개발 가이드', platform: '플랫폼', community: '커뮤니티', resources: '자료',
      resRelease: 'Release 다운로드', resManual: '전체 기술 매뉴얼 (ZILT.md)', resPluginApi: '플러그인 API 참고서', resRoadmap: '로드맵', resSecurity: '보안 정책',
      groupCore: '입문과 핵심', groupEco: '생태계와 배포',
      gettingStarted: '빠른 시작', platformMatrix: '플랫폼 지원 현황과 한계',
      communityHome: '커뮤니티 가이드', communityGroup: '커뮤니티',
      editLinkText: 'GitHub에서 이 페이지 수정', lastUpdatedText: '마지막 업데이트', outlineLabel: '목차',
      prev: '이전', next: '다음', darkMode: '테마', sidebarMenu: '메뉴', returnTop: '맨 위로',
      langMenuLabel: '언어', searchButton: '문서 검색',
      footerMsg: 'MIT 라이선스 · GitHub Pages 호스팅',
    },
  },
  es: {
    label: 'Español', lang: 'es', full: false,
    desc: 'Framework Zig + WebView del sistema: binarios diminutos, ACL estrictas y actualizaciones delta con reversión.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Inicio', guide: 'Guía', platform: 'Plataformas', community: 'Comunidad', resources: 'Recursos',
      resRelease: 'Descargar Release', resManual: 'Manual técnico completo (ZILT.md)', resPluginApi: 'Referencia de API de plugins', resRoadmap: 'Hoja de ruta', resSecurity: 'Política de seguridad',
      groupCore: 'Primeros pasos y base', groupEco: 'Ecosistema y publicación',
      gettingStarted: 'Guía de inicio', platformMatrix: 'Matriz de plataformas y límites',
      communityHome: 'Comunidad y participación', communityGroup: 'Comunidad',
      editLinkText: 'Editar esta página en GitHub', lastUpdatedText: 'Última actualización', outlineLabel: 'En esta página',
      prev: 'Anterior', next: 'Siguiente', darkMode: 'Apariencia', sidebarMenu: 'Menú', returnTop: 'Volver arriba',
      langMenuLabel: 'Idiomas', searchButton: 'Buscar en la documentación',
      footerMsg: 'Publicado bajo licencia MIT · Alojado en GitHub Pages',
    },
  },
  fr: {
    label: 'Français', lang: 'fr', full: false,
    desc: 'Framework Zig + WebView système : binaires minuscules, ACL strictes et mises à jour différentielles avec rollback.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Accueil', guide: 'Guide', platform: 'Plateformes', community: 'Communauté', resources: 'Ressources',
      resRelease: 'Télécharger les Releases', resManual: 'Manuel technique complet (ZILT.md)', resPluginApi: 'Référence de l’API des plugins', resRoadmap: 'Feuille de route', resSecurity: 'Politique de sécurité',
      groupCore: 'Débuter et bases', groupEco: 'Écosystème et publication',
      gettingStarted: 'Démarrage rapide', platformMatrix: 'Matrice des plateformes et limites',
      communityHome: 'Communauté et participation', communityGroup: 'Communauté',
      editLinkText: 'Modifier cette page sur GitHub', lastUpdatedText: 'Dernière mise à jour', outlineLabel: 'Sur cette page',
      prev: 'Précédent', next: 'Suivant', darkMode: 'Apparence', sidebarMenu: 'Menu', returnTop: 'Haut de page',
      langMenuLabel: 'Langues', searchButton: 'Rechercher',
      footerMsg: 'Publié sous licence MIT · Hébergé sur GitHub Pages',
    },
  },
  de: {
    label: 'Deutsch', lang: 'de', full: false,
    desc: 'Zig + System-WebView Framework: winzige Binärdateien, strikte ACLs und Delta-Updates mit Rollback.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Startseite', guide: 'Anleitung', platform: 'Plattformen', community: 'Community', resources: 'Ressourcen',
      resRelease: 'Releases herunterladen', resManual: 'Vollständiges Handbuch (ZILT.md)', resPluginApi: 'Plugin-API-Referenz', resRoadmap: 'Roadmap', resSecurity: 'Sicherheitsrichtlinie',
      groupCore: 'Einstieg und Grundlagen', groupEco: 'Ökosystem und Veröffentlichung',
      gettingStarted: 'Schnellstart', platformMatrix: 'Plattform-Matrix und Grenzen',
      communityHome: 'Community und Mitmachen', communityGroup: 'Community',
      editLinkText: 'Diese Seite auf GitHub bearbeiten', lastUpdatedText: 'Zuletzt aktualisiert', outlineLabel: 'Auf dieser Seite',
      prev: 'Zurück', next: 'Weiter', darkMode: 'Darstellung', sidebarMenu: 'Menü', returnTop: 'Nach oben',
      langMenuLabel: 'Sprachen', searchButton: 'Dokumentation durchsuchen',
      footerMsg: 'Veröffentlicht unter MIT-Lizenz · Gehostet auf GitHub Pages',
    },
  },
  pt: {
    label: 'Português (BR)', lang: 'pt-BR', full: false,
    desc: 'Framework Zig + WebView do sistema: binários minúsculos, ACL rigorosa e atualizações delta com reversão.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Início', guide: 'Guia', platform: 'Plataformas', community: 'Comunidade', resources: 'Recursos',
      resRelease: 'Baixar Releases', resManual: 'Manual técnico completo (ZILT.md)', resPluginApi: 'Referência da API de plugins', resRoadmap: 'Roteiro', resSecurity: 'Política de segurança',
      groupCore: 'Primeiros passos e base', groupEco: 'Ecossistema e publicação',
      gettingStarted: 'Começo rápido', platformMatrix: 'Matriz de plataformas e limites',
      communityHome: 'Comunidade e participação', communityGroup: 'Comunidade',
      editLinkText: 'Editar esta página no GitHub', lastUpdatedText: 'Última atualização', outlineLabel: 'Nesta página',
      prev: 'Anterior', next: 'Próxima', darkMode: 'Aparência', sidebarMenu: 'Menu', returnTop: 'Voltar ao topo',
      langMenuLabel: 'Idiomas', searchButton: 'Pesquisar documentação',
      footerMsg: 'Publicado sob licença MIT · Hospedado no GitHub Pages',
    },
  },
  ru: {
    label: 'Русский', lang: 'ru', full: false,
    desc: 'Фреймворк Zig + системный WebView: крошечные бинарники, строгий ACL и дельта-обновления с откатом.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Главная', guide: 'Руководство', platform: 'Платформы', community: 'Сообщество', resources: 'Ресурсы',
      resRelease: 'Скачать Release', resManual: 'Полный технический справочник (ZILT.md)', resPluginApi: 'Справочник API плагинов', resRoadmap: 'Дорожная карта', resSecurity: 'Политика безопасности',
      groupCore: 'Начало работы и основы', groupEco: 'Экосистема и выпуск',
      gettingStarted: 'Быстрый старт', platformMatrix: 'Матрица платформ и ограничения',
      communityHome: 'Сообщество и участие', communityGroup: 'Сообщество',
      editLinkText: 'Редактировать на GitHub', lastUpdatedText: 'Последнее обновление', outlineLabel: 'На этой странице',
      prev: 'Назад', next: 'Вперёд', darkMode: 'Тема', sidebarMenu: 'Меню', returnTop: 'Наверх',
      langMenuLabel: 'Языки', searchButton: 'Поиск по документации',
      footerMsg: 'Распространяется по лицензии MIT · Размещено на GitHub Pages',
    },
  },
  id: {
    label: 'Bahasa Indonesia', lang: 'id', full: false,
    desc: 'Kerangka Zig + WebView sistem: biner ringkas, ACL ketat, dan pembaruan delta dengan rollback.',
    texts: {
      ...enShared as LocaleTexts,
      home: 'Beranda', guide: 'Panduan', platform: 'Platform', community: 'Komunitas', resources: 'Sumber Daya',
      resRelease: 'Unduh Release', resManual: 'Manual teknis lengkap (ZILT.md)', resPluginApi: 'Referensi API plugin', resRoadmap: 'Peta jalan', resSecurity: 'Kebijakan keamanan',
      groupCore: 'Awal dan dasar', groupEco: 'Ekosistem dan rilis',
      gettingStarted: 'Mulai cepat', platformMatrix: 'Matriks platform dan batasan',
      communityHome: 'Komunitas dan partisipasi', communityGroup: 'Komunitas',
      editLinkText: 'Sunting halaman ini di GitHub', lastUpdatedText: 'Terakhir diperbarui', outlineLabel: 'Di halaman ini',
      prev: 'Sebelumnya', next: 'Berikutnya', darkMode: 'Tampilan', sidebarMenu: 'Menu', returnTop: 'Kembali ke atas',
      langMenuLabel: 'Bahasa', searchButton: 'Cari dokumentasi',
      footerMsg: 'Dirilis dengan lisensi MIT · Dihosting di GitHub Pages',
    },
  },
}


const advancedTitles: Record<string, Partial<Pick<LocaleTexts, 'commandsIpc' | 'securityAcl' | 'plugins' | 'packaging'>>> = {
  ko: { commandsIpc: '명령어와 IPC', securityAcl: '보안과 ACL', plugins: '플러그인', packaging: '패키징과 업데이트' },
  es: { commandsIpc: 'Comandos e IPC', securityAcl: 'Seguridad y ACL', plugins: 'Plugins', packaging: 'Empaquetado y actualizaciones' },
  fr: { commandsIpc: 'Commandes et IPC', securityAcl: 'Sécurité et ACL', plugins: 'Plugins', packaging: 'Packaging et mises à jour' },
  de: { commandsIpc: 'Befehle und IPC', securityAcl: 'Sicherheit und ACL', plugins: 'Plugins', packaging: 'Paketierung und Updates' },
  pt: { commandsIpc: 'Comandos e IPC', securityAcl: 'Segurança e ACL', plugins: 'Plugins', packaging: 'Empacotamento e atualizações' },
  ru: { commandsIpc: 'Команды и IPC', securityAcl: 'Безопасность и ACL', plugins: 'Плагины', packaging: 'Упаковка и обновления' },
  id: { commandsIpc: 'Perintah dan IPC', securityAcl: 'Keamanan dan ACL', plugins: 'Plugin', packaging: 'Pengemasan dan pembaruan' },
}
for (const [k, overrides] of Object.entries(advancedTitles)) {
  Object.assign(specs[k].texts, overrides)
}


const extraSidebarTitles: Record<string, Partial<LocaleTexts>> = {
  root: {
    groupDesktop: '窗口与系统能力',
    windowsWebviews: '多窗口与子 WebView',
    dataNetwork: '数据存储、文件与网络',
    menusTray: '托盘、菜单、快捷键与深链接',
    mobileMcp: '移动端、MCP 与调试',
  },
  en: {
    groupDesktop: 'Windows & System APIs',
    windowsWebviews: 'Windows & WebViews',
    dataNetwork: 'Data, Storage, Files & Network',
    menusTray: 'Tray, Menus, Hotkeys & Deep Links',
    mobileMcp: 'Mobile, MCP & Debugging',
  },
  'zh-tw': {
    groupDesktop: '視窗與系統能力',
    windowsWebviews: '多視窗與子 WebView',
    dataNetwork: '資料儲存、檔案與網路',
    menusTray: '托盤、選單、快速鍵與深連結',
    mobileMcp: '行動端、MCP 與偵錯',
  },
  ja: {
    groupDesktop: 'ウィンドウとシステム機能',
    windowsWebviews: 'マルチウィンドウと子 WebView',
    dataNetwork: 'データ保存・ファイル・ネットワーク',
    menusTray: 'トレイ・メニュー・ホットキー・ディープリンク',
    mobileMcp: 'モバイル・MCP・デバッグ',
  },
  ko: {
    groupDesktop: '창과 시스템 기능',
    windowsWebviews: '다중 창과 하위 WebView',
    dataNetwork: '데이터 저장·파일·네트워크',
    menusTray: '트레이·메뉴·단축키·딥링크',
    mobileMcp: '모바일·MCP·디버깅',
  },
  es: {
    groupDesktop: 'Ventanas y APIs del sistema',
    windowsWebviews: 'Multi-ventana y sub-WebViews',
    dataNetwork: 'Datos, archivos y red',
    menusTray: 'Bandeja, menús, atajos y enlaces profundos',
    mobileMcp: 'Móvil, MCP y depuración',
  },
  fr: {
    groupDesktop: 'Fenêtres et API système',
    windowsWebviews: 'Multi-fenêtres et sous-WebViews',
    dataNetwork: 'Données, fichiers et réseau',
    menusTray: 'Barre d’état, menus, raccourcis et liens profonds',
    mobileMcp: 'Mobile, MCP et débogage',
  },
  de: {
    groupDesktop: 'Fenster und System-APIs',
    windowsWebviews: 'Multi-Fenster und Sub-WebViews',
    dataNetwork: 'Daten, Dateien und Netzwerk',
    menusTray: 'Tray, Menüs, Hotkeys und Deep Links',
    mobileMcp: 'Mobil, MCP und Debugging',
  },
  pt: {
    groupDesktop: 'Janelas e APIs do sistema',
    windowsWebviews: 'Multi-janela e sub-WebViews',
    dataNetwork: 'Dados, arquivos e rede',
    menusTray: 'Bandeja, menus, atalhos e links profundos',
    mobileMcp: 'Mobile, MCP e depuração',
  },
  ru: {
    groupDesktop: 'Окна и системные API',
    windowsWebviews: 'Мультиоконность и дочерние WebView',
    dataNetwork: 'Данные, файлы и сеть',
    menusTray: 'Трей, меню, горячие клавиши и ссылки',
    mobileMcp: 'Мобильная разработка, MCP и отладка',
  },
  id: {
    groupDesktop: 'Jendela dan API Sistem',
    windowsWebviews: 'Multi-jendela dan Sub-WebView',
    dataNetwork: 'Data, file, dan jaringan',
    menusTray: 'Baki sistem, menu, pintasan, dan tautan dalam',
    mobileMcp: 'Seluler, MCP, dan debugging',
  },
}
for (const [k, overrides] of Object.entries(extraSidebarTitles)) {
  Object.assign(specs[k].texts, overrides)
}

const newDocTitles: Record<string, Partial<LocaleTexts>> = {
  root: {
    groupReference: '速查与排错',
    learningPath: '学习路径与核心概念',
    firstApp: '实战教程：第一个完整应用',
    cheatsheet: 'API 速查与配置手册',
    faq: '常见问题与故障排查',
  },
  en: {
    groupReference: 'Reference & Help',
    learningPath: 'Learning Path & Core Concepts',
    firstApp: 'Tutorial: Your First Complete App',
    cheatsheet: 'API & Config Cheatsheet',
    faq: 'FAQ & Troubleshooting',
  },
  'zh-tw': {
    groupReference: '速查與排錯',
    learningPath: '學習路徑與核心概念',
    firstApp: '實戰教學：第一個完整應用',
    cheatsheet: 'API 速查與設定手冊',
    faq: '常見問題與疑難排解',
  },
  ja: {
    groupReference: 'リファレンスとヘルプ',
    learningPath: '学習ロードマップと基本概念',
    firstApp: '実践チュートリアル：最初の完全なアプリ',
    cheatsheet: 'API・設定チートシート',
    faq: 'FAQ・トラブルシューティング',
  },
  ko: {
    groupReference: '참고 및 도움말',
    learningPath: '학습 경로와 핵심 개념',
    firstApp: '실전 튜토리얼: 첫 번째 완성 앱',
    cheatsheet: 'API 및 설정 치트시트',
    faq: 'FAQ 및 문제 해결',
  },
  es: {
    groupReference: 'Referencia y ayuda',
    learningPath: 'Ruta de aprendizaje y conceptos clave',
    firstApp: 'Tutorial: tu primera aplicación completa',
    cheatsheet: 'Chuleta de API y configuración',
    faq: 'Preguntas frecuentes y solución de problemas',
  },
  fr: {
    groupReference: 'Référence et aide',
    learningPath: 'Parcours d’apprentissage et concepts clés',
    firstApp: 'Tutoriel : votre première application complète',
    cheatsheet: 'Aide-mémoire API et configuration',
    faq: 'FAQ et dépannage',
  },
  de: {
    groupReference: 'Referenz und Hilfe',
    learningPath: 'Lernpfad und Kernkonzepte',
    firstApp: 'Tutorial: Ihre erste vollständige App',
    cheatsheet: 'API- und Konfigurations-Cheatsheet',
    faq: 'FAQ und Fehlerbehebung',
  },
  pt: {
    groupReference: 'Referência e ajuda',
    learningPath: 'Trilha de aprendizado e conceitos essenciais',
    firstApp: 'Tutorial: seu primeiro aplicativo completo',
    cheatsheet: 'Guia rápido de API e configuração',
    faq: 'Perguntas frequentes e solução de problemas',
  },
  ru: {
    groupReference: 'Справка и помощь',
    learningPath: 'Путь обучения и ключевые концепции',
    firstApp: 'Руководство: первое полноценное приложение',
    cheatsheet: 'Шпаргалка по API и конфигурации',
    faq: 'ЧаВо и устранение неполадок',
  },
  id: {
    groupReference: 'Referensi dan bantuan',
    learningPath: 'Jalur belajar dan konsep inti',
    firstApp: 'Tutorial: aplikasi lengkap pertama Anda',
    cheatsheet: 'Lembar ringkas API dan konfigurasi',
    faq: 'FAQ dan pemecahan masalah',
  },
}
for (const [k, overrides] of Object.entries(newDocTitles)) {
  Object.assign(specs[k].texts, overrides)
}

// Wails 式信息架构：快速入门 / 教程 / 操作指南 / 核心概念 / API 参考 / 故障排除
const tutorialDocTitles: Record<string, Partial<LocaleTexts>> = {
  root: {
    groupCore: '快速入门',
    groupTutorials: '教程',
    groupHowto: '操作指南',
    groupConcepts: '核心概念',
    groupReference: 'API 参考',
    groupTroubleshooting: '故障排除',
    tutorialsOverview: '教程总览',
    tutorialNotes: '笔记应用（Vanilla 模板）',
    tutorialReact: '待办清单（React + TypeScript 模板）',
    testingDebugging: '测试、日志与调试',
    performance: '性能优化',
    integrationPatterns: '集成模式（SQLite / HTTP / Sidecar）',
    pluginAuthoring: '制作与导入插件',
    officialPlugins: '官方插件目录',
    firstApp: '待办清单（Vanilla 模板）',
  },
  en: {
    groupCore: 'Quick Start',
    groupTutorials: 'Tutorials',
    groupHowto: 'How-to Guides',
    groupConcepts: 'Core Concepts',
    groupReference: 'API Reference',
    groupTroubleshooting: 'Troubleshooting',
    tutorialsOverview: 'Tutorials Overview',
    tutorialNotes: 'Notes App (Vanilla Template)',
    tutorialReact: 'Todo List (React + TypeScript Template)',
    testingDebugging: 'Testing, Logging & Debugging',
    performance: 'Performance',
    integrationPatterns: 'Integration Patterns (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Authoring & Importing Plugins',
    officialPlugins: 'Official Plugins Catalog',
    firstApp: 'Todo List (Vanilla Template)',
  },
  'zh-tw': {
    groupCore: '快速入門',
    groupTutorials: '教學',
    groupHowto: '操作指南',
    groupConcepts: '核心概念',
    groupReference: 'API 參考',
    groupTroubleshooting: '疑難排解',
    tutorialsOverview: '教學總覽',
    tutorialNotes: '筆記應用（Vanilla 範本）',
    tutorialReact: '待辦清單（React + TypeScript 範本）',
    testingDebugging: '測試、日誌與除錯',
    performance: '效能最佳化',
    integrationPatterns: '整合模式（SQLite / HTTP / Sidecar）',
    pluginAuthoring: '製作與匯入外掛',
    officialPlugins: '官方外掛目錄',
    firstApp: '待辦清單（Vanilla 範本）',
  },
  ja: {
    groupCore: 'クイックスタート',
    groupTutorials: 'チュートリアル',
    groupHowto: 'ハウツーガイド',
    groupConcepts: '基本概念',
    groupReference: 'API リファレンス',
    groupTroubleshooting: 'トラブルシューティング',
    tutorialsOverview: 'チュートリアル一覧',
    tutorialNotes: 'ノートアプリ（Vanilla テンプレート）',
    tutorialReact: 'TODO リスト（React + TypeScript テンプレート）',
    testingDebugging: 'テスト・ログ・デバッグ',
    performance: 'パフォーマンス最適化',
    integrationPatterns: '統合パターン（SQLite / HTTP / Sidecar）',
    pluginAuthoring: 'プラグインの作成と導入',
    officialPlugins: '公式プラグイン一覧',
    firstApp: 'TODO リスト（Vanilla テンプレート）',
  },
  ko: {
    groupCore: '빠른 시작',
    groupTutorials: '튜토리얼',
    groupHowto: '사용 가이드',
    groupConcepts: '핵심 개념',
    groupReference: 'API 참고',
    groupTroubleshooting: '문제 해결',
    tutorialsOverview: '튜토리얼 개요',
    tutorialNotes: '노트 앱 (Vanilla 템플릿)',
    tutorialReact: 'TODO 목록 (React + TypeScript 템플릿)',
    testingDebugging: '테스트, 로그 및 디버깅',
    performance: '성능 최적화',
    integrationPatterns: '통합 패턴 (SQLite / HTTP / Sidecar)',
    pluginAuthoring: '플러그인 제작 및 가져오기',
    officialPlugins: '공식 플러그인 목록',
    firstApp: 'TODO 목록 (Vanilla 템플릿)',
  },
  es: {
    groupCore: 'Inicio rápido',
    groupTutorials: 'Tutoriales',
    groupHowto: 'Guías prácticas',
    groupConcepts: 'Conceptos clave',
    groupReference: 'Referencia de API',
    groupTroubleshooting: 'Solución de problemas',
    tutorialsOverview: 'Resumen de tutoriales',
    tutorialNotes: 'App de notas (plantilla Vanilla)',
    tutorialReact: 'Lista de tareas (plantilla React + TypeScript)',
    testingDebugging: 'Pruebas, registros y depuración',
    performance: 'Optimización del rendimiento',
    integrationPatterns: 'Patrones de integración (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Crear e importar plugins',
    officialPlugins: 'Catálogo de plugins oficiales',
    firstApp: 'Lista de tareas (plantilla Vanilla)',
  },
  fr: {
    groupCore: 'Démarrage rapide',
    groupTutorials: 'Tutoriels',
    groupHowto: 'Guides pratiques',
    groupConcepts: 'Concepts clés',
    groupReference: 'Référence API',
    groupTroubleshooting: 'Dépannage',
    tutorialsOverview: 'Aperçu des tutoriels',
    tutorialNotes: 'Application de notes (modèle Vanilla)',
    tutorialReact: 'Liste de tâches (modèle React + TypeScript)',
    testingDebugging: 'Tests, journaux et débogage',
    performance: 'Optimisation des performances',
    integrationPatterns: 'Modèles d’intégration (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Créer et importer des plugins',
    officialPlugins: 'Catalogue des plugins officiels',
    firstApp: 'Liste de tâches (modèle Vanilla)',
  },
  de: {
    groupCore: 'Schnellstart',
    groupTutorials: 'Tutorials',
    groupHowto: 'Praxis-Guides',
    groupConcepts: 'Kernkonzepte',
    groupReference: 'API-Referenz',
    groupTroubleshooting: 'Fehlerbehebung',
    tutorialsOverview: 'Tutorial-Übersicht',
    tutorialNotes: 'Notizen-App (Vanilla-Vorlage)',
    tutorialReact: 'Aufgabenliste (React + TypeScript-Vorlage)',
    testingDebugging: 'Tests, Logging und Debugging',
    performance: 'Leistungsoptimierung',
    integrationPatterns: 'Integrationsmuster (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Plugins erstellen und importieren',
    officialPlugins: 'Offizielle Plugin-Übersicht',
    firstApp: 'Aufgabenliste (Vanilla-Vorlage)',
  },
  pt: {
    groupCore: 'Início rápido',
    groupTutorials: 'Tutoriais',
    groupHowto: 'Guias práticos',
    groupConcepts: 'Conceitos essenciais',
    groupReference: 'Referência da API',
    groupTroubleshooting: 'Solução de problemas',
    tutorialsOverview: 'Visão geral dos tutoriais',
    tutorialNotes: 'App de notas (modelo Vanilla)',
    tutorialReact: 'Lista de tarefas (modelo React + TypeScript)',
    testingDebugging: 'Testes, logs e depuração',
    performance: 'Otimização de desempenho',
    integrationPatterns: 'Padrões de integração (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Criar e importar plugins',
    officialPlugins: 'Catálogo de plugins oficiais',
    firstApp: 'Lista de tarefas (modelo Vanilla)',
  },
  ru: {
    groupCore: 'Быстрый старт',
    groupTutorials: 'Руководства',
    groupHowto: 'Практические руководства',
    groupConcepts: 'Ключевые концепции',
    groupReference: 'Справочник API',
    groupTroubleshooting: 'Устранение неполадок',
    tutorialsOverview: 'Обзор руководств',
    tutorialNotes: 'Приложение заметок (шаблон Vanilla)',
    tutorialReact: 'Список дел (шаблон React + TypeScript)',
    testingDebugging: 'Тестирование, логи и отладка',
    performance: 'Оптимизация производительности',
    integrationPatterns: 'Шаблоны интеграции (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Создание и импорт плагинов',
    officialPlugins: 'Каталог официальных плагинов',
    firstApp: 'Список дел (шаблон Vanilla)',
  },
  id: {
    groupCore: 'Mulai cepat',
    groupTutorials: 'Tutorial',
    groupHowto: 'Panduan praktis',
    groupConcepts: 'Konsep inti',
    groupReference: 'Referensi API',
    groupTroubleshooting: 'Pemecahan masalah',
    tutorialsOverview: 'Ikhtisar tutorial',
    tutorialNotes: 'Aplikasi catatan (template Vanilla)',
    tutorialReact: 'Daftar tugas (template React + TypeScript)',
    testingDebugging: 'Pengujian, log, dan debugging',
    performance: 'Optimasi kinerja',
    integrationPatterns: 'Pola integrasi (SQLite / HTTP / Sidecar)',
    pluginAuthoring: 'Membuat dan mengimpor plugin',
    officialPlugins: 'Katalog plugin resmi',
    firstApp: 'Daftar tugas (template Vanilla)',
  },
}
for (const [k, overrides] of Object.entries(tutorialDocTitles)) {
  Object.assign(specs[k].texts, overrides)
}


const websiteDir = fileURLToPath(new URL('..', import.meta.url))

function isFallbackPage(key: string, slug: string): boolean {
  const rel = key === 'root' ? `guide/${slug}.md` : `${key}/guide/${slug}.md`
  try {
    return readFileSync(`${websiteDir}/${rel}`, 'utf-8').slice(0, 200).includes('i18nFallback: true')
  } catch {
    return false
  }
}

function makeThemeConfig(key: string, spec: LocaleSpec): DefaultTheme.Config {
  const t = spec.texts
  // Non-root locales must include their prefix in internal links because
  // VitePress only prepends `base` ("/zilt/"), not the locale, to leading "/".
  const p = (path: string) => (key === 'root' ? path : `/${key}${path}`)

  const nav: DefaultTheme.NavItem[] = [
    { text: t.home, link: p('/') },
    { text: t.groupTutorials, link: p('/guide/tutorials') },
    { text: t.guide, link: p('/guide/learning-path') },
    { text: t.platform, link: p('/guide/platform-matrix') },
    { text: t.community, link: p('/community/') },
    {
      text: t.resources,
      items: [
        { text: t.resRelease, link: `${repo}/releases/latest` },
        { text: t.resManual, link: `${repo}/blob/main/docs/ZILT.md` },
        { text: t.resPluginApi, link: `${repo}/blob/main/docs/PLUGIN_API.md` },
        { text: t.resRoadmap, link: `${repo}/blob/main/docs/ROADMAP.md` },
        { text: t.resSecurity, link: `${repo}/blob/main/SECURITY.md` },
      ],
    },
  ]

  // Root gets a direct English shortcut in the navbar alongside the language switcher.
  if (key === 'root') {
    nav.splice(4, 0, { text: 'English', link: '/en/' })
  }

  type GuideTitleKey = 'tutorialsOverview' | 'tutorialNotes' | 'tutorialReact' | 'testingDebugging' | 'performance' | 'integrationPatterns' | 'pluginAuthoring' | 'officialPlugins' | 'learningPath' | 'firstApp' | 'cheatsheet' | 'faq' | 'gettingStarted' | 'commandsIpc' | 'securityAcl' | 'windowsWebviews' | 'dataNetwork' | 'menusTray' | 'plugins' | 'packaging' | 'platformMatrix' | 'mobileMcp'
  const guideItem = (slug: string, titleKey: GuideTitleKey): DefaultTheme.SidebarItem => {
    const fallback = isFallbackPage(key, slug)
    const label = t[titleKey]
    return {
      text: fallback ? `${label} ${t.englishNote}` : label,
      link: p(`/guide/${slug}`),
    }
  }

  const guideGroup: DefaultTheme.SidebarItem[] = [
    {
      text: t.groupCore,
      collapsed: false,
      items: [guideItem('getting-started', 'gettingStarted')],
    },
    {
      text: t.groupTutorials,
      collapsed: false,
      items: [
        guideItem('tutorials', 'tutorialsOverview'),
        guideItem('tutorial-notes', 'tutorialNotes'),
        guideItem('first-app', 'firstApp'),
        guideItem('tutorial-react-todo', 'tutorialReact'),
      ],
    },
    {
      text: t.groupHowto,
      collapsed: false,
      items: [
        guideItem('commands-ipc', 'commandsIpc'),
        guideItem('windows-webviews', 'windowsWebviews'),
        guideItem('data-storage-network', 'dataNetwork'),
        guideItem('integration-patterns', 'integrationPatterns'),
        guideItem('menus-tray-hotkeys', 'menusTray'),
        guideItem('security-acl', 'securityAcl'),
        guideItem('plugins', 'plugins'),
        guideItem('plugin-authoring', 'pluginAuthoring'),
        guideItem('packaging-updates', 'packaging'),
        guideItem('testing-debugging', 'testingDebugging'),
        guideItem('performance', 'performance'),
        guideItem('mobile-mcp-agent', 'mobileMcp'),
      ],
    },
    {
      text: t.groupConcepts,
      collapsed: false,
      items: [guideItem('learning-path', 'learningPath')],
    },
    {
      text: t.groupReference,
      collapsed: false,
      items: [
        guideItem('api-cheatsheet', 'cheatsheet'),
        guideItem('platform-matrix', 'platformMatrix'),
        guideItem('official-plugins', 'officialPlugins'),
        { text: t.resPluginApi, link: `${repo}/blob/main/docs/PLUGIN_API.md` },
        { text: t.resManual, link: `${repo}/blob/main/docs/ZILT.md` },
      ],
    },
    {
      text: t.groupTroubleshooting,
      collapsed: false,
      items: [guideItem('faq', 'faq')],
    },
  ]

  const communityGroup: DefaultTheme.SidebarItem[] = [
    {
      text: t.communityGroup,
      collapsed: false,
      items: [
        { text: t.communityHome, link: p('/community/') },
        { text: t.learningPath, link: p('/guide/learning-path') },
        { text: t.firstApp, link: p('/guide/first-app') },
        { text: t.gettingStarted, link: p('/guide/getting-started') },
        { text: t.cheatsheet, link: p('/guide/api-cheatsheet') },
        { text: t.faq, link: p('/guide/faq') },
      ],
    },
  ]

  // Register both locale-prefixed and root-relative sidebar keys so the sidebar
  // resolves identically regardless of whether VitePress matches on URL or relativePath.
  const sidebar: DefaultTheme.SidebarMulti = {}
  if (key === 'root') {
    sidebar['/guide/'] = guideGroup
    sidebar['/community/'] = communityGroup
  } else {
    sidebar[`/${key}/guide/`] = guideGroup
    sidebar[`/${key}/community/`] = communityGroup
    sidebar['/guide/'] = guideGroup
    sidebar['/community/'] = communityGroup
  }

  return {
    nav,
    sidebar,
    editLink: {
      text: t.editLinkText,
    },
    lastUpdatedText: t.lastUpdatedText,
    outline: { label: t.outlineLabel },
    docFooter: { prev: t.prev, next: t.next },
    darkModeSwitchLabel: t.darkMode,
    sidebarMenuLabel: t.sidebarMenu,
    returnToTopLabel: t.returnTop,
    langMenuLabel: t.langMenuLabel,
    footer: {
      message: t.footerMsg,
      copyright: 'Copyright © 2026 WindChenhy',
    },
  }
}

const locales: Record<string, any> = {}
for (const [key, spec] of Object.entries(specs)) {
  const entry: Record<string, any> = {
    label: spec.label,
    lang: spec.lang,
    description: spec.desc,
    themeConfig: {
      ...makeThemeConfig(key, spec),
      search: {
        provider: 'local',
        options: {
          translations: {
            button: { buttonText: spec.texts.searchButton, buttonAriaLabel: spec.texts.searchButton },
          },
        },
      },
    },
  }
  if (key !== 'root') entry.link = `/${key}/`
  locales[key] = entry
}

export default defineConfig({
  lang: 'zh-CN',
  title: 'Zilt',
  description: specs.root.desc,
  base: '/zilt/',
  cleanUrls: true,
  lastUpdated: true,
  sitemap: {
    hostname: 'https://windchenhy.github.io/zilt/',
  },
  head: [
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/zilt/favicon.svg' }],
    ['meta', { name: 'theme-color', content: '#f7a41d' }],
  ],
  locales,
  transformHead({ pageData }) {
    const rel = pageData.relativePath
    let rest = rel
    for (const k of Object.keys(specs)) {
      if (k !== 'root' && rel.startsWith(`${k}/`)) {
        rest = rel.slice(k.length + 1)
        break
      }
    }
    const origin = 'https://windchenhy.github.io/zilt/'
    const urlFor = (locKey: string) => {
      const prefix = locKey === 'root' ? '' : `${locKey}/`
      const clean = rest.replace(/index\.md$/, '').replace(/\.md$/, '')
      return `${origin}${prefix}${clean}`
    }
    const links: any[] = []
    for (const k of Object.keys(specs)) {
      const relFile = `${k === 'root' ? '' : `${k}/`}${rest}`
      const exists = (() => {
        try { readFileSync(`${websiteDir}/${relFile}`); return true } catch { return false }
      })()
      if (exists) {
        links.push(['link', { rel: 'alternate', hreflang: specs[k].lang, href: urlFor(k) }])
      }
    }
    links.push(['link', { rel: 'alternate', hreflang: 'x-default', href: urlFor('en') }])
    return links
  },
  themeConfig: {
    logo: '/zilt/logo.svg',
    siteTitle: 'Zilt',
    socialLinks: [
      { icon: 'github', link: repo },
    ],
    editLink: {
      pattern: `${repo}/edit/main/website/:path`,
    },
  },
})
