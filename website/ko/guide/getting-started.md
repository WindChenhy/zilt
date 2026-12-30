# 빠른 시작

소스 코드에서 첫 번째 Zilt 앱을 생성하고 실행하는 방법을 안내합니다. 생성되는 프로젝트는 **vendored(자급자족) 방식**으로, 프레임워크 런타임 소스(`src/zilt`, `src/tools`)가 프로젝트 안으로 직접 복사되므로 Zig 패키지 관리자로 프레임워크를 따로 다운로드하지 않아도 빌드할 수 있습니다.

## 1. 환경 요구 사항

| 구성 요소 | 버전 | 비고 |
|---|---|---|
| Zig | **0.17.1** | `build.zig.zon`의 `minimum_zig_version`과 일치해야 합니다. Zig 0.x는 마이너 버전 간 호환이 깨집니다 |
| Windows | Windows 10/11 + WebView2 Runtime | NSIS 설치 파일에는 `makensis`가 필요합니다 |
| macOS | Xcode Command Line Tools | macOS SDK와 `codesign` 필요(로컬은 묣로 ad-hoc 서명 사용) |
| Linux | GTK4 + WebKitGTK 6.0 개발 패키지(기본) | Ubuntu/Debian: `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. GTK3 legacy도 지원 |
| 프런트엔드(선택) | Node.js 20+ | `vanilla` 템플릿은 Node 빌드 불필요, Vue/React 템플릿은 `package.json` 기준 |

## 2. 프레임워크 가져오기 및 환경 점검

::: warning 현재 스캐폴드 배포 상태(정직한 안내)
`npm create zilt-app`에 해당하는 npm 패키지는 **아직 npm registry에 배포되지 않아** 실행하면 실패합니다. 아래의 소스 빌드 방식을 사용해 주세요(독립 CLI 배포와 npm 배포는 다음 계획에 포함되어 있습니다).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # 프레임워크·도구·zilt CLI를 zig-out/bin/에 빌드
zig build doctor     # Zig, WebView, GTK, 패키징 도구 환경 점검
```

## 3. 새 프로젝트 생성

스캐폴드는 `zilt` 저장소 루트의 `src/`와 `templates/`를 참조하므로 **clone한 `zilt` 디렉터리 루트에서 실행**해야 합니다.

### 방법 A: `zilt new`(macOS 포함 전 플랫폼 공통, 권장)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell 또는 CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

주요 옵션: `-t, --template <이름>`(템플릿 지정), `-n, --name <이름>`(프로젝트 이름), `--list`(템플릿 목록 출력).

### 방법 B: `zig build init`(Windows / Linux 호스트 전용)

macOS 호스트에는 `zig build init`이 등록되어 있지 않으므로 방법 A를 사용하세요.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

총 12개 템플릿 지원: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular` 및 TypeScript 버전 `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. 실행과 개발

```sh
cd ../my-app
zig build dev         # 개발 모드(HMR / 리버스 프록시)
zig build run         # 내장 에셋으로 실행
zig build gen         # TS 바인딩과 권한 매니페스트 생성
zig build test        # 테스트 실행
zig build pack        # 현재 OS 패키지 생성
```

## 5. 다음 단계

- 고급 가이드(현재 영문 제공): [명령어와 IPC](/ko/guide/commands-ipc)(영문), [보안과 ACL](/ko/guide/security-acl)(영문), [패키징과 업데이트](/ko/guide/packaging-updates)(영문)
- 한국어 제공 가이드: [플랫폼 지원 현황](/ko/guide/platform-matrix), [커뮤니티 허브](/ko/community/)
- 질문하기: `zilt doctor` 출력을 첨부하여 [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a)에 남겨주세요.
