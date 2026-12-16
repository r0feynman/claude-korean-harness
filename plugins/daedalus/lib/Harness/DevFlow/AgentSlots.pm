package Harness::DevFlow::AgentSlots;
# 동시에 실행 중인 서브에이전트 수를 셉니다.
# 훅은 실행할 때마다 새 프로세스라서, 상태는 받은 해시를 그 자리에서 고치고
# 저장은 호출한 쪽이 합니다.
# 칸: running => { agent_id => 시작 시각 }, pending => [예약 시각 ...], limit(없을 수 있음)
# 예약은 메인 세션이 Agent 도구를 부를 때(아직 agent_id를 모를 때) 잡고,
# 서브에이전트가 시작하면 가장 오래된 예약 하나가 실행 기록으로 바뀝니다.
use strict;
use warnings;
use utf8;

sub new {
    my ($class, %a) = @_;
    bless {
        data          => $a{data} // {},
        now           => $a{now} // time,
        default_limit => $a{default_limit} // 5,
        pending_ttl   => $a{pending_ttl} // 120,
        stale_ttl     => $a{stale_ttl} // 21600,
    }, $class;
}

sub _is_time    { defined $_[0] && !ref $_[0] && $_[0] =~ /^\d+(?:\.\d+)?$/ }
sub _is_pos_int { defined $_[0] && !ref $_[0] && $_[0] =~ /^[1-9]\d*$/ }

# 깨진 칸은 빈 값으로, 숫자가 아닌 예약 시각은 버립니다.
sub _running {
    my $d = $_[0]{data};
    $d->{running} = {} unless ref $d->{running} eq 'HASH';
    $d->{running};
}

sub _pending {
    my $d = $_[0]{data};
    $d->{pending} = [] unless ref $d->{pending} eq 'ARRAY';
    @{ $d->{pending} } = grep { _is_time($_) } @{ $d->{pending} };
    $d->{pending};
}

# 만료된 예약과 오래된 실행 기록을 지운 뒤 실행 중 수 + 예약 수
sub active {
    my $self = shift;
    my $now  = $self->{now};
    my $pending = $self->_pending;
    @$pending = grep { $now - $_ <= $self->{pending_ttl} } @$pending;
    my $running = $self->_running;
    for my $id (keys %$running) {
        my $t = $running->{$id};
        delete $running->{$id} unless _is_time($t) && $now - $t <= $self->{stale_ttl};
    }
    return scalar(keys %$running) + scalar(@$pending);
}

sub reserve { my $self = shift; push @{ $self->_pending }, $self->{now}; return }

sub started {
    my ($self, $id) = @_;
    my $running = $self->_running;
    return if exists $running->{$id};
    my $pending = $self->_pending;
    if (@$pending) {
        my $oldest = 0;
        $pending->[$_] < $pending->[$oldest] and $oldest = $_ for 1 .. $#$pending;
        splice @$pending, $oldest, 1;
    }
    $running->{$id} = $self->{now};
    return;
}

sub stopped { my ($self, $id) = @_; delete $self->_running->{$id}; return }

sub limit {
    my $self = shift;
    my $l = $self->{data}{limit};
    return _is_pos_int($l) ? $l : $self->{default_limit};
}

# 양의 정수이고 지금 상한보다 클 때만 올립니다. 올렸으면 참.
sub set_limit {
    my ($self, $n) = @_;
    return 0 unless _is_pos_int($n) && $n > $self->limit;
    $self->{data}{limit} = 0 + $n;
    return 1;
}

sub reset_limit { delete $_[0]{data}{limit}; return }

sub has_room { my $self = shift; $self->active < $self->limit }

1;
