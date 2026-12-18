package Harness::Module::DevFlow;
# 요구사항 흐름 모듈입니다. 단계 순서: 대기(idle) → 이해 확인(confirm) → 인터뷰(interview) → 구현 계획(plan) → 구현(implement).
# 이 클래스는 지금 단계 객체에 일을 넘기고 단계 전환만 기록합니다. 단계별 규칙은 각 Phase 클래스에 있습니다.
# 새 단계(예: 이슈 작성)를 붙일 때는 Phase 클래스를 만들고 PHASES에 한 줄 더하면 됩니다.
#
# 신호 명령: Bash로 `: dev-flow <동작> [인자]`를 실행합니다.
#   requirement: 새 요구사항. 이해 확인 → 인터뷰를 거칩니다.
#   deliverable: 결과물(조사 보고서, 문서, 아티팩트 등)을 만드는 요청. 이해 확인만 거치고 인터뷰는 하지 않습니다.
#   공통 신호(task, requirement, deliverable, cancel)는 PreToolUse에서 바로 처리합니다.
#   신호는 명령 전체가 신호 한 줄일 때만 인정합니다. `: dev-flow`로 시작하는데 다른 명령이 붙어 있으면 막습니다.
#   따옴표 안의 글자는 셸 규칙대로 봅니다(Protocol::parse_signal). 예: `: dev-flow requirement "로그인 & 가입"`은 신호입니다.
#   plan, implement 단계의 cancel, requirement, deliverable은 바로 처리하지 않고 막습니다.
#   AskUserQuestion "흐름 취소"에서 "그만두기"를 고르면 흐름이 끝나고, 그 뒤에 새 흐름을 시작할 수 있습니다.
#   cancel은 classified_prompt를 기록하지 않습니다. 취소한 요청에서 이어 고치려면 다시 분류해야 합니다.
#   단계 전용 신호(예: 인터뷰의 table, point, 계획의 plan)는 PostToolUse에서 단계 객체가 처리하고 결과를 Claude에게 알려 줍니다.
#   하위 에이전트(서브에이전트)는 공통 신호를 보낼 수 없습니다(막음). 흐름은 메인 세션만 바꿉니다.
#
# 단계 객체로 넘기는 일:
#   PreToolUse   메인 세션은 before_tool, 하위 에이전트는 before_subagent_tool
#   PostToolUse  AskUserQuestion은 after_question, 신호가 아닌 Bash는 after_bash, 단계 전용 신호는 signal
#   SubagentStart, SubagentStop  on_subagent_start, on_subagent_stop
#
# 서브에이전트 개수: 모든 단계에서 상태의 agents 칸에 AgentSlots로 셉니다(읽기 전용 에이전트 포함).
#   메인 세션의 Agent/Task/SendMessage가 단계에서 막히지 않으면 예약, SubagentStart면 실행 중, SubagentStop이 막히지 않으면 끝.
#   구현 단계에서는 Agent/Task/SendMessage(멈춘 서브에이전트를 다시 깨움) 모두 자리가 없으면 이 모듈이 check_room으로 막습니다.
#   상한 기본값은 설정 agent_limit(기본 5)이고, 승인해서 올린 상한은 요구사항이 시작하거나 끝나면 되돌립니다.
#   단계 객체는 $flow->slots($state)로 읽고, 바꿨으면 $flow->save_slots($state)로 저장 표시를 합니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::Config;
use Harness::DevFlow::Protocol qw(parse_signal looks_like_signal CANCEL_HEADER CANCEL_KEEP CANCEL_STOP RECOMMEND_MARK AGENT_HEADER AGENT_WAIT);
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
use constant GUARDED_PHASES  => { map { $_ => 1 } qw(plan implement) };    # 지금 흐름을 사용자 승인 뒤에만 끝내는 단계
use constant GUARDED_SIGNALS => { map { $_ => 1 } qw(cancel requirement deliverable) };    # 지금 흐름을 끝내는 신호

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

# 서브에이전트를 띄우거나 다시 깨우는 도구: 개수를 셉니다.
sub is_agent_tool { my $t = $_[1]->tool_name; $t eq 'Agent' || $t eq 'Task' || $t eq 'SendMessage' }
sub blocked { my ($r) = @_; ref $r && $r->is_blocked }

# ---- 단계 전환: 상태를 바꾸는 곳은 go, start, finish, abort뿐입니다 ----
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
    $self->abort($state);
    $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
}

# 요구사항을 기록하지 않고 흐름을 끝냅니다(cancel). classified_prompt는 남기지 않아 같은 요청도 다시 분류해야 합니다.
sub abort {
    my ($self, $state) = @_;
    $state->del(qw(title summary answers interview kind plan work));
    $self->reset_agent_limit($state);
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
    my $cmd = $ctx->bash_command;
    if (my ($act, $arg) = parse_signal($cmd)) {
        if (COMMON_SIGNALS->{$act}) {
            return $self->result->block("[dev-flow] 서브에이전트는 흐름을 바꾸는 신호(`$act`)를 쓸 수 없습니다. "
                . "task, requirement, deliverable, cancel은 메인 세션만 보냅니다.") if $ctx->is_subagent;
            return $self->common_signal($ctx, $state, $act, $arg);
        }
        return undef if $self->current($state)->handles_signal($act);    # PostToolUse에서 처리
        return $self->result->block("[dev-flow] `$act` 신호는 지금 단계(" . $self->current($state)->name
            . ")에서 쓸 수 없습니다. 공통 신호: task, requirement <제목>, deliverable <제목>, cancel. 인터뷰 단계 신호: table, point. 계획 단계 신호: plan <경로>. 구현 단계 신호: unit <단위>, done <단위>, release <단위>, reset <단위>, complete, plan <경로>.");
    }
    return $self->result->block("[dev-flow] 신호처럼 보이지만 신호로 처리하지 않고 막았습니다. "
        . "신호는 다른 명령과 함께 쓰지 않습니다. `: dev-flow ...` 한 줄만 따로 실행합니다. "
        . "따옴표 바깥의 `;`, `&`, `|`, `<`, `>`와 큰따옴표 안이나 바깥의 백틱, `\$(`는 쓸 수 없습니다. "
        . "이런 글자는 작은따옴표로 감쌉니다. 줄바꿈과 닫히지 않은 따옴표도 쓸 수 없습니다.") if looks_like_signal($cmd);
    my $phase = $self->current($state);
    return $phase->before_subagent_tool($ctx, $state, $self) if $ctx->is_subagent;
    if ($self->is_agent_tool($ctx) && $phase->name eq 'implement') {
        my $res = $self->check_room($state);
        return $res if $res;
    }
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
    if (!$ctx->is_subagent) {
        my ($q) = grep { $_->{header} eq CANCEL_HEADER } $ctx->answered_questions;
        my $stop = CANCEL_STOP;
        if ($q && ($q->{answer} // '') =~ /^\s*\Q$stop\E/) {
            $self->abort($state);
            return $self->result->add_context("[dev-flow] 사용자가 그만두기로 해서 흐름을 끝냈습니다. 대기 단계로 돌아갑니다. "
                . "이 요청에서 파일을 고치려면 먼저 요청을 다시 분류합니다(`: dev-flow task` 등).");
        }
    }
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
    my $name = $self->current($state)->name;
    return $self->guarded_block($name, $act) if GUARDED_PHASES->{$name} && GUARDED_SIGNALS->{$act};
    if ($act eq 'task') {
        $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
    }
    elsif ($act eq 'requirement' || $act eq 'deliverable') {
        $self->start($state, $arg, $act);
    }
    elsif ($act eq 'cancel') {
        $self->abort($state);
    }
    return undef;
}

# plan, implement 단계에서 지금 흐름을 끝내는 신호를 막고, "흐름 취소" 질문으로 승인받으라고 안내합니다.
sub guarded_block {
    my ($self, $name, $act) = @_;
    my $why = $act eq 'cancel'
        ? "지금 단계($name)에서는 cancel을 바로 처리하지 않습니다. 구현 계획이나 구현을 그만두려면 사용자 승인이 필요합니다. "
        : "지금 단계($name)에서는 $act 신호를 바로 처리하지 않습니다. 지금 진행 중인 요구사항(계획 또는 구현)이 있습니다. "
          . '새 흐름을 시작하려면 먼저 사용자 승인을 받아 지금 흐름을 그만둡니다. ';
    return $self->result->block("[dev-flow] $why"
        . 'AskUserQuestion header "' . CANCEL_HEADER . '", 선택지 "' . CANCEL_KEEP . ' ' . RECOMMEND_MARK . '"과 "' . CANCEL_STOP . '"로 묻습니다. '
        . '사용자가 "' . CANCEL_STOP . '"를 고르면 흐름이 끝납니다.'
        . ($act eq 'cancel' ? '' : " 그 뒤에 `: dev-flow $act <제목>`을 다시 보냅니다."));
}

# 동시 실행 서브에이전트 자리가 없으면 막는 결과, 있으면 undef
sub check_room {
    my ($self, $state) = @_;
    my $slots = $self->slots($state);
    return undef if $slots->has_room;
    my ($n, $limit) = ($slots->active, $slots->limit);
    return $self->result->block("[dev-flow] 동시에 실행 중인 서브에이전트가 상한에 닿아 막았습니다(실행 중 ${n}개, 상한 ${limit}개). "
        . "읽기 전용 에이전트와 SendMessage로 다시 깨우는 서브에이전트도 개수에 들어갑니다. 하나가 끝나기를 기다리거나, 더 띄워야 하면 AskUserQuestion으로 승인받습니다. "
        . 'header "' . AGENT_HEADER . '", 선택지 "' . ($limit + 1) . '개까지 허용 ' . RECOMMEND_MARK . '"과 "' . AGENT_WAIT . '".');
}

1;
