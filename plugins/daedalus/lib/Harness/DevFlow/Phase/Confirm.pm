package Harness::DevFlow::Phase::Confirm;
# 이해 확인 단계: 사용자가 한 말을 Claude가 어떻게 이해했는지 보여 주고,
# 서로 같은 표현을 같은 뜻으로 쓰는지 맞추는 단계입니다. 요구사항을 구체화하지는 않습니다(구체화는 인터뷰에서 합니다).
# 사용자가 "맞아요"를 고르면 묻지 않고 바로 인터뷰 단계로 넘어갑니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);

sub name { 'confirm' }

sub rules {
    my ($self) = @_;
    my ($h, $y, $n) = (CONFIRM_HEADER, CONFIRM_YES, CONFIRM_NO);
    return <<"EOF";
- 이 단계의 목적은 표현 맞추기입니다. 사용자가 한 말을 Claude의 말로 바꿔 "이렇게 이해했습니다"라고 본문에 씁니다. 핵심 표현을 어떤 뜻으로 받아들였는지, 서로 다르게 이해할 수 있는 표현이 무엇인지 짚습니다.
- 목표, 범위, 하지 않을 것, 완료 기준으로 쪼개는 구체화는 하지 않습니다. 구체화는 인터뷰 단계에서 합니다.
- 본문을 쓴 뒤 AskUserQuestion으로 맞는지 묻습니다. 질문 창이 열리면 본문이 보이지 않으므로, 질문 문장은 "이렇게 이해했습니다. 맞나요?"로 시작하고 그 뒤에 이해한 내용의 요약을 몇 줄로 붙입니다. 요약에는 핵심 표현과 그것을 어떻게 받아들였는지를 적습니다. header는 "$h", 선택지는 "$y"와 "$n"입니다.
- 사용자가 "$n"를 고르거나 직접 답하면, 그 말을 반영해 다시 이해한 내용을 본문에 쓰고, 고친 이해의 요약을 질문 창에 넣어 다시 묻습니다.
- 사용자가 "$y"를 고르기 전에는 파일 수정, 쓰기 에이전트 호출, 브랜치 생성이 막힙니다.
EOF
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    my $deliverable = ($state->get('kind') // '') eq 'deliverable';
    return "[dev-flow] 지금은 이해 확인 단계입니다. " . ($deliverable ? "결과물 요청: " : "요구사항: ") . $self->title_of($state) . "\n" . $self->rules
        . ($deliverable ? "- 결과물 요청이라 인터뷰는 하지 않습니다. 그래서 이해한 내용에 조사 범위, 결과물의 형태와 양식, 목적처럼 서로 다르게 이해할 수 있는 부분까지 적습니다. \"맞아요\"를 받으면 바로 작업합니다.\n" : "")
        . "사용자가 이 요구사항을 그만두거나 전혀 다른 일을 시키면, AskUserQuestion으로 흐름을 끝낼지 확인한 뒤 Bash로 `: dev-flow cancel`을 실행합니다.\n";
}

sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my ($h, $y) = (CONFIRM_HEADER, CONFIRM_YES);
    return $self->result->block(
        "[dev-flow] 이해 확인 단계라서 막았습니다. 이해한 내용을 본문에 쓰고 AskUserQuestion(header \"$h\")으로 이해한 내용의 요약을 질문 창에 넣어 맞는지 물어, 사용자가 \"$y\"를 고른 뒤에 진행하세요."
    );
}

sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my ($q) = grep { $_->{header} eq CONFIRM_HEADER } $ctx->answered_questions;
    return undef unless $q;
    my $answer = $q->{answer} // '';
    my $r = $self->result;
    if (index($answer, CONFIRM_YES) == 0) {
        if (($state->get('kind') // '') eq 'deliverable') {
            $flow->finish($state, $ctx);
            $r->add_context("[dev-flow] 사용자가 이해한 내용이 맞다고 확인했습니다. 결과물 요청이라 인터뷰는 하지 않습니다. "
                . "진행 여부를 다시 묻지 말고 확인한 이해대로 바로 작업을 시작합니다.");
            return $r;
        }
        $flow->go($state, 'interview');
        $r->add_context("[dev-flow] 사용자가 이해한 내용이 맞다고 확인했습니다. 진행 여부를 다시 묻지 말고 바로 인터뷰를 시작합니다. "
            . "\"이제 모호한 부분을 없애고 요구사항을 구체화하는 인터뷰를 시작합니다\"처럼 한 문장으로 알린 뒤 진행합니다.\n"
            . $flow->phase('interview')->rules);
    }
    else {
        $r->add_context("[dev-flow] 사용자가 고칠 부분이 있다고 답했습니다 (답: $answer). "
            . "답을 반영해 다시 이해한 내용을 본문에 쓰고, AskUserQuestion(header \"" . CONFIRM_HEADER . "\")으로 맞는지 다시 묻습니다. "
            . "질문 창이 열리면 본문이 보이지 않으므로, 질문 문장을 \"이렇게 이해했습니다. 맞나요?\"로 시작하고 고친 이해의 요약을 질문 창에 넣습니다.");
    }
    return $r;
}

1;
