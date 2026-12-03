# AI 코딩 에이전트로 소프트웨어를 구현하는 절차 조사

- 조사일: 2026-12-03
- 범위: Claude Code 같은 AI 코딩 에이전트를 쓸 때의 작업 절차, 여러 에이전트 운용, 검증, git 관행
- 표기: **[사실]** 은 1차 자료에서 확인한 내용, **[의견]** 은 저자 개인의 주장이나 업체 자체 조사, **[제안]** 은 이 보고서가 우리 하네스에 권하는 내용

---

## 1. 핵심 요약

1. Anthropic 공식 문서의 중심 원칙은 세 가지입니다. 저장소에 없는 정보를 알려 주고, 통과/실패로 답하는 검증 수단을 주고, 예외가 없어야 하는 규칙은 CLAUDE.md가 아니라 훅·deny 규칙으로 강제합니다.
2. 흐름은 "인터뷰 → 명세 파일 → 새 세션에서 계획 → 구현 → 검증 → 커밋/PR"이고, 계획은 "대화를 보지 않은 사람도 구현할 수 있는 수준"이 될 때까지 다듬습니다.
3. Spec Kit과 Kiro는 모두 "요구사항 → 설계/계획 → 작업 목록 → 구현"으로 나누고, 작업마다 파일 경로와 병렬 가능 표시(`[P]`)나 의존성 그래프(웨이브)를 둡니다.
4. 병렬 판단 기준은 어디서나 같습니다. **서로 다른 파일을 건드리고 미완료 작업에 의존하지 않으면 병렬**, 같은 파일을 건드리거나 의존이 있으면 직렬입니다.
5. 다중 에이전트는 토큰을 많이 씁니다(채팅 대비 약 15배). Anthropic은 코딩이 리서치보다 병렬화할 부분이 적다고 밝혔고, 공식 문서는 동시 3~5개, Anthropic 플레이북은 2~3개 세션부터 시작하라고 권합니다.
6. 병렬 작업의 실제 병목은 사람의 리뷰입니다. 명세가 분명한 작업만 병렬로 돌려야 리뷰 비용이 줄어듭니다.
7. 검증은 "에이전트가 스스로 돌리는 테스트 + 작성 과정을 보지 않은 독립 리뷰어 + 사람의 머지 승인" 세 겹으로 둡니다. 리뷰어에게는 "스타일은 건너뛰라"고 해야 과잉 수정을 막습니다.
8. git은 작업(기능) 하나마다 설명이 담긴 커밋을 남기고, 에이전트는 자기 브랜치에만 push하며, PR 승인과 머지는 사람이 합니다(GitHub Copilot의 기본 보호 장치가 좋은 본보기).
9. 대표 실패는 한 번에 너무 많이 하기, 테스트 없이 "완료" 선언, 하위 에이전트 사이의 암묵적 가정 충돌, 과도한 에이전트 생성, 같은 파일 동시 수정입니다.

---

## 2. 주제별 상세

### 2.1 Anthropic 공식 자료

**(1) Claude Code best practices (현재 공식 문서)** [사실]
- 지시를 두 종류로 나눕니다. 프롬프트·CLAUDE.md·스킬은 모델이 판단하는 **비결정적** 지시이고, 훅·deny 규칙·관리 설정은 하네스가 항상 실행하는 **결정적** 지시입니다. CLAUDE.md에 강조를 거듭해도 지켜지지 않는 줄은 훅으로 옮기라고 합니다. 반대로 단순 선호를 훅으로 만들면 지우라고 합니다. 강제 규칙이 40개쯤 되면 대부분 선호일 가능성이 크다고 경고합니다.
- 요구사항이 불분명하면 Claude에게 인터뷰를 시켜 `SPEC.md`를 쓰게 하고, **새 세션을 열어** 그 명세로 구현을 시작하라고 권합니다. 깨끗한 컨텍스트와 글로 적힌 완료 정의를 갖고 시작하기 위해서입니다.
- CLAUDE.md는 짧게(메모리 가이드 기준 200줄 미만) 유지하고, 코드를 읽어서 알 수 없는 것만 적습니다. 가장 유용한 한 줄은 검증 명령(테스트·타입체크·린트)입니다.
- "Claude는 일이 끝나 보이면 멈춘다"며 통과/실패로 답하는 검증 수단을 주라고 합니다. 강도는 프롬프트 지시 → `/goal` → `Stop` 훅(종료 코드 2면 계속 작업) → 독립 리뷰 순으로 강해집니다. 어떤 방식이든 "모두 통과"라는 말 대신 **실행한 명령과 출력이라는 증거**를 요구하라고 합니다.
- 명세 대비 리뷰 프롬프트 예시에 "스타일은 건너뛰라"를 꼭 넣으라고 합니다. 문제를 찾으라고 하면 리뷰어는 언제나 뭔가를 찾아내고, 그걸 다 고치면 불필요한 추상화와 일어날 수 없는 경우의 테스트가 생긴다는 이유입니다.
- 읽기 전용 리뷰어 서브에이전트(`tools: Read, Grep, Glob`)를 `.claude/agents/`에 정의하는 예를 듭니다. 도구 제한은 프롬프트 요청이 아니라 하네스가 강제합니다.
- 서브에이전트 비용: 각자 토큰을 쓰고, 새 서브에이전트는 맥락을 다시 모아야 해서 오히려 느릴 수 있으며, 같은 모델에 같은 일을 맡기면 "더 똑똑한 답"이 나오지는 않습니다. 이득은 병렬성, 긴 출력 격리, 독립 리뷰, 도구 제한입니다.
- 같은 것을 두 번 고쳐도 틀리면 세 번째 교정 대신 `/clear` 후 배운 점을 담은 새 프롬프트를 쓰라고 합니다. 체크포인트는 Bash로 바꾼 파일은 복구하지 못하므로 git을 대신하지 못합니다.
- 무인 실행 전 다섯 가지 질문: 완료 조건을 아는가, 스스로 검증할 수 있는가, 무엇을 건드려도 되는가(권한·worktree·push 가능한 브랜치 하나), 무엇이 멈추게 하는가(`--max-turns`, `--max-budget-usd`), 결과는 어디로 가고 누가 승인하는가(PR과 사람의 머지 승인).
- headless 실행은 `claude -p`에 `--allowedTools`, `--permission-mode dontAsk`, `--max-turns`, `--output-format json`을 붙입니다. 먼저 세 개 파일로 시험한 뒤 나머지를 돌리라고 합니다.
- 병렬 세션은 `claude -w <이름>`으로 worktree마다 분리합니다. worktree에는 gitignore된 파일과 의존성이 없으므로 `.worktreeinclude`나 설치 명령을 준비해야 합니다. `/batch`는 큰 기계적 변경을 5~30개 단위로 나눠 계획을 보여 주고, 승인 후 단위마다 worktree에서 작업해 PR을 엽니다. 메인 브랜치는 작업이 우회할 수 없는 브랜치 규칙으로 보호하라고 합니다.
- 출처: https://code.claude.com/docs/en/best-practices

**(2) 원래 블로그 글(2025년 4월)과 공통 워크플로 문서** [사실, 2차 확인]
- 원래 글은 "탐색 → 계획 → 구현 → 커밋" 흐름을 제시했습니다. 먼저 관련 파일을 읽게 하되 코드는 아직 쓰지 말라고 하고, 계획을 세운 뒤 구현하고, 마지막에 커밋과 PR을 만듭니다. 테스트 우선 흐름은 "테스트 작성 → 실패 확인 → 구현 → 통과"이며, 과적합을 막기 위해 별도 서브에이전트로 확인하라고 했습니다. 이 글은 지금 공식 문서로 옮겨졌습니다(원문 URL은 문서로 리디렉션됨).
- 현재 공통 워크플로 문서는 계획 모드(`--permission-mode plan`, 승인 전까지 편집 없음), worktree 병렬 세션, 서브에이전트에 조사 위임, `-p` 파이프 실행을 안내합니다. PR은 `gh pr create`로 만들며, 제출 전에 Claude에게 위험 요소를 짚게 하라고 합니다.
- 출처: https://code.claude.com/docs/en/common-workflows , https://rits.shanghai.nyu.edu/ai/unlocking-efficiency-best-practices-for-agentic-coding-with-claude-code/

**(3) The AI-native SDLC playbook (Anthropic, 2026-08-21)** [사실]
- 단계마다 산출물을 커밋하고 다음 단계가 그것을 읽습니다. 커밋 이력이 감사 기록이 됩니다. `intent.md` → `spec.md` → `plan.md` 순으로 만듭니다.
- 계획 모드에서 시작해 "대화를 본 적 없는 사람이 계획만 보고 구현할 수 있을 때까지" 다듬고 `plan.md`로 커밋합니다. 구현이 계획에서 벗어나면 같은 커밋에서 `plan.md`를 고치고, 훅으로 강제할 수 있다고 합니다. 승인된 계획 없이는 구현하지 않습니다.
- 다른 파일을 건드리는 작업은 병렬, 파일을 공유하는 작업은 한 세션에서 직렬로 합니다. 병렬 작업마다 worktree를 하나씩 줍니다. **두세 개 세션부터 시작하고 리뷰가 따라갈 수 있을 때만 늘리라고** 합니다.
- 버그 수정은 실패하는 테스트를 먼저 커밋하고 테스트는 건드리지 않은 채 코드를 고칩니다. 수정 중 테스트 편집을 막는 훅을 둘 수 있습니다.
- PR 리뷰는 `REVIEW.md`에 버그·보안·명세/계획 준수의 세 단계를 정하고, 사소한 지적은 리뷰당 5개로 제한합니다. AI 리뷰 결과만으로 승인하거나 막지 않고, 브랜치 보호로 코드 소유자 승인을 요구합니다. 두 번 지적된 실수는 CLAUDE.md에 넣습니다.
- 출처: https://claude.com/resources/articles/the-ai-native-sdlc-playbook

**(4) How Anthropic teams use Claude Code** [사실]
- 보안 팀은 의사코드를 먼저 받고, 테스트 주도로 Claude를 이끌며 주기적으로 점검합니다. 제품 디자인 팀은 "코드 작성 → 테스트 실행 → 반복"의 자율 루프를 돌린 뒤 사람이 검토하고, GitHub Actions로 PR 코멘트 처리를 자동화합니다. 그로스 마케팅 팀은 역할이 나뉜 서브에이전트 두 개를 씁니다.
- 출처: https://claude.com/blog/how-anthropic-teams-use-claude-code

**(5) Multi-agent research system** [사실]
- 리드 에이전트가 전략을 세우고 서브에이전트를 병렬로 띄우는 오케스트레이터-워커 구조입니다. 위임할 때는 **목표, 출력 형식, 사용할 도구와 출처, 작업 경계**를 반드시 줍니다. 짧은 지시만 주었을 때 서브에이전트들이 같은 일을 중복했습니다.
- 규모 규칙을 프롬프트에 넣었습니다: 단순 질문은 에이전트 1개, 비교는 2~4개, 복잡한 조사는 10개 이상. 초기에는 단순 질문에도 50개를 띄우는 과잉 투자 실패가 있었습니다.
- 토큰: 에이전트는 채팅의 약 4배, 다중 에이전트는 약 15배. 내부 평가에서 단일 에이전트보다 90.2% 좋았지만, 성능 차이의 80%를 토큰 사용량 자체가 설명했습니다.
- **맞지 않는 경우**: 모든 에이전트가 같은 맥락을 공유해야 하는 일, 에이전트 사이 의존이 많은 일, 그리고 "대부분의 코딩 작업"은 리서치보다 병렬화할 부분이 적다고 명시합니다.
- 결과는 파일 시스템에 저장하고 리드에게는 가벼운 참조만 넘겨 "전언 게임"을 피합니다. 리드는 서브에이전트 묶음이 끝날 때까지 기다리는 동기 방식이어서 병목이 생깁니다.
- 출처: https://www.anthropic.com/engineering/multi-agent-research-system

**(6) Effective context engineering** [사실]
- 컨텍스트가 길어질수록 회상 정확도가 떨어지는 "context rot"이 있고, 컨텍스트는 한정된 주의력 예산입니다. 목표는 "원하는 결과를 낼 가능성을 최대로 하는 가장 작은 고신호 토큰 집합"입니다.
- 긴 작업 기법은 압축(compaction), 구조화된 메모(할 일 목록, `NOTES.md`), 서브에이전트(수만 토큰을 탐색하고 1,000~2,000 토큰 요약만 반환) 세 가지입니다. 명확한 이정표가 있는 반복 개발에는 메모 방식이 맞다고 합니다.
- 출처: https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents

**(7) Effective harnesses for long-running agents (2025-11)** [사실]
- 실패 두 가지: 한 번에 너무 많이 하다가 반쯤 만든 상태로 맥락이 끊김, 진행된 것을 보고 일이 끝났다고 선언함.
- 해법: 첫 세션의 초기화 에이전트가 기능 목록(예시에서 200개 이상, 모두 "실패"로 시작), `init.sh`, 진행 기록 파일, 첫 커밋을 만듭니다. 이후 코딩 에이전트는 **한 번에 기능 하나**만 하고, 끝날 때 설명이 담긴 커밋과 진행 기록을 남깁니다.
- 기능 목록은 마크다운이 아니라 JSON으로 두었습니다. 모델이 함부로 고쳐 쓸 가능성이 낮기 때문입니다. 에이전트는 `passes` 값만 바꿀 수 있고 테스트를 지우거나 고치면 안 됩니다.
- 세션 시작 루틴: 작업 디렉터리 확인 → git log와 진행 기록 읽기 → 미완료 최우선 기능 선택 → 앱을 띄워 기본 종단 테스트로 이전 세션이 남긴 버그 확인.
- 단위 테스트나 curl만으로 완료 처리하는 문제가 있었고, 브라우저 자동화로 사용자처럼 테스트하게 하자 크게 좋아졌습니다.
- 출처: https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents

**(8) 병렬 Claude로 C 컴파일러 만들기** [사실]
- 에이전트 16개가 오케스트레이터 없이 약 2주, 약 2,000세션, 약 2만 달러로 10만 줄 규모의 컴파일러를 만들었습니다.
- 각 에이전트는 자기 컨테이너에서 저장소를 복제하고, `current_tasks/`에 잠금 파일을 써서 작업을 선점했습니다. 충돌하면 git 동기화가 늦은 쪽을 다른 작업으로 밀어냈습니다. 머지 충돌은 잦았지만 Claude가 처리했습니다.
- 테스트는 거의 완벽해야 합니다. 자율 에이전트는 검증기가 정의한 문제를 풀 뿐이기 때문입니다. 출력은 몇 줄로 줄이고 상세는 로그 파일로, 오류는 한 줄에 `ERROR`를 붙여 grep으로 찾게 했습니다. 새 기능이 기존 기능을 자꾸 깨서 나중에 엄격한 CI를 추가했습니다.
- 독립 실패 테스트가 많을 때는 병렬이 잘 됐지만, 커널 빌드 같은 하나의 큰 작업에서는 16개가 모두 같은 버그에 매달렸습니다. 정답 기준(GCC)을 써서 문제를 쪼갠 뒤에야 병렬이 다시 작동했습니다. 중복 제거, 성능, 문서 같은 역할 특화 에이전트도 두었습니다.
- 출처: https://www.anthropic.com/engineering/building-c-compiler

**(9) Building effective agents** [사실]
- 가장 단순한 방법에서 시작해 필요할 때만 복잡도를 올리라고 합니다. 오케스트레이터-워커는 하위 작업을 미리 정할 수 없을 때(예: 여러 파일을 바꾸는 코딩) 쓰고, 단계 사이에 프로그램으로 검사하는 "게이트"를 둘 수 있습니다. 에이전트는 매 단계 환경에서 실제 결과(테스트 실행 등)를 받아야 하고 최대 반복 횟수 같은 정지 조건이 필요합니다.
- 출처: https://www.anthropic.com/engineering/building-effective-agents

### 2.2 명세 중심 개발(spec-driven development)

**GitHub Spec Kit** [사실]
- 흐름: constitution(프로젝트 원칙) → specify → clarify → plan → tasks → (analyze) → implement. 최신 README는 명령 이름을 `/speckit-specify` 형태로 바꾸고 구현 후 확인 단계 `/speckit-converge`를 추가했습니다. 버전마다 명령 이름이 다릅니다.
- specify는 기존 명세 번호를 훑어 다음 번호를 정하고 `003-chat-system` 같은 **기능 브랜치를 자동으로 만든 뒤** `specs/<브랜치 이름>/`에 산출물을 둡니다. 산출물은 `spec.md`, `plan.md`, `research.md`, `data-model.md`, `contracts/`, `quickstart.md`, `tasks.md`입니다.
- 모호한 부분은 추측하지 않고 `[NEEDS CLARIFICATION: 질문]`으로 표시하며, 남아 있으면 안 됩니다.
- clarify는 **최대 5개 질문을 한 번에 하나씩** 묻고, 객관식이면 추천안과 이유를 함께 보여 줍니다. 답은 명세의 `## Clarifications` 절에 날짜별로 기록하고 관련 절에 바로 반영합니다. 계획 단계 전에 실행합니다.
- tasks 형식은 `T001 [P] [US1] 설명(정확한 파일 경로 포함)`입니다. `[P]`는 **다른 파일을 건드리고 미완료 작업에 의존하지 않는** 작업입니다. 단계는 준비 → 기반(모든 사용자 스토리를 막는 선행 작업) → 우선순위별 사용자 스토리 → 마무리입니다. 스토리마다 독립 테스트와 점검 지점이 있고, 테스트를 쓰는 경우 먼저 써서 실패를 확인합니다. 템플릿 주석에 "작업 하나 또는 논리적 묶음마다 커밋", "병렬 작업끼리 같은 파일 충돌 금지"가 있습니다.
- implement는 단계를 차례로 끝내고, `[P]` 작업만 함께 돌리며, **같은 파일을 건드리는 작업은 직렬**로 합니다. 직렬 작업이 실패하면 멈추고, 병렬 작업 하나가 실패하면 나머지는 계속한 뒤 보고합니다. 끝난 작업은 `tasks.md`에 `[X]`로 표시합니다. 체크리스트에 미완료 항목이 있으면 진행 여부를 묻습니다. 커밋이나 PR은 implement 명령이 직접 하지 않습니다.
- constitution 예시의 제3조는 "테스트 우선"을 협상 불가로 두고, 단순성(초기 프로젝트 3개 이하)과 과도한 추상화 금지 조항이 있습니다.
- 출처: https://github.com/github/spec-kit , https://github.com/github/spec-kit/blob/main/spec-driven.md , 템플릿 `templates/tasks-template.md`, `templates/commands/clarify.md`, `templates/commands/implement.md`

**AWS Kiro** [사실]
- 기능 명세는 `requirements.md`(EARS 표기: "WHEN 조건 THE SYSTEM SHALL 동작") → `design.md`(아키텍처, 순서도, 데이터 흐름, 오류 처리, 테스트 전략) → `tasks.md`입니다. 요구사항 우선과 설계 우선 두 흐름이 있고, 단계 사이 승인 없이 한 번에 만드는 Quick Spec도 있습니다.
- 전체 작업 실행 시 **의존성 그래프를 만들어 웨이브로 묶습니다**. 웨이브 1은 의존이 없는 작업, 다음 웨이브는 앞 웨이브로 의존이 풀린 작업이며, 웨이브는 차례로, 웨이브 안의 작업은 동시에 실행합니다.
- 버그 수정 명세는 현재 동작, 기대 동작, **바뀌면 안 되는 동작**을 적습니다.
- 출처: https://kiro.dev/docs/specs/ , https://kiro.dev/docs/specs/feature-specs/

**비판적 시각 (Birgitta Böckeler, Thoughtworks, 2025-10)** [의견]
- Kiro는 작은 버그 하나를 사용자 스토리 4개, 수용 기준 16개로 부풀렸고, Spec Kit은 중간 크기 기능에도 과했다고 평가합니다. 반복적인 마크다운이 많아 리뷰가 지루하고, 에이전트가 지시를 무시하거나 과하게 따르는 일이 있어 "통제한다는 착각"을 줄 수 있다고 봅니다. 결론은 명세를 먼저 생각하는 것은 가치 있지만, 문제 크기에 맞춰 절차를 줄여야 한다는 것입니다.
- 출처: https://martinfowler.com/articles/exploring-gen-ai/sdd-3-tools.html

### 2.3 여러 에이전트를 함께 쓰는 방법

**병렬과 직렬 판단 기준** [사실]
- Spec Kit·Kiro·Anthropic 플레이북·agent teams 문서가 같은 기준을 씁니다. 다른 파일, 의존 없음이면 병렬, 같은 파일이나 의존이 있으면 직렬. 하나의 거대한 문제는 먼저 쪼갤 수단(정답 기준, 테스트 분할)이 있어야 병렬이 됩니다(C 컴파일러 사례).
- 다중 에이전트 실패를 분류한 연구(Cemri 외, MAST)는 7개 프레임워크의 실행 기록 1,600건 이상을 분석해 실패 유형 14개를 시스템 설계 문제, 에이전트 사이 불일치, 작업 검증 부족의 세 범주로 묶었습니다. 다중 에이전트가 단일 에이전트보다 나은 성과를 내지 못하는 경우가 많다는 문제의식에서 출발한 연구입니다. [사실, 논문 초록 기준]
- Cognition의 Walden Yan은 하위 에이전트가 각자 암묵적 결정을 내려 결과가 어긋나는 문제를 들어, 기본은 단일 흐름 에이전트로 하라고 주장합니다(2025-06). 예: Flappy Bird를 배경과 새로 나눴더니 서로 다른 게임 스타일이 나옴. [의견]

**Claude Code에서의 병렬 수단** [사실]
- 서브에이전트: 결과를 호출자에게 요약해 돌려줍니다. 기본 동시 실행 한도는 최소 20개이고 `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS`로 바꿀 수 있습니다(v2.1.217 이상). 중첩은 기본 3단계까지이고 `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH`로 조절합니다. 메인 대화에서 띄운 사용자 정의 서브에이전트는 기본적으로 백그라운드에서 돕니다.
- `isolation: worktree`: 임시 worktree에서 실행하며, Bash가 메인 체크아웃으로 나가는 것을 막습니다. **기본적으로 부모 세션의 HEAD가 아니라 기본 브랜치에서 갈라집니다.** 변경이 없으면 worktree를 지울 수 있습니다.
- agent teams(실험 기능): 공유 작업 목록, 의존 작업 자동 차단 해제, 파일 잠금으로 작업 선점, 팀원끼리 메시지. 권장은 **팀원 3~5명, 팀원당 작업 5~6개**, "집중한 3명이 흩어진 5명보다 낫다", 같은 파일을 두 명이 고치면 덮어쓰므로 **팀원마다 다른 파일 묶음을 소유**하게 하라고 합니다. 작업 크기는 함수 하나, 테스트 파일 하나처럼 결과물이 분명한 단위가 적당합니다. `TaskCompleted`, `TeammateIdle` 훅으로 품질 관문을 둘 수 있습니다. 한계: 재개 시 팀원이 복구되지 않음, 작업 상태 갱신이 늦어 후속 작업이 막힘, 리드가 기다리지 않고 직접 구현하거나 일찍 끝냈다고 판단함. 코드 작성보다 조사와 리뷰부터 시작하라고 권합니다.
- 출처: https://code.claude.com/docs/en/sub-agents , https://code.claude.com/docs/en/agent-teams

**결과 통합과 리뷰 병목** [사실/의견]
- 결과물은 파일에 쓰고 참조만 넘깁니다(Anthropic 리서치 시스템). 서브에이전트 결과가 길면 메인 컨텍스트를 채우므로 짧은 요약을 요구합니다(공식 문서).
- Simon Willison은 사람이 한 번에 제대로 리뷰할 수 있는 큰 변경은 하나뿐이라며, 병렬로 돌릴 만한 일은 조사, 작은 유지보수, **이미 문제·접근법·명세를 정해 둔 작업**이라고 말합니다(2025-10). [의견]
- 출처: https://simonwillison.net/2025/Oct/5/parallel-coding-agents/ , https://cognition.com/blog/dont-build-multi-agents

### 2.4 AI가 만든 코드의 검증

- **스스로 돌릴 수 있는 검사**: 테스트, 빌드 종료 코드, 린터, 기대 출력 비교 스크립트, 화면 캡처. 종료 시점은 `Stop` 훅으로 강제할 수 있습니다(같은 차단이 8번 연속이면 하네스가 종료를 허용). [사실, 공식 문서]
- **테스트를 지키기**: 실패 테스트를 먼저 커밋하고 테스트는 고치지 않음(플레이북), 기능 목록의 테스트 삭제·수정 금지(장기 실행 하네스). 테스트가 허술하면 에이전트는 허술한 문제를 풉니다(C 컴파일러). [사실]
- **종단 검증**: 단위 테스트만으로 완료를 선언하는 경향이 있어, 실제 사용자처럼 브라우저로 확인하게 하면 결과가 크게 좋아졌습니다. [사실]
- **독립 리뷰**: 작성 과정을 보지 않은 서브에이전트나 별도 세션이 명세 대비로 검토하고, 정확성에 영향 있는 빈틈만 보고합니다. [사실]
- **사람이 필요한 지점**: 명세 승인, 계획 승인, 되돌릴 수 없는 일(머지, 배포)의 승인. GitHub Copilot은 초안 PR만 만들고 스스로 승인·머지할 수 없으며, **요청한 사람도 승인할 수 없고**, Actions 워크플로는 쓰기 권한자가 승인해야 돌아갑니다. [사실]
- **작은 diff**: DORA 2025 보고서는 AI를 "증폭기"로 보고, 작은 배치로 일하기를 AI 효과를 키우는 7가지 역량 중 하나로 꼽습니다. AI는 리뷰와 테스트가 어려운 큰 코드 덩어리를 쉽게 만들기 때문입니다. [사실, 조사 보고서]
- **품질 수치**: CodeRabbit은 AI가 함께 쓴 PR 320개와 사람만 쓴 PR 150개를 비교해 이슈가 약 1.7배 많다고 했습니다. 표본이 작고 AI 리뷰 제품을 파는 회사의 조사입니다. [의견에 가까운 업체 자료] METR의 무작위 대조 실험(2025-07, 숙련 개발자 16명, 작업 246개)에서는 AI를 쓴 쪽이 19% 더 오래 걸렸는데 본인들은 20% 빨라졌다고 느꼈습니다. 2025년 초 도구 기준이며 일반화에 한계가 있습니다. [사실, 연구]
- 출처: https://code.claude.com/docs/en/best-practices , https://docs.github.com/en/copilot/concepts/agents/coding-agent/risks-and-mitigations , https://dora.dev/dora-report-2025/ , https://cloud.google.com/blog/products/ai-machine-learning/from-adoption-to-impact-putting-the-dora-ai-capabilities-model-to-work , https://www.coderabbit.ai/blog/state-of-AI-vs-human-code-generation-report , https://metr.org/blog/2025-07-10-early-2025-ai-experienced-os-dev-study/

### 2.5 AI 에이전트와 git

- **커밋 단위**: 기능 하나를 끝낼 때마다 설명이 담긴 커밋(장기 실행 하네스), 작업 하나 또는 논리적 묶음마다 커밋(Spec Kit). 깨끗하고 머지 가능한 상태로 끝내야 다음 세션이 git으로 되돌리거나 복구할 수 있습니다. [사실]
- **자동 커밋 사례 (Aider)**: 편집할 때마다 자동 커밋하고, 사용자가 이미 고쳐 둔 파일은 **먼저 따로 커밋**해 사람 작업과 에이전트 작업을 섞지 않습니다. 메시지는 기본적으로 Conventional Commits 형식이고, `/undo`로 마지막 변경을 되돌립니다. 작성자 이름에 표시를 붙이거나 `Co-authored-by` 꼬리말을 넣어 출처를 남깁니다. 기본적으로 pre-commit 훅을 건너뛰므로 옵션으로 켜야 합니다. [사실]
- **브랜치와 권한 (Copilot)**: 에이전트는 새 `copilot/` 브랜치나 지정된 PR 브랜치 하나에만 push하고, 브랜치 보호와 필수 검사는 그대로 적용됩니다. 커밋은 에이전트가 작성자, 요청자가 공동 작성자이며, 커밋 메시지에서 작업 기록으로 연결됩니다. 작업 하나에 PR 하나입니다. [사실]
- **브랜치 전략**: Spec Kit은 기능마다 번호 붙은 브랜치를 만들고, `/batch`는 단위마다 worktree와 PR을 만듭니다. Anthropic 문서는 무인 작업 전에 메인 브랜치를 작업이 우회할 수 없는 규칙으로 보호하라고 합니다. [사실]
- **되돌리기**: Claude Code 체크포인트는 Bash로 바뀐 파일을 복구하지 못하므로 git과 함께 씁니다. 작은 커밋이 있어야 `git revert`로 작업 단위만 되돌릴 수 있습니다. [사실]
- 출처: https://aider.chat/docs/git.html , https://docs.github.com/en/copilot/concepts/agents/coding-agent/about-coding-agent , https://code.claude.com/docs/en/best-practices

### 2.6 실패 사례와 주의점

| 실패 | 근거 | 대응 |
|---|---|---|
| 한 번에 너무 많이 해서 맥락이 끊기고 반쯤 만든 상태가 남음 | 장기 실행 하네스 | 작업 하나씩, 끝날 때 커밋과 진행 기록 |
| 테스트 없이 또는 단위 테스트만으로 "완료" 선언 | 장기 실행 하네스, 공식 문서 | 검증 명령, `Stop` 훅, 실행 증거 요구 |
| 짧은 위임 지시로 중복 작업·오해 | 리서치 시스템 | 목표·출력 형식·도구·경계를 담은 지시 |
| 단순 작업에 에이전트 50개 | 리서치 시스템 | 복잡도별 개수 규칙 |
| 하위 에이전트들의 암묵적 가정 충돌 | Cognition | 공통 명세·인터페이스를 먼저 확정, 직렬화 |
| 같은 파일 동시 수정으로 덮어쓰기 | agent teams 문서, Spec Kit | 파일 소유권, worktree, 같은 파일은 직렬 |
| 큰 문제 하나에 모든 에이전트가 몰림 | C 컴파일러 | 문제를 쪼갤 기준을 먼저 마련 |
| 새 기능이 기존 기능을 깨뜨림 | C 컴파일러 | 엄격한 CI를 처음부터 |
| 리더가 기다리지 않고 직접 구현, 일찍 끝냄 | agent teams 문서 | 오케스트레이터의 편집 차단, 완료 조건 검사 |
| 리뷰어 지적을 다 고쳐 과잉 설계 | 공식 문서 | "스타일 제외, 정확성만" |
| 명세 절차가 작은 일에 과함 | Böckeler | 작업 크기에 따라 절차 축소 |
| 사람이 리뷰를 못 따라감 | Willison, 플레이북 | 2~3개부터, 리뷰 속도에 맞춰 확장 |
| AI 도움이 빠르다고 착각 | METR | 시간·결과를 실제로 측정 |

---

## 3. 우리 하네스에 주는 시사점

아래는 모두 **[제안]** 입니다. 근거가 된 자료를 괄호에 적었습니다.

### 3.1 단계 관문 전체 그림

| 단계 | 산출물 | 넘어가는 조건(관문) | 강제 방식 |
|---|---|---|---|
| 인터뷰 완료 | 명세 초안 | 미해결 질문 0개 | 기존 하네스 |
| 이슈·브랜치 | GitHub 이슈, 기능 브랜치 | 이슈 번호가 있는 브랜치 | 훅 |
| 구현 계획 | `plan.md` + 작업 목록 JSON | 사용자 승인, 검증 스크립트 통과 | 훅 + 사용자 확인 |
| 구현 | 작업별 커밋 | 작업별 검증 명령 통과, 독립 리뷰 통과 | 훅 |
| PR | 초안 PR → 리뷰 요청 | 모든 작업 완료, 전체 테스트 통과 | 훅, 머지는 사람 |

결정적 강제(훅)는 "예외가 없는 규칙"에만 쓰고 나머지는 지시문으로 둡니다(공식 문서의 결정적/비결정적 구분).

### 3.2 이슈와 브랜치 단계

- 인터뷰 결과를 이슈 본문으로 옮깁니다. 항목: 목표, 범위 밖, 수용 기준(EARS처럼 "~일 때 시스템은 ~한다" 형태의 검증 가능한 문장), 바뀌면 안 되는 동작(Kiro 버그 명세), 검증 명령, 결정 기록(Spec Kit의 Clarifications처럼 질문과 답). (Spec Kit, Kiro)
- 명세 원문은 저장소에도 커밋해 이슈와 서로 번호를 참조하게 합니다. 이슈와 저장소 중 무엇이 기준인지 한쪽으로 정합니다. (플레이북의 "출처 하나 지정, 최소한 상호 연결")
- 브랜치 이름은 `feat/<이슈번호>-<짧은-이름>`처럼 이슈 번호를 넣습니다. 기본 브랜치에서 파일을 편집하려 하면 훅이 막습니다. (Spec Kit 자동 브랜치, 공식 문서의 메인 보호)
- 작업 크기에 따라 절차를 줄이는 "가벼운 경로"를 둡니다. 예: 파일 1~2개, 수용 기준 3개 이하인 일은 계획 에이전트와 병렬화를 건너뛰고 단일 세션으로 처리. (Böckeler 비판, Kiro Quick Spec, 공식 문서의 계획 모드 오버헤드)
- 구현은 **새 세션 또는 새 에이전트**가 이슈만 읽고 시작하게 해서, 인터뷰 대화가 구현 컨텍스트를 흐리지 않게 합니다. (공식 문서의 SPEC.md 후 새 세션)

### 3.3 구현 계획 에이전트

- 읽기 전용 에이전트(`tools: Read, Grep, Glob` 정도)로 정의합니다. 계획 단계에서 코드를 고치지 못하게 하네스가 막습니다. (공식 문서의 리뷰어 예시, 계획 모드)
- 출력은 사람이 읽는 `plan.md`와 기계가 읽는 작업 목록 JSON 두 가지입니다. JSON이 상태 관리에 안전합니다. (장기 실행 하네스)
- 작업 하나에 담을 필드: ID, 목표, **소유 파일 목록(수정 가능 경로)**, 읽기만 할 파일, 의존 작업 ID, 검증 명령, 완료 조건(이슈의 어떤 수용 기준을 만족하는지), 상태.
- 순서 규칙: 준비 → 기반(공유 타입·인터페이스·스키마) → 기능 → 마무리. 공유 인터페이스를 먼저 직렬로 확정해야 병렬 작업자들의 암묵적 가정 충돌이 줄어듭니다. (Spec Kit 단계, Cognition)
- 병렬 판정은 **결정적 스크립트**로 합니다: 의존 그래프에서 웨이브를 계산하고, 같은 웨이브 안에서 소유 파일이 겹치면 계획을 거부합니다. 순환 의존도 거부합니다. 훅에서 이 스크립트를 돌리면 계획 에이전트의 판단 실수를 막을 수 있습니다. (Kiro 웨이브, Spec Kit `[P]` 정의)
- 작업 크기는 "커밋 하나로 설명할 수 있고 검증 명령 하나로 확인되는 단위"로 합니다. 너무 잘면 조정 비용이 이득보다 큽니다. (agent teams 문서의 작업 크기, DORA 작은 배치)
- 계획은 사용자 승인 후에만 구현으로 넘어갑니다. 구현 중 계획이 바뀌면 `plan.md`를 같은 커밋에서 고칩니다. (플레이북)

### 3.4 에이전트 오케스트레이션

- **메인 세션은 편집 금지**: 메인 세션의 `Edit`/`Write`와 소스 파일을 바꾸는 Bash를 훅으로 막고, 서브에이전트에서 온 호출만 허용합니다. 리더가 기다리지 않고 직접 구현하는 실패를 구조적으로 막습니다. (agent teams 문서의 실패 사례) 단, 훅 입력에서 메인과 서브에이전트를 구분할 필드가 있는지는 이번 조사에서 확인하지 못했으므로 먼저 확인해야 합니다.
- **동시 5개 제한**: 하드 상한은 `CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS=5`로 둡니다(공식 설정, v2.1.217 이상). 5개를 넘기려면 사용자가 이 값을 직접 바꾸게 하거나, 에이전트 호출 전 훅이 실행 중 개수를 세어 넘으면 막고 승인을 요청하는 메시지를 내도록 합니다. 승인은 반드시 사용자 입력으로만 받습니다. 기본 운영은 2~3개에서 시작하는 것이 근거에 맞습니다. (플레이북, agent teams 3~5명, 리서치 시스템 3~5개 병렬)
- **subagent를 기본으로, agent teams는 보류**: agent teams는 실험 기능이고 재개 시 팀원이 복구되지 않으며 작업 상태 갱신이 늦는 한계가 있습니다. 오케스트레이터가 작업 목록 JSON을 직접 관리하는 편이 예측 가능합니다. (agent teams 문서)
- **worktree 격리**: 병렬 작업마다 worktree 하나. 주의할 점은 `isolation: worktree`가 **기본 브랜치에서 갈라진다**는 것입니다. 앞 웨이브 결과가 필요한 작업은 이것을 볼 수 없습니다. 따라서 오케스트레이터가 웨이브마다 기능 브랜치를 기준으로 `git worktree add`로 작업 브랜치(`feat/<이슈>-T003` 등)를 직접 만들고, 에이전트에게 그 경로를 넘기는 방식을 권합니다. `.worktreeinclude`와 의존성 설치 명령도 준비합니다. (서브에이전트 문서, 공식 문서)
- **위임 지시 템플릿**: 목표, 소유 파일(이 밖은 수정 금지), 참고할 명세·계획 경로, 검증 명령과 통과 기준, 출력 형식(짧은 요약 + 상세 보고 파일 경로), 정지 조건(최대 턴, 두 번 실패 시 보고하고 멈춤). (리서치 시스템의 4요소, 공식 문서의 무인 실행 5문항)
- **결과 통합**: 웨이브가 끝나면 작업 브랜치를 기능 브랜치에 차례로 머지하고, 머지 후 전체 테스트를 돌린 뒤 다음 웨이브를 시작합니다. 병렬 작업 하나가 실패하면 나머지는 마치고, 실패 작업에 의존하는 작업만 멈춥니다. (Spec Kit implement, Kiro 웨이브)
- **실패 처리**: 같은 작업이 두 번 실패하면 세 번째 재시도 대신 사용자에게 보고합니다. 재시도는 새 에이전트에 실패 원인을 담은 새 지시로 합니다. (공식 문서의 두 번 교정 규칙)
- **진행 기록**: 오케스트레이터는 작업 목록 JSON과 진행 기록 파일을 갱신해, 세션이 끊겨도 git log와 기록만으로 이어갈 수 있게 합니다. (장기 실행 하네스, 맥락 엔지니어링의 구조화된 메모)

### 3.5 자동 커밋과 PR

- **커밋 시점**: 작업 하나가 끝나고 그 작업의 검증 명령이 통과했을 때만 커밋합니다. `git commit` 전에 검증을 돌리는 훅으로 강제합니다. (장기 실행 하네스, Spec Kit 템플릿)
- **사람 작업과 분리**: 작업 시작 전에 커밋되지 않은 사용자 변경이 있으면 멈추고 묻습니다. 자동으로 섞지 않습니다. (Aider의 별도 커밋 방식을 참고하되 더 보수적으로)
- **커밋 메시지**: `유형(범위): 한국어 요약` + 본문에 작업 ID, 이슈 참조(`Refs #12`), 검증 명령 결과 요약 + `Co-Authored-By` 꼬리말. (Aider의 Conventional Commits, Copilot의 공동 작성자 표기)
- **PR 단위**: 이슈 하나에 PR 하나를 기본으로 하고, 작업마다 커밋을 쌓습니다. 첫 작업 커밋 후 **초안 PR**을 열어 진행을 보이게 하고, 모든 작업과 독립 리뷰가 끝나면 리뷰 요청 상태로 바꿉니다. 변경이 너무 커지면 이슈를 나눕니다. (Copilot 초안 PR, DORA 작은 배치) PR 크기 상한(예: 변경 400줄)은 공식 근거가 없는 우리 기준으로 정해야 합니다.
- **PR 본문**: `Closes #이슈`, 작업 체크리스트, 실행한 검증 명령과 출력, 수용 기준별 충족 여부, 위험 요소. (공식 문서의 증거 요구, 공통 워크플로의 위험 요소 정리)
- **독립 리뷰**: PR을 리뷰 요청 상태로 바꾸기 전에 읽기 전용 리뷰 에이전트가 이슈의 수용 기준 대비로 검토하고, 정확성 문제만 보고합니다. 지적이 반복되면 CLAUDE.md나 훅으로 옮깁니다. (공식 문서, 플레이북)
- **머지는 사람**: 자동 머지는 하지 않습니다. 메인 브랜치 보호(필수 검사, 승인 1명 이상)를 켜고, 에이전트의 강제 push를 deny 규칙으로 막습니다. (Copilot 보호 장치, 공식 문서)
- **되돌리기**: 작업 단위 커밋이므로 `git revert <커밋>`으로 작업 하나만 되돌릴 수 있습니다. 공유 브랜치의 이력 재작성은 금지합니다.

---

## 4. 출처 목록

Anthropic
- https://code.claude.com/docs/en/best-practices
- https://code.claude.com/docs/en/common-workflows
- https://code.claude.com/docs/en/sub-agents
- https://code.claude.com/docs/en/agent-teams
- https://www.anthropic.com/engineering/claude-code-best-practices (현재 위 문서로 리디렉션)
- https://claude.com/resources/articles/the-ai-native-sdlc-playbook
- https://claude.com/blog/how-anthropic-teams-use-claude-code
- https://www.anthropic.com/engineering/multi-agent-research-system
- https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents
- https://www.anthropic.com/engineering/effective-harnesses-for-long-running-agents
- https://www.anthropic.com/engineering/building-c-compiler
- https://www.anthropic.com/engineering/building-effective-agents

명세 중심 개발
- https://github.com/github/spec-kit
- https://github.com/github/spec-kit/blob/main/spec-driven.md
- https://raw.githubusercontent.com/github/spec-kit/main/templates/tasks-template.md
- https://raw.githubusercontent.com/github/spec-kit/main/templates/commands/clarify.md
- https://raw.githubusercontent.com/github/spec-kit/main/templates/commands/implement.md
- https://kiro.dev/docs/specs/
- https://kiro.dev/docs/specs/feature-specs/
- https://martinfowler.com/articles/exploring-gen-ai/sdd-3-tools.html

다중 에이전트, 검증, git
- https://cognition.com/blog/dont-build-multi-agents
- https://arxiv.org/abs/2503.13657
- https://simonwillison.net/2025/Oct/5/parallel-coding-agents/
- https://docs.github.com/en/copilot/concepts/agents/coding-agent/about-coding-agent
- https://docs.github.com/en/copilot/concepts/agents/coding-agent/risks-and-mitigations
- https://aider.chat/docs/git.html
- https://dora.dev/dora-report-2025/
- https://cloud.google.com/blog/products/ai-machine-learning/from-adoption-to-impact-putting-the-dora-ai-capabilities-model-to-work
- https://www.coderabbit.ai/blog/state-of-AI-vs-human-code-generation-report
- https://metr.org/blog/2025-07-10-early-2025-ai-experienced-os-dev-study/
- https://rits.shanghai.nyu.edu/ai/unlocking-efficiency-best-practices-for-agentic-coding-with-claude-code/ (2025년 4월 원 글의 2차 요약)
