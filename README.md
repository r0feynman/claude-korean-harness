# daedalus — 요구사항만 넣으면 서비스를 끝까지 만들어 주는 Claude Code 하네스

**목표:** 개발을 모르는 사람도 요구사항만 넣으면, Claude Code가 완성도 있는 서비스를 끝까지 만들어 주게 하는 것입니다. 규칙은 Claude에게 부탁하는 글이 아니라 훅으로 강제합니다.

**이름:** 다이달로스(Daedalus)는 그리스 신화의 장인입니다. 왕의 주문을 받아 미궁을 설계하고 지었으며, 하늘을 나는 날개까지 만들었습니다. 주문을 받아 설계부터 완성까지 해내는 하네스가 되겠다는 뜻으로 이 이름을 붙였습니다. 이전 이름은 `korean-harness`였습니다.

### 지금 되는 것

- 요청이 새 요구사항이면 바로 만들지 않고, 이해한 내용을 확인한 뒤 인터뷰로 모호한 부분을 없앱니다.
- 인터뷰가 끝나면 테스트할 수 있는 작업 단위로 구현 계획을 세우고 사용자 승인을 받습니다. 구현은 메인 세션이 감독하고 서브에이전트가 맡으며, 각 작업 단위는 테스트를 먼저 실패시킨 뒤에만 구현할 수 있습니다(TDD).
- Claude Code가 자연스럽고 간결한 한국어로 답하고, 영어 문장이 화면에 그대로 나오지 않게 합니다.
- 작업 폴더의 새 작업을 `Projects/<이름>/`으로 모으고, 컨텍스트가 압축되어도 작업 일지로 맥락을 이어 갑니다.

### 앞으로 할 것

- 인터뷰로 정한 요구사항을 이슈로 남기고 브랜치를 만듭니다.
- 작업 단위마다 커밋과 PR까지 자동으로 이어지게 합니다.

## 구성

플러그인은 `daedalus` 하나입니다. 공통 틀 하나 위에 아래 모듈 6개를 얹은 구조이고, 모듈은 하나씩 끄고 켤 수 있습니다.

| 모듈 | 하는 일 |
|---|---|
| `KoreanOutput` | 영어 문장 가림과 한국어 다시 쓰기 |
| `Concise` | 짧게 답하라는 지침 |
| `ProjectsWorkspace` | 작업 폴더의 새 작업을 `Projects/<이름>/`으로 모으고 바깥 쓰기를 막음 |
| `ContextSteward` | 컨텍스트 관리와 작업 일지 |
| `DevFlow` | 요구사항 이해 확인, 모호성 인터뷰, 구현 계획, 서브에이전트 감독과 TDD |
| `AskDecision` | 결정할 것을 질문 창으로 묻게 함 |

## 모듈별 설명

### 한국어 출력 (`KoreanOutput`, `Concise`, 출력 스타일)

| 구성 | 하는 일 |
|---|---|
| `korean-natural` 출력 스타일 | 조사와 어미를 살린 명확한 한국어로 답하고, 번역투와 줄임말(`~함.`, `~임.`, 화살표로 동사 대신하기)을 피하며, 결론부터 짧게 답하게 합니다. |
| `MessageDisplay` 훅 | 답변이 화면에 표시되기 전에 완전한 영어 문장을 `〔영어 문장 가림〕`으로 가립니다. 영어 단어, 코드, 경로, URL은 그대로 둡니다. |
| `Stop` 훅 | 가린 문장이 있었으면 답변 전체를 한국어로 다시 쓰게 합니다. 다시 쓰기는 한 번만 요청해 무한 반복을 막습니다. |
| `UserPromptSubmit` 훅 | 매 요청마다 "결론 먼저, 짧게, 본질은 유지" 지침을 넣습니다. |

### 프로젝트 폴더 (`ProjectsWorkspace`)

켜 둔 작업 폴더에서만 동작합니다.

| 구성 | 하는 일 |
|---|---|
| `UserPromptSubmit` 훅 | 매 요청마다 "새 작업은 `Projects/<kebab-case-name>/`에서 한다"는 규칙과 현재 프로젝트 목록을 넣습니다. |
| `PreToolUse` 훅 | Write, Edit, Bash가 `Projects/<이름>/` 바깥에 파일을 쓰려 하면 막습니다. `.claude/`, `CLAUDE.md`, `.mcp.json`, `.gitignore`는 예외입니다. |

### 컨텍스트 관리 (`ContextSteward`)

긴 작업에서 컨텍스트를 아끼면서도 맥락을 잃지 않게 합니다. 정해진 퍼센트에서 바로 압축하지 않고, 작업 단계가 끝난 지점을 기다립니다.

| 구성 | 하는 일 |
|---|---|
| `UserPromptSubmit` 훅 | 컨텍스트 사용률이 50%를 넘고 새 구간(50, 60, 70, 80, 90%)에 들어서면 한 번 안내를 넣습니다. Claude는 단계가 끝난 지점에서만 작업 일지(`WORKLOG.md`)를 갱신하고, 같은 작업이면 `/compact`, 다른 작업이면 새 세션을 권합니다. 단계 중간이면 아무 말도 하지 않습니다. |
| `PreCompact` 훅 | 압축 요약에 목표, 결정과 이유, 진행 상태, 바꾼 파일, 다음 단계, 남은 질문을 반드시 남기게 합니다. |
| `SessionStart` 훅 | 압축 직후에는 최근 작업 일지를 다시 넣어 맥락을 잇습니다. 새 세션에서는 최근 작업 일지가 있다는 사실만 한 줄로 알립니다. |

Claude Code의 기본 자동 압축(창이 거의 찼을 때 실행)은 그대로 남아서 최후의 안전장치가 됩니다.

### 요구사항 흐름 (`DevFlow`, `AskDecision`)

요구사항을 받으면 바로 구현하지 않고, 이해 확인과 모호성 인터뷰를 거치게 합니다. 사용자가 정할 것은 본문 글이 아니라 `AskUserQuestion` 질문 창으로 묻게 합니다.

| 단계 | 하는 일 |
|---|---|
| 대기 | Claude가 요청마다 새 요구사항인지 판단합니다. 새 요구사항이면 Bash로 `: dev-flow requirement <제목>`을 실행해 흐름을 시작하고, 단순 작업이면 `: dev-flow task`를 실행합니다. 분류하지 않은 채 파일을 바꾸거나 쓰기 에이전트를 부르면 훅이 한 번 막습니다. |
| 이해 확인 | 사용자가 한 말을 Claude가 어떻게 이해했는지 본문에 쓰고, 서로 같은 표현을 같은 뜻으로 쓰는지 맞춥니다. 구체화는 하지 않습니다. 질문 창으로는 "화면에 적은 이해가 맞나요?"처럼 짧게 묻고, 사용자가 "맞아요"를 고르면 바로 인터뷰를 시작합니다. |
| 인터뷰 | 목표, 범위, 하지 않을 것, 완료 기준을 중심으로 구체적으로 물어 요구사항을 구체화하고 확정합니다(아래 참고). 첫 선택지의 추천안("(추천)")이나 선택지 설명이 없으면 훅이 질문을 돌려보냅니다. "인터뷰 종료" 질문에서 "마치기"를 고르면 계획 단계로 넘어갑니다. |
| 계획 | Claude가 `docs/plans/<날짜>-<제목>.md`에 계획서를 쓰고 `: dev-flow plan <경로>`로 검사받습니다(아래 참고). 검사를 통과하면 진행 순서를 사용자에게 보여 주고 "계획 승인" 질문으로 승인받습니다. |
| 구현 | 메인 세션은 오케스트레이터입니다. 계획서, 문서, git, 계획의 테스트 명령만 직접 다루고, 코드와 테스트는 작업 단위를 맡은 서브에이전트가 고칩니다(아래 참고). 모든 단위가 끝나면 `: dev-flow complete`로 마치고 대기로 돌아갑니다. |

이해 확인과 인터뷰 동안에는 파일 수정, 쓰기 에이전트 호출, 브랜치 생성이 막힙니다. 계획 단계에서는 계획서와 문서만 고칠 수 있습니다. 읽기 전용 에이전트(web-fetch, Explore, Plan, claude-code-guide)는 막지 않습니다. 단순 작업(`task`)과 결과물 요청(`deliverable`)은 계획과 구현 단계를 거치지 않습니다.

#### 구현 계획서

계획서에는 아래 형식의 표와 `전체 테스트: \`명령\`` 줄이 있어야 합니다.

```
| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| U1 | 코드 | - | lib/A.pm, t/a.t | prove -l t/a.t |
| U2 | 코드 | U1 | lib/B.pm, t/b.t | prove -l t/b.t |
| U3 | 문서 | U2 | README.md | 읽어서 확인 |
```

- 작업 단위는 테스트할 수 있는 가장 작은 단위로 쪼갭니다. 종류는 코드, 문서, 설정 중 하나이고, 코드 단위에는 테스트 명령과 파일이 있어야 합니다.
- 선행이 직렬과 병렬을 정합니다. 선행 관계가 없는 단위는 동시에 진행될 수 있으므로, 이런 단위끼리 같은 파일을 고치면 훅이 계획을 거부합니다. 한쪽을 다른 쪽의 선행으로 두어 직렬로 바꿔야 합니다.
- 선행이 순환하거나, 없는 단위를 가리키거나, 전체 테스트 줄이 없어도 거부합니다.

#### 구현 단계의 규칙

1. **위임:** 메인 세션이 작업 단위를 맡길 때는 Agent 프롬프트에 `: dev-flow unit <단위>`를 넣어야 합니다. 선행이 모두 끝난 단위만 맡길 수 있고, 한 에이전트는 한 단위만 맡습니다.
2. **동시 실행 상한:** 실행 중인 서브에이전트(조사용 포함)는 기본 5개까지입니다. 6번째를 부르면 훅이 막고, Claude는 "에이전트 추가" 질문 창으로 사용자 승인을 받아야 합니다. 승인한 상한은 그 요구사항이 끝날 때까지 유지됩니다.
3. **TDD:** 서브에이전트는 먼저 `: dev-flow unit <단위>`로 맡은 단위를 알립니다. 계획의 그 단위 파일만 고칠 수 있습니다. 코드 단위는 세 단계를 거칩니다.
   - red: 테스트 파일만 고칠 수 있습니다. 테스트를 실행해 실패를 확인해야 다음으로 넘어갑니다.
   - green: 구현 파일만 고칠 수 있고 테스트 파일은 잠깁니다. 테스트가 통과하면 다음으로 넘어갑니다.
   - refactor: 둘 다 고칠 수 있습니다. 고친 뒤에는 테스트를 다시 통과시켜야 합니다.
   - 테스트는 `<단위 테스트 명령>; echo "dev-flow-exit=$?"` 형식으로 실행하고, 훅이 출력의 종료 코드로 단계를 기록합니다.
4. **완료:** `: dev-flow done <단위>`는 코드 단위가 refactor 뒤 다시 통과했을 때만 받습니다. 맡은 단위를 끝내지 않고 멈추려는 서브에이전트는 한 번 막습니다. 단위가 끝날 때마다 Claude가 사용자에게 진행 표를 보여 줍니다.

상한(`agent_limit`), 메인 세션이 고칠 수 있는 경로(`main_allow`), 배정만 되고 시작하지 않은 단위를 되돌리는 시간(`assign_ttl`)은 `plugins/daedalus/etc/dev-flow.conf`에서 바꿀 수 있습니다.

#### 인터뷰에서 모호함을 재는 방법

[GitHub Spec Kit의 `/clarify`](https://github.com/github/spec-kit)와 [ouroboros](https://github.com/Q00/ouroboros)의 방식을 합쳤습니다.

1. **분류표:** Claude가 8개 분류(목표, 범위, 하지 않을 것, 동작, 예외, 제약, 완료기준, 기존코드)를 명확, 일부, 없음으로 매겨 `: dev-flow table ...`로 기록합니다. Spec Kit의 10개 분류를 줄이고 "하지 않을 것"을 따로 뗀 표입니다. 새로 만드는 작업이면 기존코드를 해당없음으로 둡니다.
2. **모호도:** 훅이 분류를 네 기준으로 묶어 `1 − 가중합`으로 계산합니다. 목표 명확성(목표, 범위, 하지 않을 것), 제약 명확성(제약, 예외), 성공 기준(동작, 완료기준), 맥락 이해(기존코드)입니다. 가중치는 새로 만들 때 40/30/30%, 기존 코드를 고칠 때 35/25/25/15%입니다.
3. **모호 지점:** 빈칸마다 지점을 뽑아 `: dev-flow point "지점" 영향=1~3 불확실성=1~3 [가정="..."]`로 기록합니다. 곱이 6 이상이면 질문하고, 미만이면 Claude가 정한 답을 가정으로 남깁니다.
4. **가정 확인:** 가정이 있으면 가정 내용을 본문에 모두 적고, "가정 확인" 질문으로 확인받아야 합니다. 질문 창에는 지점 이름만 적습니다.
5. **종료 관문:** 분류표가 있고, 가정을 확인받았고, 모호도가 0.2 이하여야 인터뷰를 마칠 수 있습니다. 기준을 넘으면 사용자가 "모호한 채로 마치기"를 직접 골라야만 끝납니다.

기준값(0.2, 6점, 해석 비교를 권하는 첫 모호도 0.5)은 `plugins/daedalus/etc/dev-flow.conf`에서 바꿀 수 있습니다.

결정 질문 모듈은 답변 끝에 "골라 주세요", "진행할까요?" 같은 문장이 있으면 `AskUserQuestion`으로 다시 묻게 합니다(한 번만). 질문 창은 글이 많으면 읽기 어려우므로, 모든 질문에서 설명은 본문에 번호를 붙여 쓰고 질문 창은 짧게 묻게 합니다.

## 구조

기능을 부품 단위로 고칠 수 있도록 객체지향으로 나누었습니다. 모든 훅 이벤트가 진입점 하나를 부르고, `etc/modules.conf`에 등록된 모듈이 일을 나누어 맡습니다. 모듈마다 상태 칸이 따로 있어서 한 모듈을 고쳐도 다른 모듈의 상태는 건드리지 않습니다. 한 모듈이 오류를 내도 다른 모듈은 계속 동작하고, 오류는 `~/.claude/harness/logs/errors.log`에 남습니다.

```
plugins/daedalus/
  bin/harness                    진입점. 모든 훅 이벤트가 이 파일 하나를 부릅니다.
  etc/modules.conf               켜 둘 모듈과 각 모듈이 받는 이벤트
  etc/dev-flow.conf              인터뷰 기준값, 에이전트 상한, 메인 세션 허용 경로
  hooks/hooks.json               훅 등록
  output-styles/korean-natural.md
  lib/Harness/
    Kernel.pm                    이벤트를 받아 모듈에 나누어 주고 결과를 합칩니다.
    Context.pm  Result.pm        훅 입력과 출력 객체
    Store.pm                     세션별 상태. 모듈마다 자기 칸만 씁니다.
    Registry.pm  Module.pm       모듈 불러오기와 모듈 기본 클래스
    Config.pm  Log.pm  Transcript.pm  BashIntent.pm   공용 도구
    Module/*.pm                  모듈 6개 (KoreanOutput, Concise, ProjectsWorkspace, ContextSteward, DevFlow, AskDecision)
    KoreanOutput/                영어 문장 판별, 코드 블록 추적, 가림 표시, 대화 기록 읽기
    ProjectsWorkspace/           셸 명령 토큰 나누기, Bash 해석, 경로 판정, 프로젝트 목록
    ContextSteward/              사용량 읽기, 창 크기 추정, 작업 일지 찾기
    DevFlow/                     단계(Idle, Confirm, Interview, Plan, Implement), 분류표, 모호 지점, 질문 검사, 약속 문구,
                                 계획서 읽기(PlanFile), 에이전트 수 세기(AgentSlots), TDD 단계(TddUnit), 메인 세션 허용 범위(MainPolicy)
    AskDecision/                 결정을 묻는 문장 찾기
  t/                             클래스별 테스트 (prove -l t/)
  t/legacy/                      옮기기 전 스크립트. 새 모듈과 결과가 같은지 비교하는 데 씁니다.
```

새 기능은 `Harness::Module`을 상속한 클래스를 만들고 `etc/modules.conf`에 한 줄 더하면 됩니다. 새 단계는 `Harness::DevFlow::Phase`를 상속한 클래스를 만들고 `Module/DevFlow.pm`의 단계 목록에 더합니다.

## 설치

Claude Code에서 아래 명령을 차례로 실행합니다.

```
/plugin marketplace add r0feynman/daedalus
/plugin install daedalus@daedalus
```

이전 이름(`korean-harness@claude-korean-harness`)으로 설치했다면, 훅이 두 번 돌지 않도록 옛 플러그인과 마켓플레이스를 먼저 지우고 새로 설치합니다. 출력 스타일 설정값과 워크스페이스 폴더 설정도 새 이름으로 다시 넣어야 합니다.

```
/plugin uninstall korean-harness@claude-korean-harness
/plugin marketplace remove claude-korean-harness
```

### 출력 스타일 설정

`~/.claude/settings.json`에 아래 두 값을 넣고 새 세션을 엽니다.

```json
{
  "language": "korean",
  "outputStyle": "daedalus:korean-natural"
}
```

Claude 데스크톱 앱에서는 Settings → Code에서 출력 스타일을 골라도 됩니다.

### 프로젝트 폴더 규칙 켜기

플러그인을 설치하거나 켤 때 Claude Code가 **워크스페이스 폴더**를 묻습니다. 정리하고 싶은 폴더를 고르면 됩니다. 비워 두면 이 규칙은 꺼진 채로 있고, 다른 기능은 그대로 동작합니다.

- 고른 폴더와 그 하위 폴더에서 연 세션은 파일을 `Projects/<프로젝트-이름>/` 안에만 만들 수 있습니다. `Projects/todo-app`에서 바로 연 세션도 같은 규칙을 따릅니다.
- `Projects/` 폴더는 Claude가 첫 프로젝트를 만들 때 함께 생깁니다.
- 고른 폴더 바깥에서 연 세션에는 아무 영향이 없습니다.

나중에 폴더를 바꾸려면 아래 명령을 실행한 뒤 Claude Code를 다시 시작합니다.

```
/plugin configure daedalus@daedalus
```

터미널의 `claude plugin install`은 설정을 묻지 않으므로, 설치할 때 값을 함께 넘깁니다.

```bash
claude plugin install daedalus@daedalus --config workspace_root="$HOME/Work"
```

설정 창을 쓸 수 없는 환경이거나 폴더를 여러 개 쓰고 싶다면, 원하는 폴더마다 아래 명령을 한 번 실행해 표시 파일을 만들어도 됩니다. 표시 파일 방식은 그 폴더에서 연 세션에만 적용되고, 하위 폴더에서 연 세션에는 적용되지 않습니다.

```bash
mkdir -p Projects .claude && touch .claude/projects-workspace
```

## 끄기

| 방법 | 끄는 기능 |
|---|---|
| `CLAUDE_HARNESS_OFF=1` | 하네스 전체 |
| `CLAUDE_HARNESS_DISABLE=DevFlow,AskDecision` | 적은 모듈만 (쉼표로 구분) |
| `etc/modules.conf`의 줄 앞에 `#` | 그 모듈 |
| `CLAUDE_KOREAN_HOOK_OFF=1` | 영어 문장 가림과 한국어 재작성 |
| `CLAUDE_CONCISE_HOOK_OFF=1` | 짧게 답하라는 지침 |
| `CLAUDE_CONTEXT_HOOK_OFF=1` | 컨텍스트 관리 |
| 플러그인 설정에서 워크스페이스 폴더 비우기 | 설정으로 켠 프로젝트 폴더 규칙 |
| `.claude/projects-workspace` 파일 삭제 | 표시 파일로 켠 그 폴더의 프로젝트 폴더 규칙 |

컨텍스트 관리는 아래 환경 변수로 조정할 수 있습니다.

| 환경 변수 | 뜻 |
|---|---|
| `CLAUDE_CONTEXT_SOFT_PCT=50` | 안내를 시작할 사용률(%) |
| `CLAUDE_CONTEXT_WINDOW=1000000` | 컨텍스트 창 크기. 없으면 모델 이름과 사용량으로 추정합니다. |

## 한계

- 훅은 Perl과 bash로 만들어서 macOS와 Linux에서 동작합니다. Windows는 지원하지 않습니다.
- `MessageDisplay` 훅을 지원하는 최신 Claude Code가 필요합니다.
- 영어 문장은 가리기만 하고 번역하지는 않습니다. 가린 자리 아래에 한국어로 다시 쓴 답변이 붙습니다.
- 생각 과정, 명령 실행 결과, 앱의 요약 상자는 가리지 않습니다.
- `projects-workspace`의 Bash 검사는 흔한 명령(리다이렉션, `mkdir`, `cp`, `git clone`, `npm init` 등)만 잡습니다. 스크립트 안에서 직접 파일을 쓰는 경우는 막지 못합니다.
- 출력 스타일은 조사와 어미를 살려 쓰므로 토큰을 조금 더 씁니다.
- 훅은 `/compact`를 직접 실행할 수 없습니다. context-steward는 압축을 권하기만 하고, 실제 압축은 사용자가 `/compact`를 입력하거나 기본 자동 압축이 실행합니다.
- 훅은 컨텍스트 창 크기를 직접 받지 못해 추정합니다. 추정이 틀리면 `CLAUDE_CONTEXT_WINDOW`로 지정하세요.
- dev-flow에서 요청이 요구사항인지 판단하는 것은 Claude입니다. 훅은 판단을 건너뛰지 못하게 막을 뿐, 판단이 맞는지는 알지 못합니다.
- 구현 단계의 TDD 검사는 파일 경로와 테스트 종료 코드만 봅니다. 테스트가 의미 있는지, refactor에서 실제로 정리했는지는 판단하지 않습니다. red를 확인한 뒤에는 Bash로 파일을 바꾸는 것을 막지 않습니다.
- 서브에이전트를 구분하는 값(`agent_id`)과 세션 번호는 Claude Code가 훅에 넘겨 주는 값에 기댑니다.
- dev-flow의 결정 질문 검사는 문장 형태로 찾기 때문에, 결정이 아닌 질문을 잡거나 다른 표현을 놓칠 수 있습니다.

## 출처와 라이선스

- 이 저장소: MIT ([LICENSE](LICENSE))
- `korean-natural` 출력 스타일의 앞부분은 [snflkd/fluent-korean](https://github.com/snflkd/fluent-korean) (MIT) 원문을 그대로 사용했습니다.
- 번역투 치환 표와 점검 항목은 [urunimi/skills](https://github.com/urunimi/skills)의 korean-polish (Apache License 2.0)를 바탕으로 항목을 골라 고쳐 썼습니다.
- 두 원본의 라이선스 전문은 [plugins/daedalus/licenses/](plugins/daedalus/licenses/)에 있습니다.
