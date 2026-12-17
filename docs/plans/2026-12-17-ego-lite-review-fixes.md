# 수정 계획: PR #12(ego lite) 리뷰에서 찾은 것

리뷰에서 찾은 11가지 가운데 1, 3, 4, 6, 7, 8, 9를 고치고, 2(ego 스크립트 자체가 임의 코드)와 5(옵션 붙은 감싸기 명령)는 README 한계 절에 적는다. 같은 브랜치(feat/ego-lite)에서 고친 뒤 PR #12를 머지한다.

기준 폴더: `plugins/daedalus`

전체 테스트: `prove -l t/`

| 단위 | 종류 | 선행 | 파일 | 테스트 |
|---|---|---|---|---|
| R1 | 코드 | - | lib/Harness/EgoLite/Command.pm, t/26-ego-lite-command.t | prove -l t/26-ego-lite-command.t |
| R2 | 코드 | - | lib/Harness/DevFlow/Phase/Implement.pm, t/24-devflow-implement.t | prove -l t/24-devflow-implement.t |
| R3 | 코드 | - | lib/Harness/Module/EgoLite.pm, t/29-ego-lite-module.t | prove -l t/29-ego-lite-module.t |
| R4 | 문서 | R1, R2, R3 | ../../README.md | 메인 세션이 README의 ego lite 절과 한계 절을 고치고 읽어서 확인한다 |

## 진행 순서

1. 1차 병렬: R1, R2, R3 (파일이 겹치지 않음)
2. 마무리: R4, 전체 테스트, 독립 재검토, 머지, 설치본 반영

## 인터뷰에서 확인한 가정

1. heredoc 태그: 서브에이전트는 따옴표 친 태그(`<<'JS'`, `<<"JS"`)만 허용한다.
2. 승인 소모 시점: 설치 명령을 허용하는 순간(PreToolUse) 승인을 지운다.
3. 설치 판정 범위: cdn.ego.app 내려받기, ego 설치 스크립트 직접 실행과 source와 sh로 넘기기, `ego lite.app`으로 복사나 이동을 설치로 본다.
4. 확인 명령: `command -v`, `which`, `type`, `--help`, `--version`은 설치나 사용으로 보지 않는다.
5. CLI 경로: 안내에는 찾은 CLI 전체 경로를 넣고, 서브에이전트에게는 이름만 쓴 것과 `~/.local/bin` 경로만 허용한다.
6. 켜는 낱말: 영어 `ego`는 낱말 단위 그대로, 한국어는 "에고 라이트"(띄어쓰기 없어도 됨)일 때만 켠다.

## 단위별 내용 (괄호 안은 리뷰 번호)

### R1 명령 판정 (4, 6)
- install로 더 볼 것:
  - 경로가 `scripts/install.sh`로 끝나고 경로에 `ego-browser`나 `ego-lite`가 들어 있는 파일을 직접 실행(`./…`, 절대 경로)하거나 `source`, `.`로 읽는 것.
  - 그런 경로를 `cat`/`curl`로 읽어 `| sh`, `| bash`, `| zsh`로 넘기는 것, `sh -s < 그 경로`.
  - `curl`/`wget`의 인자에 `cdn.ego.app`이 있으면 무엇을 받든 install(DMG 직접 내려받기 포함). `citrolabs/ego-lite`는 지금처럼 `install.sh`가 함께 있을 때만.
  - `cp`, `mv`, `ditto`, `rsync`의 대상 인자에 `ego lite.app`이 있는 것.
- 설치나 사용으로 보지 않을 것: `command -v`/`command -V`, `which`, `type`, `whereis` 뒤의 이름. 하위 명령 뒤에 `--help`, `-h`, `--version`만 있는 `ego-browser upgrade --help` 같은 것은 install이 아니라 use로 본다.
- 기존 사례는 모두 그대로 통과해야 한다.

### R2 서브에이전트 heredoc (1, 9)
- `subagent_heredoc_ok`는 따옴표 친 태그(`<<'TAG'`, `<<"TAG"`, `<<-'TAG'`, `<<-"TAG"`)만 허용한다. 따옴표 없는 태그는 막는다. 줄 끝 `\`로 끝 표시를 만드는 우회를 테스트로 확인한다.
- 명령 이름은 `ego-browser`(이름만), `~/.local/bin/ego-browser`, `$HOME/.local/bin/ego-browser`, 그리고 HOME 환경 변수로 푼 절대 경로 `<HOME>/.local/bin/ego-browser`만 허용한다. `./ego-browser`, `../x/ego-browser`, 다른 절대 경로는 막는다.
- `subagent_bash_allow`의 `ego-browser skill`도 위 네 경로 꼴을 같은 것으로 본다(앞의 명령 이름만 바꿔 비교).

### R3 모듈 (3, 7, 8)
- 설치 명령을 PreToolUse에서 허용할 때 바로 `approved`를 지운다. PostToolUse의 Bash 처리는 남겨도 된다. 실패하거나 사용자가 거절해도 다시 설치하려면 다시 승인받아야 하는 것을 테스트로 확인한다.
- 켜는 낱말: `(?<![A-Za-z0-9])ego(?![A-Za-z0-9])`(대소문자 무시)와 `에고\s*라이트`. "에고 힘들다", "에고이스트"는 켜지 않는다.
- ready 안내: Env의 `cli_path`가 PATH에서 찾은 것이 아니면(예: `~/.local/bin`에만 있음) 안내의 명령을 전체 경로로 쓴다. PATH에 있으면 `ego-browser` 이름을 쓴다.

### R4 README (2, 5와 문구)
- 한계 절에 더한다: `ego-browser nodejs` 스크립트는 Node에서 실행되므로 다른 프로그램을 실행할 수도 있어, ego를 켠 세션에서는 구현 단계의 파일 제한과 TDD 제한을 피할 수 있다. `sudo -u`, `timeout`, `xargs`, `eval`처럼 감싸는 명령 뒤에 숨긴 설치나 사용은 놓칠 수 있다.
- ego lite 절의 "승인 한 번에 설치 한 번"을 실제 동작(허용하는 순간 승인을 지움)에 맞추고, 켜는 낱말을 "에고 라이트"로 고친다.
