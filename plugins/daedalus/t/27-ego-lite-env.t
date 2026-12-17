use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Harness::EgoLite::Env;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

# 가짜 실행 파일을 만듭니다. $mode를 주지 않으면 실행 가능하게 만듭니다.
sub stub {
    my ($dir, $mode) = @_;
    make_path($dir);
    my $file = "$dir/ego-browser";
    open my $fh, '>', $file or die "$file: $!";
    print $fh "#!/bin/sh\n";
    close $fh;
    chmod $mode // 0755, $file;
    return $file;
}

# 가짜 앱 폴더 `ego lite.app`을 만듭니다.
sub app {
    my ($dir) = @_;
    make_path("$dir/ego lite.app");
    return "$dir/ego lite.app";
}

# 매 경우마다 새 임시 폴더에 home, PATH 폴더 둘, 앱 폴더 둘을 둡니다.
sub fixture {
    my $root = tempdir(CLEANUP => 1);
    my %f = (
        home  => "$root/home",
        bin1  => "$root/bin1",
        bin2  => "$root/bin2",
        apps1 => "$root/apps1",
        apps2 => "$root/apps2",
    );
    make_path($f{$_}) for keys %f;
    return \%f;
}

sub env_for {
    my ($f, %over) = @_;
    return Harness::EgoLite::Env->new(
        os       => 'darwin',
        home     => $f->{home},
        path     => "$f->{bin1}::$f->{bin2}",
        app_dirs => [$f->{apps1}, $f->{apps2}],
        %over,
    );
}

# ---- darwin이 아니면 CLI가 있어도 unsupported ----
{
    my $f = fixture();
    stub($f->{bin1});
    app($f->{apps1});
    my $e = env_for($f, os => 'linux');
    is $e->status, 'unsupported', 'linux면 unsupported';
}

# ---- PATH에 CLI가 있으면 ready ----
{
    my $f = fixture();
    my $cli = stub($f->{bin2});
    my $e = env_for($f);
    is $e->cli_path, $cli, 'PATH의 두 번째 폴더(빈 항목 건너뜀)에서 CLI를 찾음';
    is $e->status, 'ready', 'PATH에 CLI가 있으면 ready';
}

# ---- PATH 앞쪽 폴더가 먼저 ----
{
    my $f = fixture();
    my $first = stub($f->{bin1});
    stub($f->{bin2});
    stub("$f->{home}/.local/bin");
    is env_for($f)->cli_path, $first, 'PATH 순서대로 첫 번째 CLI를 고름';
}

# ---- ~/.local/bin에만 CLI가 있어도 ready ----
{
    my $f = fixture();
    my $cli = stub("$f->{home}/.local/bin");
    my $e = env_for($f);
    is $e->cli_path, $cli, '~/.local/bin의 CLI를 찾음';
    is $e->status, 'ready', '~/.local/bin에 CLI가 있으면 ready';
}

# ---- 실행할 수 없는 파일과 같은 이름의 폴더는 CLI가 아님 ----
{
    my $f = fixture();
    stub($f->{bin1}, 0644);
    make_path("$f->{bin2}/ego-browser");
    my $e = env_for($f);
    is $e->cli_path, undef, '실행 권한 없는 파일과 폴더는 무시';
    is $e->status, 'missing', 'CLI도 앱도 없으면 missing';
}

# ---- 앱만 있으면 onboarding ----
{
    my $f = fixture();
    my $app = app($f->{apps1});
    my $e = env_for($f);
    is $e->app_path, $app, '첫 번째 앱 폴더에서 앱을 찾음';
    is $e->status, 'onboarding', '앱만 있으면 onboarding';
}

# ---- 두 번째 앱 폴더에 있는 앱 ----
{
    my $f = fixture();
    my $app = app($f->{apps2});
    my $e = env_for($f);
    is $e->app_path, $app, '두 번째 앱 폴더에서 앱을 찾음';
    is $e->status, 'onboarding', '두 번째 앱 폴더의 앱도 onboarding';
}

# ---- 아무것도 없으면 missing ----
{
    my $f = fixture();
    my $e = env_for($f);
    is $e->cli_path, undef, 'CLI 없음';
    is $e->app_path, undef, '앱 없음';
    is $e->status, 'missing', '아무것도 없으면 missing';
}

# ---- CLI와 앱이 모두 있으면 ready ----
{
    my $f = fixture();
    stub($f->{bin1});
    app($f->{apps1});
    is env_for($f)->status, 'ready', 'CLI가 있으면 앱이 있어도 ready';
}

# ---- 기본값 ----
{
    my $f = fixture();
    local $ENV{HOME} = $f->{home};
    local $ENV{PATH} = $f->{bin1};
    my $cli = stub($f->{bin1});
    my $e = Harness::EgoLite::Env->new;
    is $e->{os}, $^O, 'os 기본값은 $^O';
    is $e->{home}, $f->{home}, 'home 기본값은 $ENV{HOME}';
    is $e->{path}, $f->{bin1}, 'path 기본값은 $ENV{PATH}';
    is_deeply $e->{app_dirs}, ['/Applications', "$f->{home}/Applications"], 'app_dirs 기본값';
    is $e->cli_path, $cli, '기본 PATH에서 CLI를 찾음';
}

done_testing;
