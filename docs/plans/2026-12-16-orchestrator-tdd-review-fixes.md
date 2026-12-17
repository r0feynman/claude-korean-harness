# 수정 계획: PR #11 리뷰에서 찾은 13가지

리뷰 두 개(동작 오류, 규칙 우회)에서 찾은 문제를 고친다. 모든 경로는 `plugins/daedalus/` 기준이다.

기준 폴더: `plugins/daedalus`

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| F1 | 코드 | - | lib/Harness/BashIntent.pm, t/02-bash-intent.t | prove -l t/02-bash-intent.t |
| F2 | 코드 | - | lib/Harness/DevFlow/TddUnit.pm, t/09-tdd-unit.t | prove -l t/09-tdd-unit.t |
| F4 | 코드 | - | lib/Harness/DevFlow/MainPolicy.pm, t/25-main-policy.t | prove -l t/25-main-policy.t |
| F6 | 코드 | - | lib/Harness/DevFlow/Protocol.pm, lib/Harness/Module/DevFlow.pm, hooks/hooks.json, t/03-devflow.t | prove -l t/03-devflow.t |
| F3 | 코드 | F2 | lib/Harness/DevFlow/PlanFile.pm, t/07-plan-file.t | prove -l t/07-plan-file.t |
| F5 | 코드 | F4, F6 | lib/Harness/DevFlow/Phase/Plan.pm, etc/dev-flow.conf, t/23-devflow-plan.t, t/06-interview.t | prove -l t/23-devflow-plan.t t/06-interview.t |
| F7 | 코드 | F1, F3, F5, F6 | lib/Harness/DevFlow/Phase/Implement.pm, lib/Harness/Module/DevFlow.pm, lib/Harness/DevFlow/MainPolicy.pm, lib/Harness/DevFlow/Phase/Plan.pm, etc/dev-flow.conf, t/24-devflow-implement.t, t/25-main-policy.t, t/23-devflow-plan.t | prove -l t/24-devflow-implement.t |
| F8 | 문서 | F7 | ../../README.md | 메인 세션이 README의 dev-flow 절과 한계 절을 고치고 읽어서 확인한다 |

## 진행 순서

1. 1차 병렬: F1, F2, F4, F6
2. 2차 병렬: F3(F2 뒤), F5(F4 뒤)
3. 3차: F7 (모든 앞 단위 뒤)
4. 마무리: F8, 전체 테스트, 설치본 확인, 다시 리뷰

## 단위별 내용 (괄호 안 번호는 리뷰 정리 번호)

### F1 읽기 명령 판정 빈틈 (12)
- `env`를 읽기 전용 목록에서 빼고, `env [VAR=값 ...] 명령`은 뒤의 명령으로 다시 판정한다.
- `sort -o/--output`, 위치 인자가 둘 이상인 `uniq`, `xxd -r`, sed 스크립트의 `w`/`W`/`e` 명령, git의 `--output=`는 쓰기로 본다.

### F2 TDD 단계 보강 (3, 7)
- red 단계에서 테스트 파일을 한 번 이상 고친 뒤(`edited`가 테스트 파일로 불린 뒤)의 실패만 red로 인정한다. 고치기 전 실패는 "먼저 테스트를 쓰세요"로 안내하고 red에 머문다.
- 종료 코드 126, 127(명령을 실행하지 못함)은 실패로 인정하지 않는다.
- 테스트 파일 판정에 `test_*.py`류(`(^|/)test_[^/]+$`), `FooTest.java`/`FooTests.cs`류, `.cy.`, `.tests.`, `conftest.py`를 더한다.

### F4 메인 세션 허용 범위 (4, 11)
- git은 허용 목록으로 바꾼다: 읽기(status, log, diff, show, rev-parse, ls-files, blame, describe, shortlog, reflog), branch, switch, add, commit, push, fetch, pull, merge, tag, remote. `-c`, `--exec-path`, `-C` 말고 다른 전역 옵션, 그리고 apply, am, checkout, restore, reset, stash, cherry-pick, rebase, revert, config, clean, rm, mv, 그 밖의 하위 명령은 막는다. `--output`도 막는다.
- gh는 pr(create, view, list, merge, comment, checks, diff, status, edit, ready), issue(create, view, list, comment, edit, close), repo view, run(view, list), `-X`/`--method`/`-f`/`-F`/`--input`이 없는 api만 허용한다.
- 조각마다 `2>&1`, `>/dev/null` 류를 지운 뒤, 읽기 전용 조각(`tail`, `head`, `echo` 등)이면 통과시킨다. `prove -l t/ 2>&1 | tail -20`, `cd x && prove -l t/`, `git log --oneline | head`가 통과해야 한다.
- 경로 규칙 `docs/`처럼 `/`로 끝나는 항목은 그대로 지원하되, 기본값에서는 쓰지 않는다(F5에서 기본값을 `*.md`로 바꿈).

### F6 신호와 흐름 취소 (1, 5, 13)
- 신호는 명령 전체가 신호 한 줄일 때만 인정한다. `: dev-flow`로 시작하는데 `;`, `&`, `|`, `<`, `>`, 백틱, `$(`, 줄바꿈이 들어 있으면 막고 "신호는 다른 명령과 함께 쓰지 않습니다"를 알린다.
- plan, implement 단계에서 `cancel` 신호는 바로 처리하지 않고 막는다. 이유에 "사용자 승인이 필요합니다. header \"흐름 취소\", 선택지 \"계속하기 (추천)\"과 \"그만두기\""를 적는다. 그 질문에서 "그만두기"를 고르면 흐름을 끝낸다. 다른 단계의 cancel은 지금처럼 바로 처리한다.
- cancel은 어느 단계에서든 `classified_prompt`를 기록하지 않는다(취소 뒤 같은 요청에서 바로 고치지 못하게 함).
- SendMessage로 서브에이전트를 다시 깨우는 것도 Agent처럼 개수를 센다: 구현 단계에서 자리가 없으면 막고, 통과하면 예약한다. `hooks/hooks.json`의 PreToolUse matcher에 SendMessage를 더한다.

### F3 계획서 검사 보강 (6, 7)
- `기준 폴더: \`경로\`` 줄을 읽어 `$plan->{base}`에 둔다(없으면 빈 문자열). 절대 경로와 `..`은 오류.
- 코드 단위의 파일 목록에 TddUnit 기준 테스트 파일이 하나도 없으면 오류.

### F5 계획 단계 보강 (8, 10)
- 계획 단계의 서브에이전트도 메인 세션과 같은 기준(MainPolicy)으로 판정한다(`before_subagent_tool`).
- plan 신호 검사에 실패하거나, "계획 승인"에서 승인이 아닌 답을 받으면 저장된 계획을 지운다.
- 승인은 답이 `승인` 또는 `승인 (추천)`과 정확히 같을 때만 인정한다.
- 검사 때 계획서 내용의 MD5를 저장하고, 승인할 때 파일을 다시 읽어 다르면 다시 plan 신호를 보내라고 안내한다.
- `etc/dev-flow.conf`의 `main_allow` 기본값을 `*.md`로 바꾼다.
- 메인 세션이 `mkdir -p docs/plans`를 할 수 있게 허용한다(계획서 폴더 만들기).

### F7 구현 단계 보강 (2, 3, 5, 6, 9, 13)
- 서브에이전트 파일 판정: `기준 폴더`가 있으면 `cwd/기준 폴더/계획 파일`, 없으면 `cwd/계획 파일`과 정규화한 절대 경로가 정확히 같아야 한다. cwd 바깥은 막는다.
- 서브에이전트 Bash: 단위를 맡은 뒤에도 모든 단계에서 바꾸는 Bash는 막는다. 허용은 읽기 전용, 그 단위의 테스트 실행 명령, 설정 `subagent_bash_allow`(기본: mkdir과 흔한 패키지 설치 명령)의 앞부분과 맞는 조각뿐이다.
- 테스트 실행 명령의 `cd` 대상은 기준 폴더(또는 생략)만 받는다. 종료 코드는 stdout의 마지막 줄 `dev-flow-exit=숫자`에서만 읽는다.
- `release <단위>` 신호(메인 세션만): 묶인 단위를 todo로 되돌리고, 그 에이전트를 실행 중 목록에서 지운다. TDD 기록은 남긴다. 중단된 서브에이전트 때문에 막혔을 때 쓴다.
- 구현 단계에서 `plan` 신호를 받으면 plan 단계로 돌아가 다시 검사와 승인을 받는다. 진행 기록(work)은 남겨, 이름이 같은 단위는 상태를 이어 간다.
- `assign_ttl` 기본값을 120초로 줄인다.
- 남기는 한계: 배정된 단위를 다른 서브에이전트가 먼저 알리면 가져갈 수 있다. 일회용 표시를 프롬프트에 넣는 방법은 비용이 커서 README 한계 절에 적는다.
