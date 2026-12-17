package Harness::EgoLite::Command;
# Bash 명령이 ego lite를 설치하는지(install), 쓰는지(use), 둘 다 아닌지(undef) 판정합니다.
#
# - 명령을 조각(&&, ||, ;, |, &, 줄바꿈, 괄호)으로 나눕니다. heredoc 본문 줄은 조각으로 보지 않습니다.
#   조각마다 표준 입력 리다이렉션(<) 대상과, |로 이어졌으면 앞 조각의 낱말을 함께 기록합니다.
#   조각 하나라도 install이면 install, 아니면 하나라도 use면 use입니다.
# - 조각 앞의 환경 변수(FOO=bar)와 감싸는 명령(env, command, exec, sudo, nohup, time)은 떼고 봅니다.
#   command -v/-V, which, type, whereis는 확인 명령이라 설치도 사용도 아닙니다.
# - 설치 스크립트: install.sh로 끝나고 경로에 ego-lite나 ego-browser가 들어간 파일.
# - install:
#   하네스 설치 명령(ego-lite-install로 끝나는 경로),
#   설치 스크립트를 경로로 직접 실행, source/.로 읽기, sh/bash/zsh의 스크립트 인자로 넘기기,
#   스크립트 인자 없이(또는 -s로) 띄운 sh/bash/zsh에 <나 cat/curl/wget | 로 설치 스크립트를 넘기기,
#   npx skills add citrolabs/ego-lite,
#   인자에 cdn.ego.app이 들어간 curl/wget, citrolabs/ego-lite와 install.sh가 함께 들어간 curl/wget,
#   인자에 "ego lite.app"이 들어간 cp/mv/ditto/rsync,
#   ego-browser upgrade(뒤에 --help, -h, --version만 있으면 use).
# - use: 명령 이름이 ego-browser(경로가 붙어도 됨)이고 하위 명령이 upgrade가 아닌 것.
# - sh -c '...'는 안쪽 명령을 같은 기준으로 판정합니다.
use strict;
use warnings;
use utf8;
use Harness::ProjectsWorkspace::ShellLexer;

# 뒤에 오는 명령을 감싸기만 하는 명령과 셸 키워드입니다. 떼고 나머지를 판정합니다.
my %WRAPPER = map { $_ => 1 } (qw(env command exec sudo nohup time ! if then elif else do while until), '{');
# 조각을 나누는 연산자입니다. 나머지 연산자(>, <, << 등)는 리다이렉션이라 뒤 낱말 하나를 건너뜁니다.
my %SEPARATOR = map { $_ => 1 } (';', '&', '&&', '||', '|', '(', ')');
my %SHELL = map { $_ => 1 } qw(sh bash zsh);
# 명령이 있는지 확인만 하는 명령입니다.
my %LOOKUP = map { $_ => 1 } qw(which type whereis);
# |로 셸에 넘기면 파일 내용을 셸이 실행하게 되는 명령입니다.
my %FEEDER = map { $_ => 1 } qw(cat curl wget);
# 앱 번들을 복사하거나 옮기는 명령입니다.
my %COPIER = map { $_ => 1 } qw(cp mv ditto rsync);
# ego-browser upgrade 뒤에 이것만 있으면 설치가 아니라 도움말/버전 보기입니다.
my %UPGRADE_INFO = map { $_ => 1 } qw(--help -h --version);

sub new { bless { lexer => Harness::ProjectsWorkspace::ShellLexer->new }, shift }

sub kind {
    my ($self, $cmd) = @_;
    return undef unless defined $cmd && $cmd =~ /\S/;
    my @kinds = map { $self->_segment_kind($_) } $self->_segments($cmd);
    for my $k (qw(install use)) {
        return $k if grep { defined && $_ eq $k } @kinds;
    }
    return undef;
}

# 명령 문자열 -> 조각 목록.
# 조각은 { words => [낱말], stdin => < 대상(없으면 undef), piped_from => |로 이어진 앞 조각의 낱말(없으면 undef) }입니다.
# 리다이렉션과 그 대상 낱말은 words에서 뺍니다.
sub _segments {
    my ($self, $cmd) = @_;
    my (@segs, $skip);
    my $cur = { words => [] };
    my $close = sub {
        my ($op) = @_;
        my $prev = @{ $cur->{words} } ? $cur : undef;
        push @segs, $prev if $prev;
        $cur = { words => [] };
        $cur->{piped_from} = $prev->{words} if $prev && $op eq '|';
    };
    for my $t ($self->{lexer}->tokens($cmd)) {
        if (ref $t) {
            if ($SEPARATOR{ $t->{op} }) { $close->($t->{op}); $skip = 0 }
            else                        { $skip = $t->{op} eq '<' ? 'stdin' : 'other' }
            next;
        }
        if ($skip) { $cur->{stdin} = $t if $skip eq 'stdin'; $skip = 0; next }
        push @{ $cur->{words} }, $t;
    }
    $close->(';');
    return @segs;
}

# 앞의 환경 변수와 감싸는 명령을 떼고 남은 낱말을 돌려줍니다. 확인 명령(command -v/-V)이면 빈 목록입니다.
sub _strip_prefix {
    my ($self, @w) = @_;
    while (@w) {
        if ($w[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @w; next }
        return () if $w[0] eq 'command' && @w > 1 && $w[1] =~ /^-[A-Za-z]*[vV]/;
        if ($WRAPPER{ $w[0] }) { shift @w; shift @w while @w && $w[0] =~ /^-/; next }
        last;
    }
    return @w;
}

# install.sh로 끝나고 경로에 ego-lite나 ego-browser가 들어간 설치 스크립트인지 봅니다.
sub _is_install_script {
    my ($path) = @_;
    return defined $path && $path =~ m{(?:^|/)install\.sh$} && $path =~ /ego-(?:lite|browser)/;
}

# 표준 입력으로 설치 스크립트가 들어오는지 봅니다(< 대상, 또는 |로 이어진 앞의 cat/curl/wget 인자).
sub _stdin_is_install_script {
    my ($self, $seg) = @_;
    return 1 if _is_install_script($seg->{stdin});
    return 0 unless $seg->{piped_from};
    my ($name, @args) = $self->_strip_prefix(@{ $seg->{piped_from} });
    return 0 unless defined $name;
    (my $base = $name) =~ s{.*/}{};
    return $FEEDER{$base} && grep { _is_install_script($_) } @args;
}

sub _segment_kind {
    my ($self, $seg) = @_;
    my ($name, @args) = $self->_strip_prefix(@{ $seg->{words} });
    return undef unless defined $name;
    (my $base = $name) =~ s{.*/}{};
    my @plain = grep { !/^-/ } @args;

    return undef if $LOOKUP{$base};
    return 'install' if $base eq 'ego-lite-install';
    return 'install' if $name =~ m{/} && _is_install_script($name);
    if ($base eq 'ego-browser') {
        return 'use' unless @plain && $plain[0] eq 'upgrade';
        my ($at) = grep { $args[$_] eq 'upgrade' } 0 .. $#args;
        my @rest = @args[ $at + 1 .. $#args ];
        return (@rest && !grep { !$UPGRADE_INFO{$_} } @rest) ? 'use' : 'install';
    }
    if ($base eq 'source' || $base eq '.') {
        return _is_install_script($plain[0]) ? 'install' : undef;
    }
    if ($SHELL{$base}) {
        for my $i (0 .. $#args) {
            return $self->kind($args[$i + 1]) if $args[$i] =~ /^-[a-z]*c[a-z]*$/;
        }
        # 스크립트 인자가 없거나 -s가 있으면 표준 입력을 스크립트로 읽습니다.
        my $reads_stdin = !@plain || grep { /^-[A-Za-z]*s[A-Za-z]*$/ } @args;
        return 'install' if $reads_stdin ? $self->_stdin_is_install_script($seg) : _is_install_script($plain[0]);
        return undef;
    }
    if ($base eq 'npx') {
        return 'install'
            if @plain >= 3 && $plain[0] eq 'skills' && $plain[1] eq 'add' && $plain[2] =~ m{citrolabs/ego-lite};
        return undef;
    }
    if ($base eq 'curl' || $base eq 'wget') {
        my $all = join ' ', @args;
        return 'install' if $all =~ /cdn\.ego\.app/;
        return 'install' if $all =~ m{citrolabs/ego-lite} && $all =~ /install\.sh/;
        return undef;
    }
    if ($COPIER{$base}) {
        return (grep { /ego lite\.app/i } @args) ? 'install' : undef;
    }
    return undef;
}

1;
