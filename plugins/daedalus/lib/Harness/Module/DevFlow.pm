package Harness::Module::DevFlow;
# 요구사항 흐름 모듈입니다. 단계 순서: 대기(idle) → 이해 확인(confirm) → 인터뷰(interview) → 구현 계획(plan) → 구현(implement).
# 이 클래스는 지금 단계 객체에 일을 넘기고 단계 전환만 기록합니다. 단계별 규칙은 각 Phase 클래스에 있습니다.
# 새 단계(예: 이슈 작성)를 붙일 때는 Phase 클래스를 만들고 PHASES에 한 줄 더하면 됩니다.
#
# 신호 명령: Bash로 `: dev-flow <동작> [인자]`를 실행합니다.
#   requirement: 새 요구사항. 이해 확인 → 인터뷰를 거칩니다.
#   deliverable: 결과물(조사 보고서, 문서, 아티팩트 등)을 만드는 요청. 이해 확인만 거치고 인터뷰는 하지 않습니다.
#   공통 신호(task, requirement, deliverable, cancel)는 PreToolUse에서 바로 처리합니다.
#   단계 전용 신호(예: 인터뷰의 table, point, 계획의 plan)는 PostToolUse에서 단계 객체가 처리하고 결과를 Claude에게 알려 줍니다.
#   하위 에이전트(서브에이전트)는 공통 신호를 보낼 수 없습니다(막음). 흐름은 메인 세션만 바꿉니다.
#
# 단계 객체로 넘기는 일:
#   PreToolUse   메인 세션은 before_tool, 하위 에이전트는 before_subagent_tool
#   PostToolUse  AskUserQuestion은 after_question, 신호가 아닌 Bash는 after_bash, 단계 전용 신호는 signal
#   SubagentStart, SubagentStop  on_subagent_start, on_subagent_stop
#
# 서브에이전트 개수: 모든 단계에서 상태의 agents 칸에 AgentSlots로 셉니다(읽기 전용 에이전트 포함).
#   메인 세션의 Agent/Task가 단계에서 막히지 않으면 예약, SubagentStart면 실행 중, SubagentStop이 막히지 않으면 끝.
#   상한 기본값은 설정 agent_limit(기본 5)이고, 승인해서 올린 상한은 요구사항이 시작하거나 끝나면 되돌립니다.
#   단계 객체는 $flow->slots($state)로 읽고, 바꿨으면 $flow->save_slots($state)로 저장 표시를 합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::Config;
use Harness::DevFlow::Protocol qw(parse_signal);
use Harness::DevFlow::AgentSlots;
use Scalar::Util qw(weaken);
use Harness::DevFlow::Phase::Idle;
use Harness::DevFlow::Phase::Confirm;
use Harness::DevFlow::Phase::Interview;
use Harness::DevFlow::Phase::Plan;
use Harness::DevFlow::Phase::Implement;

use constant PHASES => [
    'Harness::DevFlow::Phase::Idle',
    'Harness::DevFlow::Phase::Confirm',
    'Harness::DevFlow::Phase::Interview',
    'Harness::DevFlow::Phase::Plan',
    'Harness::DevFlow::Phase::Implement',
];
use constant COMMON_SIGNALS => { map { $_ => 1 } qw(task requirement deliverable cancel) };

sub init {
    my ($self) = @_;
    my $cfg = Harness::Config->new(file => $self->{root} ? "$self->{root}/etc/dev-flow.conf" : undef);
    my $limit = $cfg->get('agent_limit', 5);
    $self->{agent_limit} = (defined $limit && $limit =~ /^[1-9]\d*$/) ? 0 + $limit : 5;
    # 단계 객체가 안내문을 만들 때도 에이전트 수를 볼 수 있게 이 객체를 넘깁니다(약한 참조).
    $self->{phases} = { map { my $p = $_->new(config => $cfg, flow => $self); weaken($p->{flow}); ($p->name => $p) } @{ +PHASES } };
}

sub events { qw(UserPromptSubmit PreToolUse PostToolUse SubagentStart SubagentStop) }

sub phase { $_[0]{phases}{ $_[1] } // $_[0]{phases}{idle} }
sub current { my ($self, $state) = @_; $self->phase($state->get('phase') // 'idle') }

# ---- 서브에이전트 개수 ----
sub agent_limit { $_[0]{agent_limit} // 5 }

# AgentSlots 객체를 돌려줍니다. 객체는 상태의 agents 해시를 그 자리에서 고치므로, 바꾼 뒤 save_slots를 부릅니다.
sub slots {
    my ($self, $state) = @_;
    my $data = $state->get('agents');
    $state->set(agents => $data = {}) unless ref $data eq 'HASH';
    return Harness::DevFlow::AgentSlots->new(data => $data, default_limit => $self->agent_limit);
}

sub save_slots { my ($self, $state) = @_; $state->set(agents => $state->get('agents')) }

sub reset_agent_limit {
    my ($self, $state) = @_;
    $self->slots($state)->reset_limit;
    $self->save_slots($state);
}

sub is_agent_tool { my $t = $_[1]->tool_name; $t eq 'Agent' || $t eq 'Task' }
sub blocked { my ($r) = @_; ref $r && $r->is_blocked }

# ---- 단계 전환: 상태를 바꾸는 곳은 이 세 메서드뿐입니다 ----
sub go { my ($self, $state, $name) = @_; $state->set(phase => $name, phase_since => time) }

sub start {
    my ($self, $state, $title, $kind) = @_;
    $state->del(qw(summary answers interview plan work));
    $self->reset_agent_limit($state);
    $state->set(kind => $kind // 'requirement');
    $state->set(title => $title) if defined $title && length $title;
    $self->go($state, 'confirm');
}

sub finish {
    my ($self, $state, $ctx, %extra) = @_;
    my $all = $state->all;
    my $plan = $all->{plan};
    $state->set(last_requirement => {
        title => $all->{title}, summary => $all->{summary}, answers => $all->{answers},
        interview => $all->{interview}, kind => $all->{kind}, finished_at => time,
        (ref $plan eq 'HASH' && defined $plan->{path} ? (plan => $plan->{path}) : ()), %extra,
    });
    $state->del(qw(title summary answers interview kind plan work));
    $self->reset_agent_limit($state);
    $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
    $self->go($state, 'idle');
}

# ---- 이벤트 처리 ----
sub on_user_prompt_submit {
    my ($self, $ctx, $state) = @_;
    my $text = $self->current($state)->guidance($ctx, $state);
    return $text ? $self->result->add_context($text) : undef;
}

sub on_pre_tool_use {
    my ($self, $ctx, $state) = @_;
    if (my ($act, $arg) = parse_signal($ctx->bash_command)) {
        if (COMMON_SIGNALS->{$act}) {
            return $self->result->block("[dev-flow] 서브에이전트는 흐름을 바꾸는 신호(`$act`)를 쓸 수 없습니다. "
                . "task, requirement, deliverable, cancel은 메인 세션만 보냅니다.") if $ctx->is_subagent;
            return $self->common_signal($ctx, $state, $act, $arg);
        }
        return undef if $self->current($state)->handles_signal($act);    # PostToolUse에서 처리
        return $self->result->block("[dev-flow] `$act` 신호는 지금 단계(" . $self->current($state)->name
            . ")에서 쓸 수 없습니다. 공통 신호: task, requirement <제목>, deliverable <제목>, cancel. 인터뷰 단계 신호: table, point. 계획 단계 신호: plan <경로>. 구현 단계 신호: unit <단위>, done <단위>, complete.");
    }
    my $phase = $self->current($state);
    return $phase->before_subagent_tool($ctx, $state, $self) if $ctx->is_subagent;
    my $res = $phase->before_tool($ctx, $state, $self);
    if ($self->is_agent_tool($ctx) && !blocked($res)) {    # 단계에서 막히지 않은 에이전트는 자리를 예약합니다.
        $self->slots($state)->reserve;
        $self->save_slots($state);
    }
    return $res;
}

sub on_post_tool_use {
    my ($self, $ctx, $state) = @_;
    if ($ctx->tool_name eq 'Bash') {
        my ($act, $arg) = parse_signal($ctx->bash_command);
        return $self->current($state)->after_bash($ctx, $state, $self) unless defined $act;
        if ($act eq 'requirement' || $act eq 'deliverable') {    # 흐름을 막 시작했으면 이해 확인 단계 안내를 바로 줍니다.
            my $text = $self->current($state)->guidance($ctx, $state);
            return $text ? $self->result->add_context($text) : undef;
        }
        return undef if COMMON_SIGNALS->{$act};
        return $self->current($state)->signal($ctx, $state, $self, $act, $arg);
    }
    return undef unless $ctx->tool_name eq 'AskUserQuestion';
    return $self->current($state)->after_question($ctx, $state, $self);
}

sub on_subagent_start {
    my ($self, $ctx, $state) = @_;
    if (defined $ctx->agent_id) {
        $self->slots($state)->started($ctx->agent_id);
        $self->save_slots($state);
    }
    return $self->current($state)->on_subagent_start($ctx, $state, $self);
}

sub on_subagent_stop {
    my ($self, $ctx, $state) = @_;
    my $res = $self->current($state)->on_subagent_stop($ctx, $state, $self);
    if (defined $ctx->agent_id && !blocked($res)) {    # 막아서 서브에이전트가 계속 일하면 아직 실행 중입니다.
        $self->slots($state)->stopped($ctx->agent_id);
        $self->save_slots($state);
    }
    return $res;
}

sub common_signal {
    my ($self, $ctx, $state, $act, $arg) = @_;
    if ($act eq 'task') {
        $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
    }
    elsif ($act eq 'requirement' || $act eq 'deliverable') {
        $self->start($state, $arg, $act);
    }
    elsif ($act eq 'cancel') {
        $state->del(qw(title summary answers interview kind plan work));
        $self->reset_agent_limit($state);
        $self->go($state, 'idle');
        $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
    }
    return undef;
}

1;
