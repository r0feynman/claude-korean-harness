# claude-korean-harness — Claude Code를 한국어 사용자에게 맞추는 하네스

Claude Code가 자연스럽고 간결한 한국어로 답하게 하고, 영어 문장이 화면에 그대로 나오지 않게 합니다. 작업 폴더를 프로젝트별로 정리하는 플러그인도 함께 들어 있습니다.

## 들어 있는 플러그인

### `korean-harness`

| 구성 | 하는 일 |
|---|---|
| `korean-natural` 출력 스타일 | 조사와 어미를 살린 명확한 한국어로 답하고, 번역투와 줄임말(`~함.`, `~임.`, 화살표로 동사 대신하기)을 피하며, 결론부터 짧게 답하게 합니다. |
| `MessageDisplay` 훅 | 답변이 화면에 표시되기 전에 완전한 영어 문장을 `〔영어 문장 가림〕`으로 가립니다. 영어 단어, 코드, 경로, URL은 그대로 둡니다. |
| `Stop` 훅 | 가린 문장이 있었으면 답변 전체를 한국어로 다시 쓰게 합니다. 다시 쓰기는 한 번만 요청해 무한 반복을 막습니다. |
| `UserPromptSubmit` 훅 | 매 요청마다 "결론 먼저, 짧게, 본질은 유지" 지침을 넣습니다. |

### `projects-workspace`

켜 둔 작업 폴더에서만 동작합니다.

| 구성 | 하는 일 |
|---|---|
| `UserPromptSubmit` 훅 | 매 요청마다 "새 작업은 `Projects/<kebab-case-name>/`에서 한다"는 규칙과 현재 프로젝트 목록을 넣습니다. |
| `PreToolUse` 훅 | Write, Edit, Bash가 `Projects/<이름>/` 바깥에 파일을 쓰려 하면 막습니다. `.claude/`, `CLAUDE.md`, `.mcp.json`, `.gitignore`는 예외입니다. |

## 설치

Claude Code에서 아래 명령을 차례로 실행합니다.

```
/plugin marketplace add r0feynman/claude-korean-harness
/plugin install korean-harness@claude-korean-harness
/plugin install projects-workspace@claude-korean-harness
```

필요한 플러그인만 설치해도 됩니다.

### korean-harness 설정

`~/.claude/settings.json`에 아래 두 값을 넣고 새 세션을 엽니다.

```json
{
  "language": "korean",
  "outputStyle": "korean-harness:korean-natural"
}
```

Claude 데스크톱 앱에서는 Settings → Code에서 출력 스타일을 골라도 됩니다.

### projects-workspace 켜기

정리하고 싶은 작업 폴더에서 아래 명령을 한 번 실행합니다.

```bash
mkdir -p Projects .claude && touch .claude/projects-workspace
```

`.claude/projects-workspace` 파일이 없는 폴더에서는 아무 일도 하지 않습니다.

## 끄기

| 환경 변수 | 끄는 기능 |
|---|---|
| `CLAUDE_KOREAN_HOOK_OFF=1` | 영어 문장 가림과 한국어 재작성 |
| `CLAUDE_CONCISE_HOOK_OFF=1` | 짧게 답하라는 지침 |

projects-workspace는 `.claude/projects-workspace` 파일을 지우면 꺼집니다.

## 한계

- 훅은 Perl과 bash로 만들어서 macOS와 Linux에서 동작합니다. Windows는 지원하지 않습니다.
- `MessageDisplay` 훅을 지원하는 최신 Claude Code가 필요합니다.
- 영어 문장은 가리기만 하고 번역하지는 않습니다. 가린 자리 아래에 한국어로 다시 쓴 답변이 붙습니다.
- 생각 과정, 명령 실행 결과, 앱의 요약 상자는 가리지 않습니다.
- `projects-workspace`의 Bash 검사는 흔한 명령(리다이렉션, `mkdir`, `cp`, `git clone`, `npm init` 등)만 잡습니다. 스크립트 안에서 직접 파일을 쓰는 경우는 막지 못합니다.
- 출력 스타일은 조사와 어미를 살려 쓰므로 토큰을 조금 더 씁니다.

## 출처와 라이선스

- 이 저장소: MIT ([LICENSE](LICENSE))
- `korean-natural` 출력 스타일의 앞부분은 [snflkd/fluent-korean](https://github.com/snflkd/fluent-korean) (MIT) 원문을 그대로 사용했습니다.
- 번역투 치환 표와 점검 항목은 [urunimi/skills](https://github.com/urunimi/skills)의 korean-polish (Apache License 2.0)를 바탕으로 항목을 골라 고쳐 썼습니다.
- 두 원본의 라이선스 전문은 [plugins/korean-harness/licenses/](plugins/korean-harness/licenses/)에 있습니다.
