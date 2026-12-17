use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use Harness::DevFlow::AgentSlots;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $T = 1_000_000;    # 고정 시각
sub slots { my ($h, %a) = @_; Harness::DevFlow::AgentSlots->new(data => $h, now => $T, %a) }

# ---- 빈 상태 ----
{
    my %h;
    my $s = slots(\%h);
    is $s->active, 0, '빈 상태는 0개';
    is $s->limit, 5, '기본 상한은 5';
    ok $s->has_room, '빈 상태는 여유 있음';
}

# ---- 예약과 시작, 종료 ----
{
    my %h;
    my $s = slots(\%h);
    $s->reserve;
    is $s->active, 1, '예약 하나는 1개로 셈';
    is scalar @{ $h{pending} }, 1, '예약이 데이터에 남음';
    $s->started('a1');
    is $s->active, 1, '시작하면 예약이 실행으로 바뀌어 여전히 1개';
    is_deeply $h{pending}, [], '시작하면 예약이 지워짐';
    is $h{running}{a1}, $T, '실행 기록에 시작 시각';
    $s->started('a1');
    is $s->active, 1, '같은 id가 두 번 와도 한 번만 셈';
    $s->started('a2');
    is $s->active, 2, '예약 없이 시작해도 셈';
    $s->stopped('a1');
    is $s->active, 1, '종료하면 줄어듦';
    ok !exists $h{running}{a1}, '종료한 id는 지워짐';
    $s->stopped('none');
    is $s->active, 1, '없는 id 종료는 아무 일도 하지 않음';
}

# ---- 가장 오래된 예약부터 지움 ----
{
    my %h = (pending => [$T - 10, $T - 50, $T - 5]);
    my $s = slots(\%h);
    $s->started('x');
    is_deeply [sort { $a <=> $b } @{ $h{pending} }], [$T - 10, $T - 5], '가장 오래된 예약 하나만 지움';
}

# ---- 만료 ----
{
    my %h = (
        pending => [$T - 121, $T - 120, $T],
        running => { old => $T - 21601, edge => $T - 21600, new => $T },
    );
    my $s = slots(\%h);
    is $s->active, 4, '만료된 예약과 오래된 실행 기록은 빼고 셈';
    is_deeply [sort { $a <=> $b } @{ $h{pending} }], [$T - 120, $T], '만료된 예약은 데이터에서 지움';
    is_deeply [sort keys %{ $h{running} }], [qw(edge new)], '오래된 실행 기록은 데이터에서 지움';
}
{
    my %h = (pending => [$T - 30]);
    is slots(\%h, pending_ttl => 10)->active, 0, 'pending_ttl을 바꿀 수 있음';
    %h = (running => { a => $T - 30 });
    is slots(\%h, stale_ttl => 10)->active, 0, 'stale_ttl을 바꿀 수 있음';
}

# ---- 상한 ----
{
    my %h;
    my $s = slots(\%h);
    $s->reserve for 1 .. 4;
    ok $s->has_room, '4개면 여유 있음';
    $s->reserve;
    ok !$s->has_room, '5개면 여유 없음';
    ok !$s->set_limit(5), '같은 값으로는 올리지 않음';
    ok !$s->set_limit(3), '낮추지 않음';
    ok !$s->set_limit('7a'), '정수가 아니면 거절';
    ok !$s->set_limit(0), '0은 거절';
    ok !exists $h{limit}, '거절하면 데이터에 남기지 않음';
    ok $s->set_limit(8), '더 크면 올림';
    is $s->limit, 8, '올린 상한';
    is $h{limit}, 8, '상한이 데이터에 남음';
    ok $s->has_room, '상한을 올리면 여유 생김';
    $s->reset_limit;
    ok !exists $h{limit}, '되돌리면 데이터에서 지움';
    is $s->limit, 5, '되돌리면 기본 상한';
    is(slots({}, default_limit => 2)->limit, 2, 'default_limit을 바꿀 수 있음');
}

# ---- now 기본값 ----
{
    my %h;
    my $s = Harness::DevFlow::AgentSlots->new(data => \%h);
    $s->reserve;
    ok abs($h{pending}[0] - time) <= 2, 'now가 없으면 지금 시각';
}

# ---- 깨진 데이터 ----
{
    my %h = (running => 'x', pending => { a => 1 }, limit => 'abc');
    my $s = slots(\%h);
    is $s->active, 0, '형식이 깨진 칸은 빈 값으로 다룸';
    is $s->limit, 5, '깨진 상한은 기본값';
    $s->reserve;
    $s->started('a');
    is $s->active, 1, '깨진 칸도 고쳐 쓰고 셈';
    is ref $h{running}, 'HASH', 'running은 해시로 고침';
    is ref $h{pending}, 'ARRAY', 'pending은 목록으로 고침';
    %h = (pending => ['x', undef, $T], running => { a => 'y', b => undef, c => $T });
    is slots(\%h)->active, 2, '숫자가 아닌 시각은 버림';
    is(Harness::DevFlow::AgentSlots->new->active, 0, 'data가 없어도 동작');
}

done_testing;
