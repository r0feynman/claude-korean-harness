# 수정 계획: PR #11 재검토에서 찾은 8가지

재검토에서 나온 문제 가운데, 실수로도 쉽게 일어나거나 정상 작업을 막는 1~8번을 고친다. 일부러 피하려고 해야 뚫리는 우회(따옴표 속임수 등)는 README 한계 절에 적는다.

기준 폴더: `plugins/daedalus`

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| G1 | 코드 | - | lib/Harness/DevFlow/Protocol.pm, lib/Harness/Module/DevFlow.pm, t/03-devflow.t | prove -l t/03-devflow.t |
| G2 | 코드 | - | lib/Harness/DevFlow/MainPolicy.pm, t/25-main-policy.t | prove -l t/25-main-policy.t |
| G3 | 코드 | - | lib/Harness/DevFlow/PlanFile.pm, t/07-plan-file.t | prove -l t/07-plan-file.t |
| G4 | 코드 | G2, G3 | lib/Harness/DevFlow/Phase/Plan.pm, t/23-devflow-plan.t | prove -l t/23-devflow-plan.t |
| G5 | 코드 | G1, G4 | lib/Harness/DevFlow/Phase/Implement.pm, etc/dev-flow.conf, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| G6 | 문서 | G5 | ../../README.md | 메인 세션이 README의 dev-flow 절과 한계 절을 고치고 읽어서 확인한다 |

## 진행 순서

1. 1차 병렬: G1, G2, G3
2. 직렬: G4 → G5
3. 마무리: G6, 전체 테스트, 설치본 확인

## 단위별 내용 (괄호 안 번호는 재검토 정리 번호)

### G1 신호 (1, 8)
- plan, implement 단계에서 `requirement`, `deliverable` 신호도 cancel처럼 막고 "흐름 취소" 승인을 요구한다(지금 흐름을 그만둬야 새 흐름을 시작할 수 있음).
- 신호 판정: 작은따옴표 안은 아무 글자나 허용, 큰따옴표 안은 백틱과 `$(`만 막고, 따옴표 바깥에서만 `; & | < >`를 막는다. 줄바꿈과 닫히지 않은 따옴표는 막는다. `: dev-flow requirement "로그인 & 가입"`, `가정="응답 > 1초"`는 통과해야 한다.

### G2 메인 세션 git과 경로 기준 (2, 7)
- `check_at($ctx, $root, @test_cmds)`를 더한다. 도구의 상대 경로는 `$ctx->cwd`로 풀고, `main_allow` 비교는 `$root` 기준 상대 경로로 한다. `check`는 `check_at($ctx, $ctx->cwd, ...)`와 같다.
- git 허용 보강: `checkout -b/-B <이름> [시작점]`, 경로 인자 없이 브랜치 하나만 주는 `checkout <브랜치>`(그 이름이 `$root`나 cwd 기준으로 존재하는 파일이나 폴더면 막음, `--`가 있으면 막음), `restore --staged <경로>`(`--worktree`/`-W` 없이), `reset --soft`/`--mixed`/옵션 없는 `reset <커밋>`(경로 인자와 `--hard`는 막음), 전역 옵션 `-P`, 앞에 붙는 `GIT_PAGER=…`와 `PAGER=…`.
- git의 `--upload-pack`, `--receive-pack`, `--exec`, `-u`(fetch/pull/push/clone의 실행 옵션)는 막는다.
- 막을 때 브랜치 관련이면 "`git switch -c <이름>`을 씁니다"를 안내한다.

### G3 기준 폴더 바깥 파일 (3)
- 계획 파일 경로에 `..`이 있으면 기준 폴더와 합쳐 정규화한다. 결과가 저장소 루트(기준 폴더의 위)를 벗어나면 오류, 루트 안이면 허용한다. 예: 기준 폴더 `plugins/daedalus`에서 `../../README.md`는 허용(루트의 README.md), `../../../x`는 오류.
- `$plan->{units}[i]{files}`는 원래 적은 그대로 두고, 정규화한 루트 기준 경로를 `{paths}`에 함께 둔다.

### G4 계획 단계 (2, 6, 그 밖)
- plan 신호를 처리할 때 저장소 루트를 정해 `plan.root`에 저장한다: `git -C <cwd> rev-parse --show-toplevel`이 되면 그 값, 안 되면 그때의 cwd. 계획서 경로도 루트 기준으로 푼다. 메인 세션 판정은 `check_at($ctx, $root)`를 쓴다.
- 계획 단계에 `on_subagent_stop`을 둔다: 멈춘 서브에이전트에 묶인 단위(work)가 있으면 todo로 되돌리고 묶음을 푼다(tdd 기록은 남김).
- 승인 판정: `승인(추천)`처럼 띄어쓰기가 없는 꼴도 승인으로 본다. 승인이 아닌 답 안내 문구를 "승인하지 않았습니다"로 고친다.

### G5 구현 단계 (2, 3, 4, 5, 그 밖)
- 서브에이전트 파일 판정과 테스트 실행의 cd 판정은 `plan.root`(없으면 cwd)와 기준 폴더로 푼다. 도구의 상대 경로는 `$ctx->cwd`로 푼다. 메인 세션 판정은 `check_at($ctx, $root, ...)`.
- 계획 파일 비교는 G3의 `{paths}`(루트 기준 정규화 경로)를 쓴다. 기준 폴더 바깥 파일도 루트 안이면 고칠 수 있다.
- 늦은 unit 신호: 배정 시간이 지났어도, 아무에게도 묶이지 않았고 다른 배정이 없으면(assigned_at이 남아 있으면) 묶어 준다.
- 서브에이전트 Bash: 테스트 실행 명령 비교 전에 `2>&1`, `>/dev/null` 류를 지운다. `subagent_bash_allow` 기본값에 검사 명령(`perl -c`, `node --check`, `npx tsc`, `tsc`, `cargo check`, `cargo clippy`, `go vet`, `go build`, `npx eslint`, `eslint`, `ruff`, `mypy`, `pytest`, `python -m pytest`, `npm test`, `npm run test`, `npm run lint`, `prove`)을 더한다.
- 문서 단위가 막힐 때 테스트 실행 명령 예를 보여 주지 않는다.
