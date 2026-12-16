package Harness::ProjectsWorkspace::ShellLexer;
# Bash 명령 문자열을 낱말과 연산자 토큰으로 나눕니다.
# 기존 project-guard.pl의 strip_heredocs, tokenize를 규칙 그대로 옮겼습니다.
# 토큰은 낱말이면 문자열, 연산자(; & && || | ( ) > >> < << 등)면 { op => '...' } 해시입니다.
# 줄바꿈은 { op => ';' }로 바꿉니다.
use strict;
use warnings;
use utf8;

sub new { bless {}, shift }

# 명령 문자열 -> 토큰 목록 (heredoc 본문은 먼저 지웁니다)
sub tokens {
    my ($self, $s) = @_;
    return $self->tokenize($self->strip_heredocs($s));
}

# heredoc 본문을 지웁니다. 본문 안의 "> 파일" 같은 글자를 리다이렉션으로 오해하지 않게 하려는 것입니다.
sub strip_heredocs {
    my ($self, $s) = @_;
    my $out = '';
    while ($s =~ /<<-?[ \t]*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1/) {
        my ($delim, $pre, $rest) = ($2, $` . $&, $');
        my $nl = index($rest, "\n");
        if ($nl < 0) { return $out . $pre . $rest }
        $out .= $pre . substr($rest, 0, $nl + 1);
        my $body = substr($rest, $nl + 1);
        $s = ($body =~ /^[ \t]*\Q$delim\E[ \t]*(?:\n|$)/m) ? $' : '';
    }
    return $out . $s;
}

sub tokenize {
    my ($self, $s) = @_;
    my (@t, $cur);
    my ($i, $n) = (0, length $s);
    my $flush = sub { push @t, $cur if defined $cur; undef $cur };
    while ($i < $n) {
        my $c = substr($s, $i, 1);
        if ($c eq "'") {
            my $j = index($s, "'", $i + 1); $j = $n if $j < 0;
            $cur = ($cur // '') . substr($s, $i + 1, $j - $i - 1); $i = $j + 1; next;
        }
        if ($c eq '"') {
            my ($j, $buf) = ($i + 1, '');
            while ($j < $n && substr($s, $j, 1) ne '"') {
                if (substr($s, $j, 1) eq '\\' && $j + 1 < $n) { $buf .= substr($s, $j + 1, 1); $j += 2; next }
                $buf .= substr($s, $j, 1); $j++;
            }
            $cur = ($cur // '') . $buf; $i = $j + 1; next;
        }
        if ($c eq '\\') {
            my $nx = substr($s, $i + 1, 1);
            $cur = ($cur // '') . $nx unless $nx eq "\n";
            $i += 2; next;
        }
        if ($c eq "\n") { $flush->(); push @t, { op => ';' }; $i++; next }
        if ($c =~ /\s/) { $flush->(); $i++; next }
        if ($c eq '#' && !defined $cur) { my $j = index($s, "\n", $i); $i = $j < 0 ? $n : $j; next }
        if ($c =~ /[;&|()<>]/) {
            $flush->();
            my $op = $c;
            my $nx = substr($s, $i + 1, 1);
            if (($c eq '>' && $nx =~ /[>|&]/) || ($c eq '&' && $nx =~ /[&>]/)
                || ($c eq '|' && $nx eq '|') || ($c eq '<' && $nx eq '<')) { $op .= $nx; $i++ }
            if (($op eq '&>' && substr($s, $i + 1, 1) eq '>') || ($op eq '<<' && substr($s, $i + 1, 1) =~ /[<-]/)) {
                $op .= substr($s, $i + 1, 1); $i++;
            }
            push @t, { op => $op }; $i++; next;
        }
        $cur = ($cur // '') . $c; $i++;
    }
    $flush->();
    return @t;
}

1;
