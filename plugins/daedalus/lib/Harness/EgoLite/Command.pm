package Harness::EgoLite::Command;
# Bash 명령이 ego lite를 설치하는지(install), 쓰는지(use), 둘 다 아닌지(undef) 판정합니다.
#
# - 명령을 조각(&&, ||, ;, |, &, 줄바꿈, 괄호)으로 나눕니다. heredoc 본문 줄은 조각으로 보지 않습니다.
#   조각 하나라도 install이면 install, 아니면 하나라도 use면 use입니다.
# - 조각 앞의 환경 변수(FOO=bar)와 감싸는 명령(env, command, exec, sudo, nohup, time)은 떼고 봅니다.
# - install:
#   하네스 설치 명령(ego-lite-install로 끝나는 경로),
#   sh/bash/zsh로 실행하는 원래 설치 스크립트(skills/ego-browser/scripts/install.sh,
#   또는 경로에 ego-lite나 ego-browser가 들어간 install.sh),
#   npx skills add citrolabs/ego-lite,
#   인자에 cdn.ego.app이나 citrolabs/ego-lite와 install.sh가 함께 들어간 curl/wget,
#   ego-browser upgrade.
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

sub new { bless { lexer => Harness::ProjectsWorkspace::ShellLexer->new }, shift }

sub kind {
    my ($self, $cmd) = @_;
    return undef unless defined $cmd && $cmd =~ /\S/;
    my @kinds = map { $self->_segment_kind(@$_) } $self->_segments($cmd);
    for my $k (qw(install use)) {
        return $k if grep { defined && $_ eq $k } @kinds;
    }
    return undef;
}

# 명령 문자열 -> 조각 목록(각 조각은 낱말 배열). 리다이렉션과 그 대상 낱말은 뺍니다.
sub _segments {
    my ($self, $cmd) = @_;
    my (@segs, @cur, $skip);
    for my $t ($self->{lexer}->tokens($cmd)) {
        if (ref $t) {
            if ($SEPARATOR{ $t->{op} }) { push @segs, [@cur] if @cur; @cur = (); $skip = 0 }
            else                        { $skip = 1 }
            next;
        }
        if ($skip) { $skip = 0; next }
        push @cur, $t;
    }
    push @segs, [@cur] if @cur;
    return @segs;
}

sub _segment_kind {
    my ($self, @w) = @_;
    while (@w) {
        if ($w[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @w; next }
        if ($WRAPPER{ $w[0] }) { shift @w; shift @w while @w && $w[0] =~ /^-/; next }
        last;
    }
    return undef unless @w;
    my ($name, @args) = @w;
    (my $base = $name) =~ s{.*/}{};
    my @plain = grep { !/^-/ } @args;

    return 'install' if $base eq 'ego-lite-install';
    if ($base eq 'ego-browser') {
        return (@plain && $plain[0] eq 'upgrade') ? 'install' : 'use';
    }
    if ($SHELL{$base}) {
        for my $i (0 .. $#args) {
            return $self->kind($args[$i + 1]) if $args[$i] =~ /^-[a-z]*c[a-z]*$/;
        }
        my $script = $plain[0] // '';
        return 'install' if $script =~ m{(?:^|/)skills/ego-browser/scripts/install\.sh$};
        return 'install' if $script =~ m{(?:^|/)install\.sh$} && $script =~ /ego-(?:lite|browser)/;
        return undef;
    }
    if ($base eq 'npx') {
        return 'install'
            if @plain >= 3 && $plain[0] eq 'skills' && $plain[1] eq 'add' && $plain[2] =~ m{citrolabs/ego-lite};
        return undef;
    }
    if ($base eq 'curl' || $base eq 'wget') {
        my $all = join ' ', @args;
        return 'install' if $all =~ m{cdn\.ego\.app|citrolabs/ego-lite} && $all =~ /install\.sh/;
        return undef;
    }
    return undef;
}

1;
