package Harness::EgoLite::Env;
# 이 컴퓨터에 ego lite가 설치되어 있는지 살펴봅니다.
# 운영체제, 홈 폴더, PATH, 앱 폴더를 바꿔 끼울 수 있어서 테스트에서 가짜 환경을 쓸 수 있습니다.
#
# status가 돌려주는 값:
# - unsupported: macOS(darwin)가 아니라 자동 설치를 지원하지 않습니다.
# - ready: 실행 가능한 ego-browser CLI가 있습니다.
# - onboarding: 앱(ego lite.app)은 있지만 CLI가 아직 없습니다. 앱에서 첫 설정을 마쳐야 합니다.
# - missing: CLI도 앱도 없습니다.
use strict;
use warnings;
use utf8;

my $CLI = 'ego-browser';
my $APP = 'ego lite.app';

sub new {
    my ($class, %a) = @_;
    my $home = $a{home} // $ENV{HOME} // '';
    return bless {
        os       => $a{os} // $^O,
        home     => $home,
        path     => $a{path} // $ENV{PATH} // '',
        app_dirs => $a{app_dirs} // ['/Applications', "$home/Applications"],
    }, $class;
}

# PATH 폴더를 앞에서부터 보고, 없으면 ~/.local/bin을 봅니다. 빈 항목은 건너뜁니다.
# 같은 이름의 폴더나 실행 권한이 없는 파일은 CLI로 보지 않습니다.
sub cli_path {
    my ($self) = @_;
    my @dirs = grep { $_ ne '' } split /:/, $self->{path};
    for my $dir (@dirs, "$self->{home}/.local/bin") {
        my $file = "$dir/$CLI";
        return $file if -f $file && -x _;
    }
    return undef;
}

# 앱 폴더를 앞에서부터 보고 처음 찾은 `ego lite.app` 폴더를 돌려줍니다.
sub app_path {
    my ($self) = @_;
    for my $dir (@{ $self->{app_dirs} }) {
        my $app = "$dir/$APP";
        return $app if -d $app;
    }
    return undef;
}

sub status {
    my ($self) = @_;
    return 'unsupported' if $self->{os} ne 'darwin';
    return 'ready'       if defined $self->cli_path;
    return 'onboarding'  if defined $self->app_path;
    return 'missing';
}

1;
