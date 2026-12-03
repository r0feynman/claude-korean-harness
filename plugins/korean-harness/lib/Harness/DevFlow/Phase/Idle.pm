package Harness::DevFlow::Phase::Idle;
# 대기 단계: 진행 중인 요구사항이 없습니다.
# 요청마다 처음으로 무언가를 바꾸기 전에 Claude가 이 요청을 분류했는지 확인합니다.
# 요구사항 흐름은 Claude가 `: dev-flow requirement <제목>` 신호를 보낼 때만 시작합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);

sub name { 'idle' }

sub guidance {
    return <<"EOF";
[dev-flow] 먼저 이 요청이 새 요구사항인지 판단합니다.
- 새 요구사항(새 기능, 동작 변경, 새 프로젝트, 아이디어 실현): 바로 구현하지 않습니다. Bash로 `: dev-flow requirement <짧은 제목>`을 실행해 이해 확인 단계를 시작합니다. 그러면 이해 확인 단계 안내가 이어집니다.
- 단순 작업(질문 답변, 작은 수정, 이미 정리된 작업 이어 하기): 처음으로 파일을 바꾸거나 쓰기 에이전트를 부르기 전에 Bash로 `: dev-flow task`를 한 번 실행합니다.
EOF
}

sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my $pid = $ctx->prompt_id;
    return undef unless defined $pid;                       # 요청 번호를 모르면 막지 않습니다.
    return undef if ($state->get('classified_prompt') // '') eq $pid;
    return $self->result->block(<<"EOF");
[dev-flow] 이번 요청을 아직 분류하지 않아서 막았습니다. 둘 중 하나를 한 뒤 다시 진행하세요.
- 새 요구사항이면: Bash로 `: dev-flow requirement <짧은 제목>`을 실행해 이해 확인 단계를 시작합니다.
- 단순 작업이거나 정리된 작업을 이어 하는 것이면: Bash로 `: dev-flow task`를 실행합니다.
EOF
}

1;
