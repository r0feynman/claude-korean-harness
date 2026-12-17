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
               src/__tests__/a.js app/test/A.java lib/b-test.ts web/c.spec.ts x.t /abs/proj/t/lib/Kit.pm
               test_foo.py src/test_foo.py FooTest.java FooTests.cs src/FooTest.php
               login.cy.ts src/foo.tests.ts conftest.py src/conftest.py);
    ok !$u->is_test_file($_), "구현 파일: $_"
        for qw(lib/Foo.pm src/latest.js contest/a.pm src/testing.js lib/Test.pm spectrum/a.js
               Test.pm Tests.cs src/Tests.cs src/Testing.java src/TestFoo.java src/latest_x.py
               src/mytest_foo.py src/fancy.js src/conftest.py.bak);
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
    is $h{test_edited}, 0, 'test_edited가 없으면 0으로 채움';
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

    # 테스트 파일을 고치기 전의 실패는 red로 인정하지 않음
    my $msg = $u->record_run(1);
    is $u->stage, 'red', 'red: 테스트를 고치기 전 실패는 red에 머묾';
    like $msg, qr/먼저 실패하는 테스트를 쓰고 실행/, 'red: 테스트를 먼저 쓰라고 안내';
    $msg = $u->record_run(0);
    is $u->stage, 'red', 'red: 테스트를 고치기 전 통과도 red에 머묾';
    like $msg, qr/먼저 실패하는 테스트를 쓰고 실행/, 'red: 고치기 전 통과도 같은 안내';

    # 구현 파일로 불린 edited는 인정하지 않음
    $u->edited('lib/Foo.pm');
    ok !$h{test_edited}, 'red: 구현 파일 edited는 test_edited를 올리지 않음';

    $u->edited('t/a.t');
    is $h{test_edited}, 1, 'red: 테스트 파일을 고치면 test_edited=1';

    $msg = $u->record_run(0);
    is $u->stage, 'red', 'red: 테스트가 통과하면 red에 그대로';
    like $msg, qr/이미 통과/, 'red: 실패하는 테스트를 먼저 쓰라고 안내';

    for my $code (126, 127) {
        $msg = $u->record_run($code);
        is $u->stage, 'red', "red: 종료 코드 ${code}는 실패로 인정하지 않음";
        like $msg, qr/테스트 명령을 실행하지 못했습니다/, "red: 종료 코드 ${code} 안내";
    }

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

    for my $code (126, 127) {
        $msg = $u->record_run($code);
        is $u->stage, 'green', "green: 종료 코드 ${code}면 green에 머묾";
        like $msg, qr/테스트 명령을 실행하지 못했습니다/, "green: 종료 코드 ${code} 안내";
    }

    $u->edited('t/a.t');
    ok !$h{test_edited}, 'green: edited는 test_edited를 바꾸지 않음';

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
    for my $code (126, 127) {
        my $m = $u->record_run($code);
        is $h{stale}, 1, "refactor: 종료 코드 ${code}면 stale=1";
        like $m, qr/테스트 명령을 실행하지 못했습니다/, "refactor: 종료 코드 ${code} 안내";
        $u->record_run(0);
    }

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
    is_deeply \%h, { stage => 'done', stale => 0, test_edited => 0 }, 'done: record_run은 상태를 바꾸지 않음';
    ok length($msg), 'done: 안내 문장';
}

done_testing;
