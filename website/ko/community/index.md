# Zilt 커뮤니티 허브

Zilt의 커뮤니티는 모두 **GitHub** 위에 있습니다. 별도의 계정 가입이나 폐쇄된 그룹 채팅 없이, 유익한 질문과 답변이 공개적으로 검색 가능한 형태로 남습니다.

👉 **커뮤니티 광장**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

한국어와 영어로 자유롭게 질문하실 수 있습니다.

## 1. 카테고리 안내

| 카테고리 | 링크 | 용도 |
|---|---|---|
| 📣 Announcements | [공지사항](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | 릴리스 소식, 로드맵 변경, 커뮤니티 규칙([환영글](https://github.com/WindChenhy/zilt/discussions/1) 참고) |
| 🙋 Q&A | [질문과 답변](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | 환경 설정, API 사용법, 오류 해결. 해결되면 **Mark as answer**를 눌러주세요 |
| 💡 Ideas | [아이디어](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | 새로운 기능 아이디어, API 설계 논의, RFC |
| 🎨 Show and tell | [작품 소개](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Zilt로 만든 앱 자랑(스크린샷, 다운로드 링크 환영) |
| 🗳️ Polls | [투표](https://github.com/WindChenhy/zilt/discussions/categories/polls) | 우선순위 플랫폼/플러그인 투표 |
| 💬 General | [자유 게시판](https://github.com/WindChenhy/zilt/discussions/categories/general) | 자기소개 및 일반적인 대화 |

## 2. 빠른 답변을 위한 질문 요령

Zilt는 현재 한 명의 유지보수자(solo)가 여가 시간에 관리하고 있습니다. 다음 정보를 함께 적어주시면 훨씬 빠르게 해결할 수 있습니다.

1. **Zig 버전**(`zig version`, 현재 `0.17.1`)과 **Zilt 버전/커밋**
2. **호스트 OS**와 **대상 플랫폼**
3. **`zilt doctor` 전체 출력**(저장소 내에서는 `zig build doctor`)
4. **최소 재현 예시**(작은 GitHub 저장소 링크가 가장 효과적)
5. **기대한 동작 vs 실제 동작**(오류 메시지는 잘라내지 말고 전체를 첨부)

## 3. Issues와 기여

- **버그 신고**: [새 Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → Bug 양식 사용(자동 `bug` 라벨)
- **기능 요청**: 범위가 명확하면 기능 요청 양식, 아직 모호하면 Ideas 토론
- **보안 취약점**: **공개 게시 금지**. [비공개 보안 권고](https://github.com/WindChenhy/zilt/security/advisories/new)를 통해 보고하세요
- **입문용 과제**: [`good first issue` 목록](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)
- **기여 가이드**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) / [로드맵](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md)

## 4. 번역에 참여하기

이 사이트는 VitePress로 만들어졌고 소스는 저장소의 `website/`에 있습니다. 각 페이지 하단의 **Edit this page on GitHub** 버튼으로 오타나 번역을 고칠 수 있습니다. 아직 번역되지 않은 고급 페이지를 번역하려면 `website/ko/guide/<slug>.md` 파일을 만들고 `website/.vitepress/config.mts`의 한국어 사이드바 항목을 로컬 링크로 바꿔 주세요. `main`에 병합되면 약 30초 뒤 자동 배포됩니다.
