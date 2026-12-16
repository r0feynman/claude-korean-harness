package Harness::Module;
# 모든 모듈의 기본 클래스입니다.
# 새 모듈은 이 클래스를 상속하고 두 가지만 정하면 됩니다.
#   events: 구독할 훅 이벤트 목록
#   on_<이벤트>: 이벤트를 처리하는 메서드 (예: on_user_prompt_submit, on_pre_tool_use)
# 메서드는 (Context, 자기 상태 칸)을 받고 Harness::Result나 undef를 돌려줍니다.
use strict;
use warnings;
use Harness::Result;

sub new {
    my ($class, %a) = @_;
    my $self = bless {%a}, $class;
    $self->init;
    return $self;
}

sub init   { }
sub events { () }

sub name {
    my ($self) = @_;
    (my $n = ref $self || $self) =~ s/^Harness::Module:://;
    return $n;
}

sub handles {
    my ($self, $event) = @_;
    return scalar grep { $_ eq $event } $self->events;
}

sub handle {
    my ($self, $ctx, $state) = @_;
    (my $m = $ctx->event) =~ s/([a-z])([A-Z])/$1_$2/g;
    $m = 'on_' . lc $m;
    return $self->can($m) ? $self->$m($ctx, $state) : undef;
}

sub result { Harness::Result->new }

1;
