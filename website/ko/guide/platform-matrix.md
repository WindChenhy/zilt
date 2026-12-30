# 플랫폼 지원 현황과 알려진 제한 사항

Zilt는 단일 기계 판독 권한/기능 목록(`src/zilt/platform/interface.zig`)을 유지하며, CI에서 "구현된 기능은 반드시 등록, 미구현 기능은 등록 금지"를 강제합니다. 아래 수치는 `zig build check-docs`로 소스와 일치함이 검증됩니다.

v1.0.1 기준 총 **77개 독립 기능**이 정의되어 있으며 플랫폼별 구현 수는 다음과 같습니다.

| 플랫폼 | 구현 수 | WebView / 네이티브 기반 |
|---|---|---|
| Windows | **63** | WebView2(COM 직접 바인딩) + Win32 |
| Linux | **55** | GTK4(기본) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit(모바일 전용 `data_partition` / `incognito` 포함) |
| Android | **28** | Android System WebView + 네이티브 브리지 |

> 모바일 수치가 낮은 이유는 OS 자체에 시스템 트레이나 자유 창 같은 데스크톱 개념이 없기 때문입니다. 77개 전체 항목은 [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md)를 참고하세요.

## 데스크톱 주요 기능

- **멀티 윈도우**: 생성/제거, 프레임리스, 항상 위, 전체 화면, `window mask`(macOS는 레이어 알파 마스크, 클릭 영역은 사각형), 창 위치 저장.
- **자식 WebView(`webviews.*`)**: 한 창에 여러 독립 WebView 배치. macOS의 `tray_attach_window`는 트레이 아이콘 좌클릭으로 연결 창을 토글합니다.
- **트레이 및 메뉴**: 메뉴 모드와 attach 모드 트레이, 동적 컨텍스트 메뉴.
- **OS 연동**: 파일/디렉터리 선택 대화상자, 드래그 앤 드롭, 클립보드, 전역 단축키, 자동 시작, 알림, 파일 연결(데스크톱 3종), 파일 감시(`fs_watch`).

## 알려진 제한 사항(정직한 공개 · v1.0.1)

| 항목 | 현황 |
|---|---|
| macOS 창별 프록시(`per_window_proxy`) | **미지원**. WebKit의 `proxyConfigurations`가 Swift overlay API로만 제공되어 Objective-C 생성 클래스가 없습니다. `must_not_have`에 명시되어 있습니다. |
| Android 창별 저장소 분리 / 시크릿 모드 | Android WebView API 미지원 |
| CDP(Chrome DevTools Protocol) | Windows(WebView2)만 완전 지원. macOS/Linux 자식 WebView는 `NotSupported` 반환 |
| 가상 입력 `input.*` | Windows만 구현됨 |
| 비(非) 제로카피 바이너리 IPC | macOS/Linux의 바이너리 프레임은 base64 텍스트 분할 전송 방식으로 제로카피가 아닙니다 |
| `.app` 번들 델타 업데이트 | 번들 전체 서명 때문에 macOS에서는 전체 staging 방식만 지원(단일 실행 파일 델타는 지원) |
| 모바일 실제 기기 검증 | 시뮬레이터/에뮬레이터 CI는 통과했지만 **실기 검증은 보류 중**입니다(테스트 기기 부재). 직접 기기에서 검증해 주세요 |
| 외부 보안 감사 및 설치 파일 서명 | 독립 제3자 보안 감사는 아직 위탁되지 않았고, 공식 Release 파일은 인증서 서명/공증이 되어 있지 않습니다 |

Tauri 2 및 Wails 3와의 근거 기반 비교는 [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md)를 참고하세요.
