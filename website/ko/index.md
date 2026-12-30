---
layout: home

hero:
  name: Zilt
  text: "Zig + 시스템 WebView 프레임워크"
  tagline: "GC 없는 단일 바이너리 · 초소형 설치 파일 · 엄격한 ACL · 델타 업데이트와 롤백 · 데스크톱 & 모바일"
  image:
    src: /logo.svg
    alt: "Zilt 로고"
  actions:
    - theme: brand
      text: "빠른 시작"
      link: /ko/guide/getting-started
    - theme: alt
      text: "플랫폼 지원 현황"
      link: /ko/guide/platform-matrix
    - theme: alt
      text: "커뮤니티 참여"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "초소형 크기와 네이티브 성능"
    details: "GC 부담이 없는 Zig 백엔드가 OS WebView(WebView2 / WKWebView / WebKitGTK)를 직접 구동합니다. v1.0.1 Windows 설치 파일은 약 1.37 MB입니다."
  - icon: 🔒
    title: "기본이 엄격한 세분화 ACL"
    details: "명령어, 이벤트 구독/수신이 capability 허용 목록으로 통제됩니다. Isolation Pattern, CSP, 플러그인 실행 권한을 지원합니다."
  - icon: 🔄
    title: "내장 델타 업데이트 및 롤백"
    details: "ed25519 서명과 SHA-256 검증을 거치는 바이너리 패치, 상태 검증 실패 시 자동 롤백과 자동 재시작을 제공합니다. GitHub Releases만으로 비용 없이 배포가 가능합니다."
  - icon: 🖥️
    title: "5개 플랫폼 지원"
    details: "Windows / macOS / Linux(GTK4 기본) 데스크톱 3종과 iOS / Android까지 77개 독립 기능을 지원하며 멀티 윈도우와 자식 WebView를 제공합니다."
  - icon: 🧩
    title: "플러그인 플랫폼 v2"
    details: "별도 프로세스 감독, 권한 매트릭스, 역방향 RPC와 10개의 공식 플러그인을 지원합니다."
  - icon: 🤖
    title: "AI 에이전트 시대를 위한 설계"
    details: "MCP stdio 서버, 에이전트 생명주기 도구, 명령어 메타데이터 조회, `zilt shot` 스크린샷을 내장하여 AI 도구가 앱을 제어할 수 있습니다."
---

::: tip 커뮤니티
질문은 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a)에 남겨주세요(한국어·영어 모두 환영합니다). 더 자세한 가이드는 [커뮤니티 허브](/ko/community/)를 참고하세요. 고급 가이드(IPC, 플러그인, 패키징 등)는 현재 영문 문서로 제공됩니다.
:::
