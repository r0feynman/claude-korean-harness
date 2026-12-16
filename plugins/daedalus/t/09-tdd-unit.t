use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use Harness::DevFlow::TddUnit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

# ---- 테스트 파일 판정: 기본 규칙 ----
{
    my $u = Harness::DevFlow::TddUnit->new(data => {});
    ok $u->is_test_file($_), "테스트 파일: $_"
        for qw(t/a.t src/foo.test.js pkg/foo_test.go tests/test_x.py spec/a_spec.rb
               src/__tests__/a.js app/test/A.java lib/b-test.ts web/c.spec.ts x.t /abs/proj/t/lib/Kit.pm);
    ok !$u->is_test_file($_), "구현 파일: $_"
        for qw(lib/Foo.pm src/latest.js contest/a.pm src/testing.js lib/Test.pm spectrum/a.js);
}

# ---- 테스트 파일 판정: test_pattern ----
{
    my $u = Harness::DevFlow::TddUnit->new(data => {}, test_pattern => qr/^checks\//);
    ok $u->is_test_file('checks/a.pl'), 'test_pattern에 맞으면 테스트 파일';
    ok !$u->is_test_file('t/a.t'), 'test_pattern이 있으면 기본 규칙은 쓰지 않음';
}

# ---- 처음 상태 ----
{
    my %h;
    my $u = Harness::DevFlow::TddUnit->new(data => \%h);
    is $u->stage, 'red', 'stage가 없으면 red로 시작';
    is $h{stage}, 'red', 'data 해시에 바로 적음';
    my %g = (stage => 'green');
    is(Harness::DevFlow::TddUnit->new(data => \%g)->stage, 'green', '저장된 stage를 이어 씀');
}

# ---- red 단계 ----
{
    my %h;
    my $u = Harness::DevFlow::TddUnit->new(data => \%h);
    is_deeply [ $u->can_edit('t/a.t') ], [1], 'red: 테스트 파일은 고칠 수 있음';
    my ($ok, $why) = $u->can_edit('lib/Foo.pm');
    is $ok, 0, 'red: 구현 파일은 막음';
    like $why, qr/red 단계/, 'red: 막는 이유를 알려 줌';
    my ($fin, $fwhy) = $u->can_finish;
    is $fin, 0, 'red: 끝낼 수 없음';
    ok length($fwhy), 'red: 끝낼 수 없는 이유';

    my $msg = $u->record_run(0);
    is $u->stage, 'red', 'red: 테스트가 통과하면 red에 그대로';
    like $msg, qr/이미 통과/, 'red: 실패하는 테스트를 먼저 쓰라고 안내';

    $msg = $u->record_run(1);
    is $u->stage, 'green', 'red: 테스트가 실패하면 green으로';
    is $h{stage}, 'green', 'data 해시도 green';
    like $msg, qr/red를 확인/, 'red 확인 안내';
}

# ---- green 단계 ----
{
    my %h = (stage => 'green');
    my $u = Harness::DevFlow::TddUnit->new(data => \%h);
    is_deeply [ $u->can_edit('lib/Foo.pm') ], [1], 'green: 구현 파일은 고칠 수 있음';
    my ($ok, $why) = $u->can_edit('t/a.t');
    is $ok, 0, 'green: 테스트 파일은 잠금';
    like $why, qr/green 단계/, 'green: 잠그는 이유';

    my $msg = $u->record_run(2);
    is $u->stage, 'green', 'green: 실패하면 green에 머묾';
    ok length($msg), 'green: 실패 안내';

    $h{stale} = 1;
    $msg = $u->record_run(0);
    is $u->stage, 'refactor', 'green: 통과하면 refactor로';
    is $h{stale}, 0, 'green: 통과하면 stale=0';
    ok length($msg), 'green: 통과 안내';
}

# ---- refactor 단계 ----
{
    my %h = (stage => 'refactor', stale => 0);
    my $u = Harness::DevFlow::TddUnit->new(data => \%h);
    is_deeply [ $u->can_edit('lib/Foo.pm') ], [1], 'refactor: 구현 파일 허용';
    is_deeply [ $u->can_edit('t/a.t') ], [1], 'refactor: 테스트 파일 허용';
    is_deeply [ $u->can_finish ], [1], 'refactor: stale이 아니면 끝낼 수 있음';

    $u->edited('lib/Foo.pm');
    is $h{stale}, 1, 'refactor: 고치면 stale=1';
    my ($fin, $why) = $u->can_finish;
    is $fin, 0, 'refactor: stale이면 끝낼 수 없음';
    like $why, qr/테스트/, 'refactor: 테스트를 다시 돌리라는 이유';

    $u->record_run(0);
    is $h{stale}, 0, 'refactor: 통과하면 stale=0';
    is $u->stage, 'refactor', 'refactor: 통과해도 refactor에 머묾';
    $u->record_run(1);
    is $h{stale}, 1, 'refactor: 실패하면 stale=1';
    $u->record_run(0);

    $u->finish;
    is $u->stage, 'done', 'finish 뒤 done';
    is $h{stage}, 'done', 'data 해시도 done';
}

# ---- edited는 refactor 단계에서만 stale을 올림 ----
{
    my %h = (stage => 'green');
    my $u = Harness::DevFlow::TddUnit->new(data => \%h);
    $u->edited('lib/Foo.pm');
    ok !$h{stale}, 'green: edited는 stale을 바꾸지 않음';
}

# ---- done 단계 ----
{
    my %h = (stage => 'done', stale => 0);
    my $u = Harness::DevFlow::TddUnit->new(data => \%h);
    my ($ok, $why) = $u->can_edit('lib/Foo.pm');
    is $ok, 0, 'done: 구현 파일 막음';
    like $why, qr/끝난/, 'done: 막는 이유';
    is(($u->can_edit('t/a.t'))[0], 0, 'done: 테스트 파일 막음');
    my $msg = $u->record_run(1);
    is_deeply \%h, { stage => 'done', stale => 0 }, 'done: record_run은 상태를 바꾸지 않음';
    ok length($msg), 'done: 안내 문장';
}

done_testing;
