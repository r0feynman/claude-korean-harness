package Harness::DevFlow::Phase::Confirm;
# 이해 확인 단계: Claude가 정리한 요구사항을 사용자가 "맞아요"로 확인할 때까지 머뭅니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);

sub name { 'confirm' }

sub guidance {
    my ($self, $ctx, $state) = @_;
    my ($h, $y, $n) = (CONFIRM_HEADER, CONFIRM_YES, CONFIRM_NO);
    my $title = $self->title_of($state);
    return <<"EOF";
[dev-flow] 지금은 이해 확인 단계입니다. 요구사항: $title
1. 사용자의 요구사항을 Claude의 말로 정리합니다: 목표, 범위, 하지 않을 것, 완료 기준.
2. AskUserQuestion으로 묻습니다. 질문 창만 보고도 판단할 수 있도록 정리한 내용을 질문 문장 안에 직접 적습니다. header는 "$h", 선택지는 "$y"와 "$n"입니다.
3. 사용자가 "$y"를 고르기 전에는 파일 수정, 에이전트 호출, 브랜치 생성이 막힙니다.
사용자가 이 요구사항을 그만두거나 전혀 다른 일을 시키면, AskUserQuestion으로 흐름을 끝낼지 확인한 뒤 Bash로 `: dev-flow cancel`을 실행합니다.
EOF
}

sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my ($h, $y) = (CONFIRM_HEADER, CONFIRM_YES);
    return $self->result->block(
        "[dev-flow] 이해 확인 단계라서 막았습니다. 정리한 요구사항을 AskUserQuestion(header \"$h\")으로 확인받고, 사용자가 \"$y\"를 고른 뒤에 진행하세요."
    );
}

sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my ($q) = grep { $_->{header} eq CONFIRM_HEADER } $ctx->answered_questions;
    return undef unless $q;
    my $answer = $q->{answer} // '';
    my $r = $self->result;
    if (index($answer, CONFIRM_YES) == 0) {
        $state->set(summary => $q->{question});
        $flow->go($state, 'interview');
        $r->add_context("[dev-flow] 사용자가 이해한 내용이 맞다고 확인했습니다. 이제 인터뷰 단계입니다.\n"
            . $flow->phase('interview')->rules);
    }
    else {
        $r->add_context("[dev-flow] 사용자가 고칠 부분이 있다고 답했습니다 (답: $answer). "
            . "답을 반영해 요구사항을 다시 정리하고, AskUserQuestion(header \"" . CONFIRM_HEADER . "\")으로 다시 확인받습니다.");
    }
    return $r;
}

1;
