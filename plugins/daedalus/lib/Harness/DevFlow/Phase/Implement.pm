package Harness::DevFlow::Phase::Implement;
# 구현 단계: 승인된 계획(상태의 plan 칸)에 따라 작업 단위를 서브에이전트에게 맡깁니다.
#   메인 세션은 오케스트레이터입니다. 코드와 테스트는 직접 고치지 않고, MainPolicy가 허용한 경로(계획서와 문서)와
#   Bash(읽기 전용, git, gh, 그리고 계획의 단위 테스트와 전체 테스트 명령)만 씁니다.
#   단위별 진행 상태는 상태의 work 칸에 둡니다: work => { <단위> => { status => 'todo'|'active'|'done', ... } }
#   work에 없는 단위는 todo입니다. work를 읽고 쓰는 일은 work, unit_status, set_unit 메서드로만 합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::MainPolicy;

use constant AGENT_LIMIT => 5;    # 동시에 실행할 서브에이전트 기본 상한
use constant STATUS_LABEL => { todo => '대기', active => '진행 중', done => '완료' };

sub name { 'implement' }

sub init {
    my ($self) = @_;
    $self->{policy} = Harness::DevFlow::MainPolicy->new(config => $self->config, bash => $self->{bash});
}

sub policy { $_[0]{policy} }

# ---- 계획과 진행 상태 ----
sub _hash { my ($v) = @_; ref $v eq 'HASH' ? $v : {} }
sub plan  { my ($self, $state) = @_; _hash($state->get('plan')) }
sub work  { my ($self, $state) = @_; _hash($state->get('work')) }
sub units { my ($self, $state) = @_; @{ $self->plan($state)->{units} // [] } }

sub unit_status {
    my ($self, $state, $id) = @_;
    my $u = $self->work($state)->{$id};
    return (ref $u eq 'HASH' && $u->{status}) || 'todo';
}

# 단위 하나의 칸을 고칩니다. 주지 않은 칸은 그대로 둡니다.
sub set_unit {
    my ($self, $state, $id, %fields) = @_;
    my %work = %{ $self->work($state) };
    $work{$id} = { %{ $work{$id} // {} }, %fields };
    $state->set(work => \%work);
}

sub deps_done {
    my ($self, $state, $unit) = @_;
    return !grep { $self->unit_status($state, $_) ne 'done' } @{ $unit->{deps} // [] };
}

# 지금 시작할 수 있는 단위: 자신은 todo이고 선행이 모두 done입니다. 계획의 순서를 따릅니다.
sub ready_units {
    my ($self, $state) = @_;
    return map { $_->{id} }
        grep { $self->unit_status($state, $_->{id}) eq 'todo' && $self->deps_done($state, $_) } $self->units($state);
}

# 메인 세션이 실행해도 되는 테스트 명령: 계획의 단위 테스트와 전체 테스트
sub test_commands {
    my ($self, $state) = @_;
    my $p = $self->plan($state);
    return grep { defined && length } (map { $_->{test} } $self->units($state)), $p->{full_test};
}

# ---- 안내문 ----
sub progress_table {
    my ($self, $state) = @_;
    return join "\n", '| 단위 | 종류 | 상태 |', '|---|---|---|',
        map { "| $_->{id} | $_->{kind} | " . STATUS_LABEL->{ $self->unit_status($state, $_->{id}) } . ' |' } $self->units($state);
}

sub rules {
    my ($self) = @_;
    my $limit = AGENT_LIMIT;
    return <<"EOF";
이 단계에서 메인 세션은 오케스트레이터입니다.
1. 코드와 테스트는 직접 고치지 않습니다. 작업 단위마다 서브에이전트(Agent)에게 맡깁니다.
2. 작업 단위 하나를 맡길 때 Agent 프롬프트에 "가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행하라"는 지시를 넣습니다.
3. 선행 단위가 모두 끝난 단위만 맡깁니다. 서로 병렬인 단위는 함께 맡길 수 있습니다.
4. 동시에 실행 중인 서브에이전트는 기본 ${limit}개까지입니다.
5. 작업 단위가 끝날 때마다 사용자에게 단위별 상태를 짧은 표로 보여 줍니다.
6. 계획서와 문서 고치기, 커밋, 테스트 실행은 메인 세션이 직접 해도 됩니다.
EOF
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    my @ready = $self->ready_units($state);
    my $full = $self->plan($state)->{full_test};
    return "[dev-flow] 지금은 구현 단계입니다. 요구사항: " . $self->title_of($state) . "\n"
        . "진행 표:\n" . $self->progress_table($state) . "\n"
        . '지금 시작할 수 있는 단위: ' . (@ready ? join(', ', @ready) : '없음') . "\n"
        . (defined $full ? "전체 테스트: $full\n" : '')
        . $self->rules;
}

# ---- 도구 실행 전 (메인 세션) ----
sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my $t = $ctx->tool_name;
    return undef if $t eq 'Agent' || $t eq 'Task';    # 에이전트 배정 규칙은 U8에서 더합니다.
    my ($ok, $why) = $self->policy->check($ctx, $self->test_commands($state));
    return undef if $ok;
    return $self->result->block("[dev-flow] $why 구현 단계에서 메인 세션은 코드를 직접 고치지 않습니다. "
        . "이 일은 작업 단위를 맡은 서브에이전트에게 맡깁니다.");
}

1;
