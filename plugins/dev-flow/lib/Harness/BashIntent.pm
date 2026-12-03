package Harness::BashIntent;
# Bash 명령이 읽기만 하는지 판단합니다. 확실히 읽기 전용인 명령만 1을 돌려주고,
# 조금이라도 애매하면 0(바꿀 수 있음)을 돌려줍니다.
use strict;
use warnings;

my %READ_ONLY = map { $_ => 1 } qw(
    : ls cat head tail grep egrep fgrep rg find wc pwd echo printf which type file stat du df date
    jq sort uniq cut tr diff cmp basename dirname realpath readlink true false test [ less more
    tree whoami id uname env printenv shasum md5 column nl od xxd hexdump
);
my %GIT_READ = map { $_ => 1 } qw(status log diff show rev-parse ls-files blame describe shortlog reflog);

sub new { bless {}, shift }

sub is_read_only {
    my ($self, $cmd) = @_;
    return 1 unless defined $cmd && $cmd =~ /\S/;
    my $plain = _strip_quotes($cmd);
    # 파일로 내보내는 리다이렉션이 있으면 바꾸는 명령으로 봅니다 (/dev/null과 2>&1은 예외).
    (my $r = $plain) =~ s{\d?>&\d|\d?>>?\s*/dev/null}{}g;
    return 0 if $r =~ />/;
    for my $seg (split /\|\||&&|[;|\n]/, $plain) {
        return 0 unless _segment_read_only($seg);
    }
    return 1;
}

sub _segment_read_only {
    my ($seg) = @_;
    my @w = grep { length } split /\s+/, $seg;
    shift @w while @w && $w[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/;    # VAR=값 접두어
    return 1 unless @w;
    my $cmd = $w[0];
    $cmd =~ s{.*/}{};
    return 1 if $cmd eq 'cd';
    if ($cmd eq 'git') {
        my ($sub) = grep { !/^-/ } @w[1 .. $#w];
        return 0 unless defined $sub;
        return 1 if $GIT_READ{$sub};
        return 1 if $sub eq 'branch' && !grep { /^-[dDmMcC]$|^--(delete|move|copy)/ || !/^-/ } @w[2 .. $#w];
        return 1 if $sub eq 'remote' && !grep { /^(add|remove|rm|rename|set-url)$/ } @w;
        return 0;
    }
    if ($cmd eq 'gh') {
        return 1 if @w >= 3 && $w[1] =~ /^(pr|issue|repo|run|release)$/ && $w[2] =~ /^(view|list|status|diff|checks)$/;
        return 1 if ($w[1] // '') eq 'auth' && ($w[2] // '') eq 'status';
        return 0;
    }
    if ($cmd eq 'sed') { return (grep { /^-i/ || /^--in-place/ } @w) ? 0 : 1 }
    if ($cmd eq 'find') { return (grep { /^-(delete|exec|execdir|ok|fprint)/ } @w) ? 0 : 1 }
    return $READ_ONLY{$cmd} ? 1 : 0;
}

sub _strip_quotes {
    my ($s) = @_;
    $s =~ s/'[^']*'/''/g;
    $s =~ s/"(?:\\.|[^"\\])*"/""/g;
    return $s;
}

1;
