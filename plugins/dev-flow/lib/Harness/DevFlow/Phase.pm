package Harness::DevFlow::Phase;
# dev-flow 단계의 기본 클래스입니다. 단계마다 아래 세 가지 동작만 정의합니다.
#   guidance($ctx, $state)            요청이 들어올 때 Claude에게 줄 안내문
#   before_tool($ctx, $state, $flow)  도구를 실행하기 전: 막을지 판단
#   after_question($ctx, $state, $flow)  AskUserQuestion 답을 받은 뒤: 다음 단계로 넘길지 판단
# 단계를 넘기는 일은 $flow->go($state, '단계 이름')으로만 합니다.
use strict;
use warnings;
use utf8;
use Harness::Result;
use Harness::BashIntent;
use Harness::DevFlow::Protocol qw(:all);

sub new { my ($class, %a) = @_; bless { bash => Harness::BashIntent->new, %a }, $class }

sub name { die 'name을 정의해야 합니다' }
sub guidance       { undef }
sub before_tool    { undef }
sub after_question { undef }

sub result { Harness::Result->new }
sub is_mutating { my ($self, $ctx) = @_; is_mutating_tool($ctx, $self->{bash}) }

sub title_of {
    my ($self, $state) = @_;
    my $t = $state->get('title');
    return (defined $t && length $t) ? $t : '(제목 없음)';
}

1;
