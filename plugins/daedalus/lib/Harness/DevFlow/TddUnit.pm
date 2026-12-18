package Harness::DevFlow::TddUnit;
# 작업 단위 하나의 TDD 진행(red → green → refactor → done)을 관리합니다.
#   red:      테스트 파일만 고칠 수 있습니다. 테스트 파일을 한 번 이상 고친 뒤
#             테스트를 돌려 실패하면 green으로 넘어갑니다.
#   green:    구현 파일만 고칠 수 있습니다(테스트는 잠금). 테스트가 통과하면 refactor로 넘어갑니다.
#   refactor: 둘 다 고칠 수 있습니다. 고치면 stale이 되어 테스트를 다시 통과해야 끝낼 수 있습니다.
#   done:     더 고칠 수 없습니다.
# 종료 코드 126, 127(명령을 실행하지 못함)은 실패로 보지 않습니다.
# red 단계에서 출력에 문법 오류나 수집 실패 표시(NOT_RUN_OUTPUT)가 있으면
# 테스트가 실제로 돌지 않은 실패로 보고 red에 머뭅니다. green, refactor 판정은 출력을 보지 않습니다.
# 다만 아직 없는 모듈을 불러오다 난 실패(MISSING_MODULE_OUTPUT)는 새 모듈을 만드는 단위의 정상 red로 인정합니다.
# reset은 끝나지 않은 단위를 red로 되돌립니다.
# 상태는 data 해시(stage, stale, test_edited)에 바로 적습니다. 저장은 호출한 쪽이 맡습니다.
use strict;
use warnings;
use utf8;

use constant TEST_DIR  => qr{(?:^|/)(?:t|test|tests|spec|__tests__)/};
use constant TEST_NAME => qr{
    \.t$ | \.test\. | _test\. | -test\. | \.spec\. | _spec\. | \.cy\. | \.tests\.
    | ^test_            # test_foo.py
    | .Tests?\.         # FooTest.java, FooTests.cs (Test.pm, Tests.cs는 아님)
    | ^conftest\.py$
}x;

# 테스트 명령을 실행하지 못했을 때의 종료 코드입니다.
use constant NOT_RUN_EXIT => { 126 => 1, 127 => 1 };

# 테스트가 실제로 돌지 않은 실패(문법 오류, 수집 실패)를 알리는 출력 문구입니다.
# 일반 실패에서도 나오는 문구(ModuleNotFoundError 등)는 넣지 않습니다.
use constant NOT_RUN_OUTPUT => qr{
    # prove(Perl)
      No\ subtests\ run
    | Dubious,\ test\ returned\ 255\b
    | aborted\ due\ to\ compilation\ errors
    | Compilation\ failed
    | syntax\ error\ at\b
    # pytest(Python)
    | \d+\ errors?\ during\ collection
    | ERROR\ collecting
    | no\ tests\ ran
    | collected\ 0\ items
    # 그 밖의 도구 공통
    | SyntaxError
    | (?i:compilation\ error)
}x;

# 아직 없는 모듈을 불러오다 난 실패를 알리는 문구입니다. 새 모듈을 만드는 단위의 정상 red이므로,
# 이 문구가 있으면 NOT_RUN_OUTPUT과 함께 나와도 red로 인정합니다(수집 실패, 컴파일 실패로 나타나기 때문).
# Claude Code는 stderr도 stdout에 섞어 넘기므로 Perl의 Can't locate 문구도 출력에서 볼 수 있습니다.
use constant MISSING_MODULE_OUTPUT => qr{
      ModuleNotFoundError
    | ImportError
    | No\ module\ named
    | Can't\ locate\ \S+\ in\ \@INC
    | Cannot\ find\ module
}x;

# 사용자에게 보이는 안내 문장입니다.
use constant MSG => {
    red_locked      => q{red 단계입니다. 실패하는 테스트를 먼저 쓰고 실행해 실패를 확인해야 구현 파일을 고칠 수 있습니다.},
    green_locked    => q{green 단계입니다. 테스트 파일은 잠겨 있습니다. 구현 파일만 고쳐 테스트를 통과시키세요.},
    done_locked     => q{이미 끝난 작업 단위입니다. 더 고칠 수 없습니다.},
    red_untested    => q{red 단계입니다. 먼저 실패하는 테스트를 쓰고 실행합니다. 테스트 파일을 고치기 전의 실행 결과는 인정하지 않습니다.},
    not_run         => q{테스트 명령을 실행하지 못했습니다(종료 코드 126, 127). 명령을 확인하고 다시 실행하세요.},
    red_not_run     => q{테스트가 실제로 돌지 않았습니다(문법 오류나 수집 실패). red로 인정하지 않습니다. 테스트 파일을 고쳐 다시 실행하세요.},
    red_pass        => q{테스트가 이미 통과합니다. 실패하는 테스트를 먼저 쓰세요.},
    red_fail        => q{red를 확인했습니다. 이제 구현 파일을 고쳐 테스트를 통과시키세요(green). 테스트 파일은 잠깁니다.},
    green_fail      => q{테스트가 아직 실패합니다. 구현 파일을 고쳐 통과시키세요.},
    green_pass      => q{green을 확인했습니다. 필요하면 정리(refactor)한 뒤 테스트를 다시 통과시키고 끝내세요.},
    refactor_pass   => q{테스트가 통과합니다. 끝낼 수 있습니다.},
    refactor_fail   => q{정리 뒤 테스트가 실패합니다. 고쳐서 다시 통과시키세요.},
    done_run        => q{이미 끝난 작업 단위입니다. 상태를 바꾸지 않습니다.},
    finish_stale    => q{정리 뒤 테스트를 다시 돌려 통과시켜야 끝낼 수 있습니다.},
};

sub new {
    my ($class, %a) = @_;
    my $d = $a{data} // {};
    $d->{stage} //= 'red';
    $d->{stale} //= 0;
    $d->{test_edited} //= 0;
    bless { data => $d, test_pattern => $a{test_pattern} }, $class;
}

sub stage { $_[0]{data}{stage} }

sub is_test_file {
    my ($self, $path) = @_;
    $path //= '';
    return $path =~ $self->{test_pattern} ? 1 : 0 if $self->{test_pattern};
    my ($name) = $path =~ m{([^/]*)$};
    return ($path =~ TEST_DIR || $name =~ TEST_NAME) ? 1 : 0;
}

# 단계마다 고칠 수 있는 파일 종류입니다.
use constant EDITABLE => {
    red      => { test => 1, impl => 0 },
    green    => { test => 0, impl => 1 },
    refactor => { test => 1, impl => 1 },
    done     => { test => 0, impl => 0 },
};

# 돌려주는 값: (1) 또는 (0, 이유)
sub can_edit {
    my ($self, $path) = @_;
    my $stage = $self->stage;
    my $kind  = $self->is_test_file($path) ? 'test' : 'impl';
    return (1) if EDITABLE->{$stage}{$kind};
    return (0, MSG->{"${stage}_locked"});
}

sub edited {
    my ($self, $path) = @_;
    my $stage = $self->stage;
    $self->{data}{stale} = 1 if $stage eq 'refactor';
    $self->{data}{test_edited} = 1 if $stage eq 'red' && $self->is_test_file($path);
    return;
}

# 테스트 실행 결과(종료 코드, 출력)를 받아 단계를 옮기고 안내 문장을 돌려줍니다.
# 종료 코드가 없으면 실패로 봅니다. 126, 127은 실행하지 못한 것으로 보고 단계를 옮기지 않습니다.
# 출력(stdout 문자열, 없으면 undef)은 red 단계의 실패가 실제로 돈 테스트의 실패인지 볼 때만 씁니다.
sub record_run {
    my ($self, $exit, $output) = @_;
    my $d     = $self->{data};
    my $stage = $self->stage;
    $exit //= 1;
    my $pass  = $exit == 0;
    return MSG->{done_run} if $stage eq 'done';
    return MSG->{red_untested} if $stage eq 'red' && !$d->{test_edited};
    if (NOT_RUN_EXIT->{$exit}) {
        $d->{stale} = 1 if $stage eq 'refactor';
        return MSG->{not_run};
    }
    return MSG->{red_not_run}
        if $stage eq 'red' && !$pass && defined $output && $output =~ NOT_RUN_OUTPUT
            && $output !~ MISSING_MODULE_OUTPUT;
    if   ($stage eq 'red'   && !$pass) { $d->{stage} = 'green' }
    elsif ($stage eq 'green' &&  $pass) { $d->{stage} = 'refactor'; $d->{stale} = 0 }
    elsif ($stage eq 'refactor')        { $d->{stale} = $pass ? 0 : 1 }
    return MSG->{ $stage . ($pass ? '_pass' : '_fail') };
}

# 돌려주는 값: (1) 또는 (0, 이유)
sub can_finish {
    my ($self) = @_;
    my $stage = $self->stage;
    return (0, "$stage 단계입니다. green을 거쳐 refactor 단계에 와야 끝낼 수 있습니다.")
        unless $stage eq 'refactor';
    return (0, MSG->{finish_stale}) if $self->{data}{stale};
    return (1);
}

sub finish { $_[0]{data}{stage} = 'done'; return }

# 단계를 red로 되돌리고 test_edited, stale을 0으로 돌립니다. 끝난(done) 단위는 그대로 두고 거짓을 돌려줍니다.
sub reset {
    my ($self) = @_;
    my $d = $self->{data};
    return 0 if $d->{stage} eq 'done';
    @$d{qw(stage test_edited stale)} = ('red', 0, 0);
    return 1;
}

1;
