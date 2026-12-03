package Harness::DevFlow::Phase::Idle;
# 대기 단계: 진행 중인 요구사항이 없습니다.
# 요청마다 처음으로 무언가를 바꾸기 전에 Claude가 이 요청을 분류했는지 확인합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);

sub name { 'idle' }

sub guidance {
    my ($self, $ctx, $state) = @_;
    my ($h, $y, $n) = (CONFIRM_HEADER, CONFIRM_YES, CONFIRM_NO);
    return <<"EOF";
[dev-flow] 먼저 이 요청이 새 요구사항인지 판단합니다.
- 새 요구사항(새 기능, 동작 변경, 새 프로젝트, 아이디어 실현): 바로 구현하지 않습니다. 요구사항을 Claude의 말로 정리하고, 그 내용을 질문 문장 안에 직접 적어 AskUserQuestion으로 이해가 맞는지 묻습니다. header는 "$h", 선택지는 "$y"와 "$n"입니다. 이때부터 이해 확인 단계가 시작됩니다.
- 단순 작업(질문 답변, 작은 수정, 이미 정리된 작업 이어 하기): 처음으로 파일을 바꾸거나 에이전트를 부르기 전에 Bash로 `: dev-flow task`를 한 번 실행합니다.
EOF
}

sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    # 이해 확인 질문을 보내면 요구사항 흐름이 시작됩니다.
    if ($ctx->tool_name eq 'AskUserQuestion' && grep { ($_->{header} // '') eq CONFIRM_HEADER } $ctx->questions) {
        $flow->start($state, undef);
        return undef;
    }
    return undef unless $self->is_mutating($ctx);
    my $pid = $ctx->prompt_id;
    return undef unless defined $pid;                       # 요청 번호를 모르면 막지 않습니다.
    return undef if ($state->get('classified_prompt') // '') eq $pid;
    my ($h) = (CONFIRM_HEADER);
    return $self->result->block(<<"EOF");
[dev-flow] 이번 요청을 아직 분류하지 않아서 막았습니다. 둘 중 하나를 한 뒤 다시 진행하세요.
- 새 요구사항이면: 요구사항을 정리해 보여 주고 AskUserQuestion(header "$h")으로 이해가 맞는지 묻습니다.
- 단순 작업이거나 정리된 작업을 이어 하는 것이면: Bash로 `: dev-flow task`를 실행합니다.
EOF
}

1;
