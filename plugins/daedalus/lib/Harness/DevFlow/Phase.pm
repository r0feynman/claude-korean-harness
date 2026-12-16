package Harness::DevFlow::Phase;
# dev-flow 단계의 기본 클래스입니다. 단계마다 아래 동작만 정의합니다.
#   guidance($ctx, $state)                    요청이 들어올 때 Claude에게 줄 안내문
#   before_tool($ctx, $state, $flow)          도구를 실행하기 전: 막을지 판단
#   after_question($ctx, $state, $flow)       AskUserQuestion 답을 받은 뒤: 다음 단계로 넘길지 판단
#   signal($ctx, $state, $flow, $act, $arg)   이 단계 전용 신호 명령 처리 (모르는 신호면 undef)
#   before_subagent_tool($ctx, $state, $flow) 하위 에이전트가 도구를 실행하기 전: 막을지 판단
#   after_bash($ctx, $state, $flow)           신호가 아닌 Bash를 실행한 뒤 (예: 테스트 결과 기록)
#   on_subagent_start($ctx, $state, $flow)    하위 에이전트가 시작될 때 (SubagentStart)
#   on_subagent_stop($ctx, $state, $flow)     하위 에이전트가 끝날 때 (SubagentStop)
# 정의하지 않은 동작은 undef(아무것도 하지 않음)입니다.
# 단계를 넘기는 일은 $flow->go($state, '단계 이름')으로만 합니다.
use strict;
use warnings;
use utf8;
use Harness::Result;
use Harness::Config;
use Harness::BashIntent;
use Harness::DevFlow::Protocol qw(:all);

sub new {
    my ($class, %a) = @_;
    my $self = bless { bash => Harness::BashIntent->new, config => Harness::Config->new, %a }, $class;
    $self->init;
    return $self;
}

sub init { }
sub name { die 'name을 정의해야 합니다' }
sub guidance       { undef }
sub before_tool    { undef }
sub after_question { undef }
sub signal         { undef }
sub before_subagent_tool { undef }
sub after_bash           { undef }
sub on_subagent_start    { undef }
sub on_subagent_stop     { undef }
sub signals        { () }    # 이 단계가 처리하는 신호 이름 목록
sub handles_signal { my ($self, $act) = @_; scalar grep { $_ eq $act } $self->signals }

sub config { $_[0]{config} }
sub result { Harness::Result->new }
sub is_mutating { my ($self, $ctx) = @_; is_mutating_tool($ctx, $self->{bash}) }

sub title_of {
    my ($self, $state) = @_;
    my $t = $state->get('title');
    return (defined $t && length $t) ? $t : '(제목 없음)';
}

1;
