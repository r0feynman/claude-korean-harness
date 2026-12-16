package Harness::DevFlow::Phase::Implement;
# 구현 단계: 승인된 계획(상태의 plan 칸)에 따라 작업 단위를 서브에이전트에게 맡깁니다.
#   메인 세션은 오케스트레이터입니다. 코드와 테스트는 직접 고치지 않고, MainPolicy가 허용한 경로(계획서와 문서)와
#   Bash(읽기 전용, git, gh, 그리고 계획의 단위 테스트와 전체 테스트 명령)만 씁니다.
#   단위별 진행 상태는 상태의 work 칸에 둡니다: work => { <단위> => { status => 'todo'|'active'|'done', ... } }
#   work에 없는 단위는 todo입니다. work를 읽고 쓰는 일은 work, unit_status, set_unit 메서드로만 합니다.
#   에이전트 배정: 메인 세션이 부르는 에이전트는 읽기 전용까지 모두 개수에 들어가고, 상한($flow->slots)을 넘으면 막습니다.
#   쓰기 에이전트는 프롬프트에 `: dev-flow unit <단위>`로 단위 하나를 알려야 하고, 통과하면 그 단위를 active로 표시합니다.
#   상한은 "에이전트 추가" 질문에 사용자가 "N개까지 허용"으로 답하면 올립니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::MainPolicy;

use constant STATUS_LABEL => { todo => '대기', active => '진행 중', done => '완료' };

sub name { 'implement' }

sub init {
    my ($self) = @_;
    $self->{policy} = Harness::DevFlow::MainPolicy->new(config => $self->config, bash => $self->{bash});
}

sub policy { $_[0]{policy} }

# DevFlow 모듈: 넘겨받은 $flow가 없으면(예: 계획 단계가 안내문만 빌려 갈 때) 만들 때 받은 flow를 씁니다.
sub flow { my ($self, $flow) = @_; $flow // $self->{flow} }

# 서브에이전트 개수(AgentSlots). flow가 없으면 undef입니다.
sub slots {
    my ($self, $state, $flow) = @_;
    $flow = $self->flow($flow);
    return $flow ? $flow->slots($state) : undef;
}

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
    my ($self, $limit) = @_;
    my ($h, $w, $mark) = (AGENT_HEADER, AGENT_WAIT, RECOMMEND_MARK);
    return <<"EOF";
이 단계에서 메인 세션은 오케스트레이터입니다.
1. 코드와 테스트는 직접 고치지 않습니다. 작업 단위마다 서브에이전트(Agent)에게 맡깁니다.
2. 작업 단위 하나를 맡길 때 Agent 프롬프트에 "가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행하라"는 지시를 넣습니다.
3. 선행 단위가 모두 끝난 단위만 맡깁니다. 서로 병렬인 단위는 함께 맡길 수 있습니다.
4. 동시에 실행 중인 서브에이전트는 ${limit}개까지입니다. 읽기 전용 에이전트도 개수에 들어갑니다.
   더 띄워야 하면 AskUserQuestion header "$h"으로 승인받습니다. 선택지는 "<상한+1>개까지 허용 $mark"와 "$w"입니다.
5. 작업 단위가 끝날 때마다 사용자에게 단위별 상태를 짧은 표로 보여 줍니다.
6. 계획서와 문서 고치기, 커밋, 테스트 실행은 메인 세션이 직접 해도 됩니다.
EOF
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    my $full = $self->plan($state)->{full_test};
    my $slots = $self->slots($state);
    return "[dev-flow] 지금은 구현 단계입니다. 요구사항: " . $self->title_of($state) . "\n"
        . "진행 표:\n" . $self->progress_table($state) . "\n"
        . $self->ready_text($state) . "\n"
        . (defined $full ? "전체 테스트: $full\n" : '')
        . ($slots ? '동시 실행 서브에이전트: 실행 중 ' . $slots->active . '개 / 상한 ' . $slots->limit . "개\n" : '')
        . $self->rules($slots ? $slots->limit : 5);
}

sub ready_text {
    my ($self, $state) = @_;
    my @ready = $self->ready_units($state);
    return '지금 시작할 수 있는 단위: ' . (@ready ? join(', ', @ready) : '없음');
}

# ---- 도구 실행 전 (메인 세션) ----
sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    my $t = $ctx->tool_name;
    return $self->before_agent($ctx, $state, $flow) if $t eq 'Agent' || $t eq 'Task';
    return undef unless $self->is_mutating($ctx);
    my ($ok, $why) = $self->policy->check($ctx, $self->test_commands($state));
    return undef if $ok;
    return $self->result->block("[dev-flow] $why 구현 단계에서 메인 세션은 코드를 직접 고치지 않습니다. "
        . "이 일은 작업 단위를 맡은 서브에이전트에게 맡깁니다.");
}

# ---- 에이전트 배정 ----
# 자리와 단위를 모두 검사한 뒤에만 단위 상태를 바꿉니다. 막히면 아무것도 바꾸지 않습니다.
sub before_agent {
    my ($self, $ctx, $state, $flow) = @_;
    my $slots = $self->slots($state, $flow);
    if ($slots && !$slots->has_room) {
        my ($n, $limit) = ($slots->active, $slots->limit);
        return $self->result->block("[dev-flow] 동시에 실행 중인 서브에이전트가 상한에 닿아 막았습니다(실행 중 ${n}개, 상한 ${limit}개). "
            . "읽기 전용 에이전트도 개수에 들어갑니다. 하나가 끝나기를 기다리거나, 더 띄워야 하면 AskUserQuestion으로 승인받습니다. "
            . 'header "' . AGENT_HEADER . '", 선택지 "' . ($limit + 1) . '개까지 허용 ' . RECOMMEND_MARK . '"과 "' . AGENT_WAIT . '".');
    }
    return undef unless $self->is_mutating($ctx);    # 읽기 전용 에이전트는 단위를 맡지 않습니다.
    my ($id, $why) = $self->assignable_unit($state, $ctx->tool_input->{prompt});
    return $self->result->block("[dev-flow] 구현 단계에서 쓰기 에이전트 배정을 막았습니다. $why " . $self->ready_text($state))
        unless defined $id;
    $self->set_unit($state, $id, status => 'active');
    return undef;
}

# 프롬프트에 적힌 단위 이름들 (중복은 하나로, 적힌 순서대로)
sub prompt_units {
    my ($self, $prompt) = @_;
    my %seen;
    return grep { !$seen{$_}++ } ($prompt // '') =~ /:\s*dev-flow\s+unit\s+([A-Za-z][A-Za-z0-9_-]*)/g;
}

# 돌려주는 값: (단위 이름) 또는 (undef, 이유)
sub assignable_unit {
    my ($self, $state, $prompt) = @_;
    my @ids = $self->prompt_units($prompt);
    return (undef, '프롬프트에 맡길 작업 단위가 없습니다. Agent 프롬프트에 "가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행하라"는 지시를 넣습니다.')
        unless @ids;
    return (undef, '프롬프트에 작업 단위가 여럿(' . join(', ', @ids) . ') 있습니다. 에이전트 하나에는 단위 하나만 맡기고, 병렬 단위는 에이전트를 따로 띄웁니다.')
        if @ids > 1;
    my ($id) = @ids;
    my ($unit) = grep { $_->{id} eq $id } $self->units($state);
    return (undef, "`$id`은 계획에 없는 단위입니다. 계획의 단위: " . join(', ', map { $_->{id} } $self->units($state)) . '.')
        unless $unit;
    my $status = $self->unit_status($state, $id);
    return (undef, "`$id`은 이미 끝났습니다.") if $status eq 'done';
    return (undef, "`$id`은 이미 다른 에이전트가 맡고 있습니다.") if $status eq 'active';
    my @wait = grep { $self->unit_status($state, $_) ne 'done' } @{ $unit->{deps} // [] };
    return (undef, "`$id`의 선행 단위(" . join(', ', @wait) . ')가 아직 끝나지 않았습니다.') if @wait;
    return ($id);
}

# ---- 답을 받은 뒤: 에이전트 상한 올리기 ----
sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my ($q) = grep { $_->{header} eq AGENT_HEADER } $ctx->answered_questions;
    return undef unless $q;
    my $answer = $q->{answer} // '';
    my $slots = $self->slots($state, $flow) or return undef;
    my $r = $self->result;
    if ($answer =~ /(\d+)\s*개/) {
        my $n = $1;
        if ($slots->set_limit($n)) {
            $self->flow($flow)->save_slots($state);
            return $r->add_context("[dev-flow] 동시 실행 서브에이전트 상한을 ${n}개로 올렸습니다. 이 요구사항이 끝날 때까지 유지됩니다.");
        }
        return $r->add_context("[dev-flow] 답한 ${n}개가 지금 상한 " . $slots->limit . '개보다 크지 않아 상한을 그대로 둡니다. '
            . '하나가 끝나기를 기다리거나, 더 큰 수로 다시 승인받습니다.');
    }
    return $r->add_context("[dev-flow] 사용자가 에이전트를 더 띄우지 않기로 했습니다(답: $answer). "
        . '실행 중인 서브에이전트 하나가 끝나기를 기다립니다. 끝나면 다음 단위를 맡깁니다.');
}

1;
