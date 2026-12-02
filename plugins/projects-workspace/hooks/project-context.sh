#!/bin/bash
# projects-workspace 플러그인 — UserPromptSubmit 훅
# 매 요청마다 프로젝트 규칙과 현재 프로젝트 목록을 Claude 컨텍스트에 넣는다.
# 작업 폴더에 .claude/projects-workspace 파일이 있을 때만 동작한다.
ROOT="${CLAUDE_PROJECT_DIR:-$PWD}"
[ -e "$ROOT/.claude/projects-workspace" ] || exit 0
PROJ="$ROOT/Projects"

projects=""
for d in "$PROJ"/*/; do
  [ -d "$d" ] || continue
  name="$(basename "$d")"
  desc=""
  if [ -f "$d/README.md" ]; then
    desc="$(grep -m1 -v '^[[:space:]]*$' "$d/README.md" | sed 's/^#* *//' | cut -c1-80)"
  fi
  projects="${projects}  - ${name}${desc:+ — $desc}"$'\n'
done
[ -z "$projects" ] && projects="  (아직 없음)"$'\n'

cat <<EOF
[projects-workspace — 이 규칙은 매 요청마다 하네스가 자동으로 넣음]
1. 먼저 이 요청이 "프로젝트가 필요한 작업"인지 판단한다.
   - 필요함: 코드, 앱, 스크립트, 사이트, 문서 묶음, 실험, 데이터 작업처럼 파일 산출물이 생기는 작업.
   - 불필요: 단순 질문, 설명, 검색, 하네스(.claude/) 설정 변경처럼 파일 산출물이 없는 작업.
2. 기존 프로젝트와 이어지는 요청이면 해당 Projects/<name>/ 에서 계속 작업한다.
3. 새 프로젝트면 $PROJ/<kebab-case-name>/ 을 만들고, 모든 파일 작업을 그 안에서만 한다.
   - 폴더명은 kebab-case 영문으로 짓는다 (예: todo-app, market-research).
   - 새로 만들 때 README.md 첫 줄에 한 줄 설명을 적는다 (프로젝트 목록에 표시됨).
   - 어떤 프로젝트 폴더를 만들었는지, 어디서 작업하는지 사용자에게 알린다.
4. Projects/<name>/ 바깥 쓰기는 PreToolUse 훅이 차단한다 (예외: .claude/, CLAUDE.md, CLAUDE.local.md, .mcp.json, .gitignore).
현재 프로젝트 목록:
${projects}
EOF
exit 0
