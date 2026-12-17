# 구현 계획: 오케스트레이터와 TDD 구현 절차

요구사항: 구현 단계에서 메인 세션은 감독만 하고 구현은 서브에이전트에게 맡긴다. 동시 실행 서브에이전트는 5개까지이고 더 쓰려면 AskUserQuestion으로 승인받는다. 구현 전에 테스트할 수 있는 가장 작은 단위로 계획을 세우고, 직렬과 병렬을 나눠 맡긴다. 코드 단위는 red, green, refactor 순서를 훅이 확인한다.

모든 경로는 `plugins/daedalus/` 기준이다. 테스트는 그 폴더에서 실행한다.

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| U1 | 코드 | - | lib/Harness/DevFlow/PlanFile.pm, t/07-plan-file.t | prove -l t/07-plan-file.t |
| U2 | 코드 | - | lib/Harness/DevFlow/AgentSlots.pm, t/08-agent-slots.t | prove -l t/08-agent-slots.t |
| U3 | 코드 | - | lib/Harness/DevFlow/TddUnit.pm, t/09-tdd-unit.t | prove -l t/09-tdd-unit.t |
| U4 | 코드 | - | lib/Harness/Context.pm, lib/Harness/Result.pm, t/01-core.t | prove -l t/01-core.t |
| U5 | 코드 | - | lib/Harness/Module/DevFlow.pm, lib/Harness/DevFlow/Phase.pm, etc/modules.conf, hooks/hooks.json, t/03-devflow.t | prove -l t/03-devflow.t |
| U6 | 코드 | U1, U4, U5 | lib/Harness/DevFlow/Phase/Plan.pm, lib/Harness/DevFlow/MainPolicy.pm, lib/Harness/DevFlow/Protocol.pm, lib/Harness/DevFlow/Phase/Interview.pm, lib/Harness/Module/DevFlow.pm, etc/dev-flow.conf, t/03-devflow.t, t/06-interview.t, t/23-devflow-plan.t | prove -l t/23-devflow-plan.t t/06-interview.t t/03-devflow.t |
| U7 | 코드 | U6 | lib/Harness/DevFlow/Phase/Implement.pm, lib/Harness/Module/DevFlow.pm, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| U8 | 코드 | U2, U7 | lib/Harness/DevFlow/Phase/Implement.pm, lib/Harness/DevFlow/Protocol.pm, lib/Harness/Module/DevFlow.pm, etc/dev-flow.conf, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| U9 | 코드 | U3, U8 | lib/Harness/DevFlow/Phase/Implement.pm, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| U10 | 코드 | U9 | lib/Harness/DevFlow/Phase/Implement.pm, lib/Harness/Module/DevFlow.pm, etc/dev-flow.conf, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| U11 | 문서 | U10 | ../../README.md, ../../WORKLOG.md | 메인 세션이 README의 dev-flow 절과 작업 일지를 고치고 읽어서 확인한다 |

## 진행 순서

1. 1차 병렬: U1, U2, U3, U4, U5 (서로 파일이 겹치지 않는다. 동시에 5개)
2. 직렬: U6 → U7 → U8 → U9 → U10 (같은 파일을 이어서 고친다)
3. 마무리: U11, 전체 테스트, 실제 훅 확인, 리뷰, PR

## 공통 규칙 (모든 단위)

- 기존 코드 형식을 따른다: `use strict; use warnings; use utf8;`, 파일 첫머리에 한국어 설명 주석, 사용자에게 보이는 문구는 한국어.
- 테스트는 `t/lib/TestKit.pm`의 `new_home`, `run_hook($home, $event, \%input)`(돌려주는 값 `{code, out, err, json}`), `ask_input`, `answered_input`을 쓴다. 세션 번호는 `test-session`이다.
- TDD: 실패하는 테스트를 먼저 쓰고 실행해 실패를 확인(red)하고, 통과시키고(green), 정리한 뒤 다시 통과시킨다(refactor).

## 단위별 내용

### U1 계획서 읽기 `Harness::DevFlow::PlanFile`

- `new`, `parse($text)` → `($plan, @errors)`. `$plan = { units => [ { id, kind, deps => [..], files => [..], test } ... ], full_test => '명령' }`.
- 마크다운에서 머리 칸에 `단위`, `종류`, `선행`, `파일`, `테스트`가 모두 있는 첫 표를 읽는다(칸 순서는 자유). 칸 값의 앞뒤 공백과 백틱을 벗긴다. 선행이 `-`이거나 비면 빈 목록, 파일은 쉼표로 나눈다.
- `전체 테스트: \`명령\`` 줄에서 full_test를 읽는다(백틱은 있어도 없어도 된다).
- 오류(한국어 문장): 표 없음, 단위 없음, 단위 이름 형식(`^[A-Za-z][A-Za-z0-9_-]*$`) 위반, 이름 중복, 종류가 코드/문서/설정이 아님, 없는 선행 단위, 선행 순환, 코드 단위에 테스트나 파일이 없음, 전체 테스트 줄 없음, 병렬 충돌.
- 병렬 충돌: 선행 관계로 이어지지 않는(어느 쪽도 다른 쪽에 도달하지 않는) 두 단위가 같은 파일을 가지면 오류다. 오류 문장에 두 단위와 파일, "한쪽을 다른 쪽의 선행으로 두어 직렬로 바꿉니다"를 적는다.
- `waves($plan)` → 선행 깊이별 단위 이름 목록의 목록 (`[[U1,U2],[U3]]`).

### U2 동시 실행 계수기 `Harness::DevFlow::AgentSlots`

- `new(data => \%h, now => $epoch, default_limit => 5, pending_ttl => 120, stale_ttl => 21600)`. `%h`를 그 자리에서 고친다(호출한 쪽이 상태에 저장). 칸: `running => { agent_id => 시작 시각 }`, `pending => [예약 시각 ...]`, `limit`.
- `active` 만료된 예약(pending_ttl)과 오래된 실행 기록(stale_ttl)을 지운 뒤 실행 중 수 + 예약 수.
- `reserve` 예약 하나 추가. `started($id)` 가장 오래된 예약 하나를 지우고 running에 넣음. `stopped($id)` running에서 지움.
- `limit` (data의 limit, 없으면 default_limit), `set_limit($n)` 지금보다 클 때만 올림, `reset_limit` 지움, `has_room` = `active < limit`.

### U3 TDD 단계 기계 `Harness::DevFlow::TddUnit`

- `new(data => \%h, test_pattern => qr/.../)`. 칸: `stage`(red, green, refactor, done; 처음은 red), `stale`.
- 기본 테스트 파일 판정: 경로에 `t/`, `test/`, `tests/`, `spec/`, `__tests__/` 폴더가 있거나, 파일 이름이 `.t`로 끝나거나 `.test.`, `_test.`, `-test.`, `.spec.`, `_spec.` 형태이다. `is_test_file($path)`.
- `can_edit($path)` → `(1)` 또는 `(0, 이유)`. red: 테스트 파일만, green: 구현 파일만(테스트 잠금), refactor: 둘 다, done: 없음.
- `edited($path)` refactor 단계면 stale=1.
- `record_run($exit)` → 안내 문장. red: 0이 아니면 green으로(red 확인), 0이면 그대로 두고 "실패하는 테스트를 먼저" 안내. green: 0이면 refactor로, stale=0. refactor: 0이면 stale=0, 아니면 stale=1.
- `can_finish` → refactor이고 stale이 아니어야 `(1)`, 아니면 `(0, 이유)`. `finish` → done.

### U4 입력과 출력 보강 (`Context`, `Result`)

- Context: `agent_id`, `agent_type`, `tool_file_path`(Write/Edit/MultiEdit의 `file_path`, NotebookEdit의 `notebook_path`), `bash_stdout`(tool_response가 해시면 stdout과 stderr를 이어 붙이고, 문자열이면 그대로).
- Result `emit`: `SubagentStart`는 안내문이 있으면 `{"hookSpecificOutput":{"hookEventName":"SubagentStart","additionalContext":...}}`를 출력하고 0을 돌려준다.

### U5 DevFlow 배선

- events에 `SubagentStart`, `SubagentStop`를 더한다. `etc/modules.conf`의 DevFlow 줄과 `hooks/hooks.json`에도 두 이벤트를 더한다(timeout 5).
- Phase 기본 메서드: `before_subagent_tool`, `after_bash`, `on_subagent_start`, `on_subagent_stop` (모두 undef).
- PreToolUse: 하위 에이전트면 지금처럼 바로 통과하지 않고 `before_subagent_tool`로 넘긴다. 하위 에이전트가 공통 신호(task, requirement, deliverable, cancel)를 보내면 막는다.
- PostToolUse: 신호가 아닌 Bash는 `after_bash`로 넘긴다.
- SubagentStart, SubagentStop은 지금 단계의 `on_subagent_start`, `on_subagent_stop`으로 넘긴다.

### U6 계획 단계 `Phase::Plan`

- 인터뷰를 마치면 대기로 돌아가지 않고 `plan` 단계로 간다. 안내문에 계획 단계 규칙을 붙인다.
- `MainPolicy`: 메인 세션이 고쳐도 되는 경로(설정 `main_allow`, 기본 `docs/ *.md`)와 Bash(읽기 전용, 신호, git, gh, 그리고 넘겨받은 테스트 명령)를 판정한다. 경로는 cwd 기준 상대 경로로 바꿔 비교한다.
- 계획 단계 안내: 계획서 위치(`docs/plans/<날짜>-<제목>.md`), 표 형식, 전체 테스트 줄, 가장 작은 테스트 단위, 선행으로 직렬과 병렬 표시, 병렬 단위끼리 파일 겹침 금지, 테스트 환경이 없으면 첫 단위로 만들기. 다 쓰면 `: dev-flow plan <경로>`.
- `plan` 신호: 파일을 읽어 PlanFile로 검사한다. 오류가 있으면 목록을 알려 주고, 없으면 상태(`plan`)에 저장한 뒤 진행 순서(waves)를 보여 주고 header "계획 승인"으로 승인받으라고 안내한다.
- 메인 세션 규칙: MainPolicy가 허용한 경로와 Bash만 통과. 쓰기 에이전트는 막는다.
- 답 처리: "계획 승인"에서 "승인"으로 시작하는 답이고 검사를 통과한 계획이 있으면 `implement` 단계로 간다. 아니면 고쳐서 다시 `plan` 신호를 보내라고 안내한다.

### U7 구현 단계: 메인 세션 규칙 `Phase::Implement`

- 메인 세션은 MainPolicy가 허용한 경로만 고치고, Bash는 MainPolicy에 계획의 단위 테스트와 전체 테스트 명령을 넘겨 판정한다. 막을 때는 "구현은 서브에이전트에게 맡깁니다"를 알린다.
- 안내문: 오케스트레이터 역할, 에이전트 프롬프트에 `: dev-flow unit <단위>`를 넣는 방법, 진행 순서, 단위가 끝날 때마다 표로 보고.

### U8 에이전트 배정과 동시 상한

- DevFlow 모듈이 모든 단계에서 AgentSlots로 실행 중인 서브에이전트를 센다: 메인 세션의 Agent/Task가 통과하면 reserve, SubagentStart면 started, SubagentStop이 막히지 않으면 stopped. 요구사항이 시작되거나 끝나면 상한을 되돌린다.
- 구현 단계에서 메인 세션의 Agent/Task: 쓰기 에이전트는 프롬프트에 `: dev-flow unit <단위>`가 있어야 하고, 그 단위는 계획에 있고, 끝나지 않았고, 선행 단위가 모두 끝났고, 다른 에이전트가 맡고 있지 않아야 한다. 읽기 전용 에이전트도 개수에 들어간다.
- 자리가 없으면 막고, header "에이전트 추가"로 "N개까지 허용 (추천)"과 "기다리기"를 물으라고 안내한다. 답에서 숫자를 읽어 상한을 올린다.

### U9 서브에이전트 TDD 관문

- 서브에이전트가 `: dev-flow unit <단위>`를 보내면 그 에이전트에게 단위를 묶고 TDD 규칙과 테스트 실행 방법을 알려 준다.
- 단위를 알리지 않은 서브에이전트의 쓰기는 막는다. Write/Edit 경로는 그 단위의 파일 목록에 있어야 한다. 코드 단위는 TddUnit의 `can_edit`로 판정하고, 통과하면 `edited`를 기록한다.
- 테스트 실행은 `<단위 테스트 명령>; echo "dev-flow-exit=$?"` 형식으로 한다. PostToolUse에서 출력의 마지막 `dev-flow-exit=숫자`를 읽어 `record_run`에 넘긴다. red 단계에서는 이 명령과 읽기 전용 명령 말고 바꾸는 Bash를 막는다.

### U10 단위 완료와 전체 완료

- `done <단위>` 신호: 코드 단위는 `can_finish`를 통과해야 한다. 끝나면 단위별 상태 표와 이제 시작할 수 있는 단위를 알린다.
- SubagentStop: 맡은 단위를 끝내지 않은 서브에이전트는 한 번 막고 이유를 알린다(`stop_hook_active`면 막지 않음).
- SubagentStart: 구현 단계면 서브에이전트에게 단위 알리기와 TDD 규칙을 안내한다.
- `complete` 신호(메인 세션): 모든 단위가 끝났으면 요구사항을 마치고 대기로 돌아가며, 전체 테스트 출력을 증거로 보고하라고 안내한다. 남은 단위가 있으면 목록을 알린다.
