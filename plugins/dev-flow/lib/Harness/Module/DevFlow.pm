package Harness::Module::DevFlow;
# 요구사항 흐름 모듈입니다. 대기(idle), 이해 확인(confirm), 인터뷰(interview) 단계를 오갑니다.
# 이 클래스는 지금 단계 객체에 일을 넘기고 단계 전환만 기록합니다. 단계별 규칙은 각 Phase 클래스에 있습니다.
# 새 단계(예: 이슈 작성, 구현 계획)를 붙일 때는 Phase 클래스를 만들고 PHASES에 한 줄 더하면 됩니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::DevFlow::Protocol qw(parse_signal);
use Harness::DevFlow::Phase::Idle;
use Harness::DevFlow::Phase::Confirm;
use Harness::DevFlow::Phase::Interview;

use constant PHASES => [
    'Harness::DevFlow::Phase::Idle',
    'Harness::DevFlow::Phase::Confirm',
    'Harness::DevFlow::Phase::Interview',
];

sub init {
    my ($self) = @_;
    $self->{phases} = { map { my $p = $_->new; ($p->name => $p) } @{ +PHASES } };
}

sub events { qw(UserPromptSubmit PreToolUse PostToolUse) }

sub phase { $_[0]{phases}{ $_[1] } // $_[0]{phases}{idle} }
sub current { my ($self, $state) = @_; $self->phase($state->get('phase') // 'idle') }

# ---- 단계 전환: 상태를 바꾸는 곳은 이 세 메서드뿐입니다 ----
sub go { my ($self, $state, $name) = @_; $state->set(phase => $name, phase_since => time) }

sub start {
    my ($self, $state, $title) = @_;
    $state->del(qw(summary answers));
    $state->set(title => $title) if defined $title && length $title;
    $self->go($state, 'confirm');
}

sub finish {
    my ($self, $state, $ctx) = @_;
    my $all = $state->all;
    $state->set(last_requirement => {
        title => $all->{title}, summary => $all->{summary}, answers => $all->{answers}, finished_at => time,
    });
    $state->del(qw(title summary answers));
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
        return $self->signal($ctx, $state, $act, $arg);
    }
    return undef if $ctx->is_subagent;    # 하위 에이전트는 메인 세션이 이미 단계를 통과한 뒤에만 생깁니다.
    return $self->current($state)->before_tool($ctx, $state, $self);
}

sub on_post_tool_use {
    my ($self, $ctx, $state) = @_;
    return undef unless $ctx->tool_name eq 'AskUserQuestion';
    return $self->current($state)->after_question($ctx, $state, $self);
}

sub signal {
    my ($self, $ctx, $state, $act, $arg) = @_;
    if ($act eq 'task') {
        $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
        return undef;
    }
    if ($act eq 'requirement') { $self->start($state, $arg); return undef }
    if ($act eq 'cancel') {
        $state->del(qw(title summary answers));
        $self->go($state, 'idle');
        $state->set(classified_prompt => $ctx->prompt_id) if defined $ctx->prompt_id;
        return undef;
    }
    return $self->result->block("[dev-flow] 알 수 없는 신호입니다: $act (쓸 수 있는 신호: task, requirement <제목>, cancel)");
}

1;
