package Harness::BashIntent;
# Bash 명령이 읽기만 하는지 판단합니다. 확실히 읽기 전용인 명령만 1을 돌려주고,
# 조금이라도 애매하면 0(바꿀 수 있음)을 돌려줍니다.
#
# 셸 문법도 일부 이해합니다.
# - for, while, if 같은 제어 구문은 키워드를 떼고 안쪽 명령만 판단합니다.
# - $(...)와 `...` 안의 명령도 같은 기준으로 판단합니다. 겹친 $(...)는 판단하지 않고 0으로 봅니다.
# - awk는 프로그램 안에 파일 출력(>), 파이프(|), system()이 없을 때만 읽기 전용으로 봅니다.
use strict;
use warnings;

my %READ_ONLY = map { $_ => 1 } qw(
    : ls cat head tail grep egrep fgrep rg find wc pwd echo printf which type file stat du df date
    jq read sort uniq cut tr diff cmp basename dirname realpath readlink true false test [ [[ less more
    tree whoami id uname env printenv shasum md5 column nl od xxd hexdump
);
my %GIT_READ = map { $_ => 1 } qw(status log diff show rev-parse ls-files blame describe shortlog reflog);
# 뒤에 오는 명령을 감싸기만 하는 셸 키워드입니다. 떼고 나머지를 판단합니다.
my %PREFIX_KEYWORD = map { $_ => 1 } (qw(do then else elif if while until ! time), "{");
# 구문을 닫기만 하는 셸 키워드입니다. 뒤에 붙는 입력 리다이렉션(done < a.txt)도 읽기입니다.
my %CLOSE_KEYWORD = map { $_ => 1 } (qw(done fi esac), "}", ")");

sub new { bless {}, shift }

sub is_read_only {
    my ($self, $cmd) = @_;
    return 1 unless defined $cmd && $cmd =~ /\S/;
    # 작은따옴표 안은 셸이 해석하지 않으므로 치환 검사에서 뺍니다.
    (my $unquoted = $cmd) =~ s/'[^']*'/''/g;
    my ($rest, @inner) = _substitutions($unquoted);
    for my $inner (@inner) {
        return 0 unless defined $inner && $self->is_read_only($inner);
    }
    # 치환 자리는 빈 문자열로 바꾼 뒤 나머지를 판단합니다 (예: head=$(git rev-parse HEAD)).
    my $plain = _strip_quotes($rest);
    # 파일로 내보내는 리다이렉션이 있으면 바꾸는 명령으로 봅니다 (/dev/null과 2>&1은 예외).
    (my $r = $plain) =~ s{\d?>&\d|\d?>>?\s*/dev/null}{}g;
    return 0 if $r =~ />/;
    for my $seg (split /\|\||&&|[;|\n]/, $plain) {
        return 0 unless _segment_read_only($seg, $cmd);
    }
    return 1;
}

# $(...)와 `...` 안의 명령을 꺼내고, 그 자리를 ""로 바꾼 문자열과 함께 돌려줍니다.
# 겹쳐 있어 꺼낼 수 없으면 undef를 넣어 판단을 거부합니다.
sub _substitutions {
    my ($s) = @_;
    my @inner;
    push @inner, $1 while $s =~ s/\$\(([^()]*)\)/""/;
    push @inner, $1 while $s =~ s/`([^`]*)`/""/;
    push @inner, undef if $s =~ /\$\(|`/;
    return ($s, @inner);
}

sub _segment_read_only {
    my ($seg, $raw) = @_;
    my @w = grep { length } split /\s+/, $seg;
    while (@w) {
        if ($w[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @w; next }   # VAR=값 접두어
        if ($PREFIX_KEYWORD{ $w[0] })           { shift @w; next }
        if ($w[0] =~ s/^\(+//) { shift @w unless length $w[0]; next }  # (cd x && ls) 같은 묶음
        last;
    }
    return 1 unless @w;
    return 1 if $CLOSE_KEYWORD{ $w[0] };
    my $cmd = $w[0];
    $cmd =~ s/\)+$//;
    $cmd =~ s{.*/}{};
    return 1 if $cmd eq 'cd';
    # for 변수 in 목록: 반복 변수에 값을 넣을 뿐입니다. 목록 안의 치환은 is_read_only가 이미 검사했습니다.
    return 1 if $cmd eq 'for' && @w >= 2 && $w[1] =~ /^[A-Za-z_][A-Za-z0-9_]*$/;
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
    if ($cmd =~ /^[gnm]?awk$/) {
        return 0 if grep { /^-i/ || /^--inplace/ } @w;
        # 따옴표로 감싼 awk 프로그램은 $seg에서 지워졌으므로 원래 명령에서 확인합니다.
        my @programs = $raw =~ /'([^']*)'|"((?:\\.|[^"\\])*)"/g;
        return 0 if grep { defined && /[>|]|\bsystem\s*\(/ } @programs;
        return 1;
    }
    return $READ_ONLY{$cmd} ? 1 : 0;
}

sub _strip_quotes {
    my ($s) = @_;
    $s =~ s/'[^']*'/''/g;
    $s =~ s/"(?:\\.|[^"\\])*"/""/g;
    return $s;
}

1;
