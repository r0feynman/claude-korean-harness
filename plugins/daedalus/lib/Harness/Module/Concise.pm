package Harness::Module::Concise;
# 매 요청마다 "결론 먼저, 짧게, 본질은 유지" 지침을 컨텍스트에 넣는 모듈입니다.
# 기존 concise-reminder.sh(UserPromptSubmit)를 옮긴 것입니다.
#
# 끄기: 환경 변수 CLAUDE_CONCISE_HOOK_OFF에 아무 값이나 넣으면 꺼집니다.
#       기존 bash 스크립트([ -n "$CLAUDE_CONCISE_HOOK_OFF" ])와 같이 "0"을 넣어도 꺼집니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';

use constant GUIDE =>
    '[답변 길이 지침] 결론을 첫 문장에 쓰고 짧게 답한다. '
    . '결론, 핵심 근거, 사용자가 할 일, 위험이나 한계는 남기고, 과정 나열, 반복, 묻지 않은 배경 설명은 뺀다. '
    . '조사와 어미를 줄여서가 아니라 문장 수를 줄여서 짧게 만든다. '
    . '사용자가 자세히 요청하면 길게 쓴다.';

sub events { qw(UserPromptSubmit) }

sub off {
    my $v = $ENV{CLAUDE_CONCISE_HOOK_OFF};
    return (defined $v && length $v) ? 1 : 0;
}

sub on_user_prompt_submit {
    my ($self) = @_;
    return undef if $self->off;
    return $self->result->add_context(GUIDE);
}

1;
