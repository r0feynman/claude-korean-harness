#!/bin/bash
# Claude Code UserPromptSubmit 훅: 매 요청마다 "짧게, 본질은 유지" 지침을 컨텍스트에 넣습니다.
# 끄기: 환경 변수 CLAUDE_CONCISE_HOOK_OFF=1
[ -n "$CLAUDE_CONCISE_HOOK_OFF" ] && exit 0
cat <<'EOF'
[답변 길이 지침] 결론을 첫 문장에 쓰고 짧게 답한다. 결론, 핵심 근거, 사용자가 할 일, 위험이나 한계는 남기고, 과정 나열, 반복, 묻지 않은 배경 설명은 뺀다. 조사와 어미를 줄여서가 아니라 문장 수를 줄여서 짧게 만든다. 사용자가 자세히 요청하면 길게 쓴다.
EOF
exit 0
