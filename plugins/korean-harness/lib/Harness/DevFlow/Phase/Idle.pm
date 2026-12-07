package Harness::DevFlow::Phase::Idle;
# 대기 단계: 진행 중인 요구사항이 없습니다.
# 요청마다 처음으로 무언가를 바꾸기 전에 Claude가 이 요청을 분류했는지 확인합니다.
# 흐름은 Claude가 `: dev-flow requirement <제목>`이나 `: dev-flow deliverable <제목>` 신호를 보낼 때만 시작합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);

sub name { 'idle' }

sub guidance {
    return <<"EOF2";
[dev-flow] 먼저 이 요청의 종류를 판단합니다.
- 새 요구사항(새 기능, 동작 변경, 새 프로젝트, 아이디어 실현): 바로 구현하지 않습니다. Bash로 `: dev-flow requirement <짧은 제목>`을 실행합니다. 이해 확인과 인터뷰를 거칩니다.
- 결과물을 만드는 요청(조사 보고서, 문서, 아티팩트, 데이터 정리처럼 기능 구현은 아니지만 파일이나 페이지가 나오는 일): Bash로 `: dev-flow deliverable <짧은 제목>`을 실행합니다. 이해 확인만 거치고 인터뷰는 하지 않습니다.
- 단순 작업(질문 답변, 작은 수정, 이해 확인을 이미 거친 작업 이어 하기): 처음으로 파일을 바꾸거나 쓰기 에이전트를 부르기 전에 Bash로 `: dev-flow task`를 한 번 실행합니다.
- 조사, 범위, 양식처럼 서로 다르게 이해할 수 있는 부분이 있으면 단순 작업이 아닙니다.
EOF2
}

sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my $pid = $ctx->prompt_id;
    return undef unless defined $pid;                       # 요청 번호를 모르면 막지 않습니다.
    return undef if ($state->get('classified_prompt') // '') eq $pid;
    return $self->result->block(<<"EOF2");
[dev-flow] 이번 요청을 아직 분류하지 않아서 막았습니다. 셋 중 하나를 한 뒤 다시 진행하세요.
- 새 요구사항이면: Bash로 `: dev-flow requirement <짧은 제목>`을 실행해 이해 확인 단계를 시작합니다.
- 결과물을 만드는 요청이면: Bash로 `: dev-flow deliverable <짧은 제목>`을 실행해 이해 확인 단계를 시작합니다.
- 단순 작업이거나 이해 확인을 거친 작업을 이어 하는 것이면: Bash로 `: dev-flow task`를 실행합니다.
EOF2
}


1;
