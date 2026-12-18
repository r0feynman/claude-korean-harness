# 구현 계획: red 단계가 문법 오류를 실패로 받아들이지 않게 하기

구현 단계의 red는 테스트 종료 코드가 0이 아니면 "실패하는 테스트를 확인했다"고 보고 green으로 넘어간다. 그래서 테스트 파일의 문법 오류나 테스트 수집 실패처럼 테스트가 실제로 돌지 않은 경우에도 green으로 넘어가 테스트 파일이 잠겼다(2026-12-18 PR #16의 P1, pickle-teardown의 U4). 이를 막고, 그래도 잘못 넘어간 단위를 메인 세션이 red로 되돌릴 수 있게 한다.

기준 폴더: `plugins/daedalus`

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| R1 | 코드 | - | lib/Harness/DevFlow/TddUnit.pm, t/09-tdd-unit.t | prove -l t/09-tdd-unit.t |
| R2 | 코드 | R1 | lib/Harness/DevFlow/Phase/Implement.pm, lib/Harness/Module/DevFlow.pm, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| R3 | 문서 | R2 | ../../README.md | 메인 세션이 README의 TDD 설명, 신호 목록, 한계 절을 고치고 읽어서 확인한다 |

## 진행 순서

R1 → R2 → R3 (직렬). R2는 R1이 더한 메서드를 부른다.

## 정한 내용 (인터뷰)

- 막기와 되돌리기를 둘 다 한다.

## 단위별 내용

### R1: TddUnit이 "실제로 돌지 않은 실패"를 알아본다

1. `record_run($exit, $output)`: 두 번째 인자로 테스트 출력(stdout 문자열, 없으면 undef)을 받는다. 기존 호출(인자 하나)은 지금처럼 동작한다.
2. red 단계에서 종료 코드가 0이 아니고, 출력이 아래 중 하나와 맞으면 "테스트가 돌지 않은 실패"로 본다. 단계를 옮기지 않고(red 유지), "테스트가 실제로 돌지 않았습니다(문법 오류나 수집 실패). 테스트 파일을 고쳐 다시 실행하세요" 꼴의 안내를 돌려준다. 안내 문구는 MSG에 새 키(`red_not_run`)로 둔다.
   - prove(Perl): `No subtests run`, `Dubious, test returned 255`, `aborted due to compilation errors`, `Compilation failed`, `syntax error at`
   - pytest(Python): `error(s) during collection`(예: `1 error during collection`, `2 errors during collection`), `ERROR collecting`, `no tests ran`, `collected 0 items`
   - 그 밖의 도구 공통: `SyntaxError`, `compilation error`(대소문자 무시) 두 가지만 본다. `ModuleNotFoundError`처럼 일반 실패에서도 나오는 문구는 넣지 않는다.
3. green과 refactor 단계의 판정은 바꾸지 않는다.
4. `reset`: 단계를 red로 되돌리고 테스트 수정 기록(`test_edited`)과 `stale`을 처음 값(0)으로 되돌린다. 끝난 단계(`done`)면 되돌리지 않고 거짓을 돌려준다.

### R2: Implement가 출력을 넘기고, reset 신호를 받는다

1. `after_bash`: `record_run`에 종료 코드와 함께 stdout(종료 코드를 읽은 그 문자열)을 넘긴다.
2. reset 신호(`: dev-flow reset <단위>`): 메인 세션만 보낼 수 있다(서브에이전트가 보내면 안내만 하고 무시). 사용자 승인 없이 처리한다(규칙이 더 엄격해지는 쪽).
   - 단위 이름이 없거나 계획에 없으면 안내만 한다.
   - 코드 단위가 아니면 "TDD 단계가 없는 단위"라고 안내한다.
   - 끝난 단위(work 상태 done)는 되돌리지 않는다.
   - 진행 중이거나 대기인 코드 단위는 TddUnit `reset`으로 red로 되돌리고 저장한다. 묶인 서브에이전트와 상태(active/todo)는 그대로 둔다. 안내에 "테스트 파일 잠금이 풀리고 구현 파일은 다시 잠깁니다. 구현이 이미 테스트를 통과시키면 새 실패 테스트를 더해야 red를 확인할 수 있습니다"를 넣는다.
3. 신호 목록: Implement의 `%SIGNAL`에 reset을 더하고, `lib/Harness/Module/DevFlow.pm`의 "구현 단계 신호" 안내 문구에 `reset <단위>`를 더한다. 구현 단계 안내(rules)의 8번 항목 근처에 reset 사용법 한 줄을 더한다.

### R3: README

- 구현 단계의 규칙 TDD 설명(red)에 "문법 오류나 수집 실패는 red로 인정하지 않음"을 적는다.
- 되돌리기와 계획 수정 항목에 `: dev-flow reset <단위>`를 적는다.
- 한계 절의 red 항목을 고친다: 알아보는 출력 문구가 정해져 있어 다른 도구의 오류는 놓칠 수 있고, 그때는 reset으로 되돌린다. 구현이 이미 테스트를 통과시키면 새 실패 테스트를 더해야 한다.

## 하지 않을 것

- green, refactor 판정은 바꾸지 않는다.
- 테스트가 의미 있는지 판단하지 않는다.
- reset에 사용자 승인을 요구하지 않는다.

## 완료 기준

- R1, R2 테스트와 전체 테스트(`prove -l t/`)가 통과한다. prove 컴파일 오류와 pytest 수집 오류 출력은 red로 기록되지 않고, 정상 실패는 그대로 green으로 넘어간다.
- 설치본 훅으로 흉내 내 확인한다(컴파일 오류 출력의 테스트 실행 → red 유지, reset 신호 → red).
- README를 고치고 PR을 올린다. 머지는 사용자에게 묻는다.
