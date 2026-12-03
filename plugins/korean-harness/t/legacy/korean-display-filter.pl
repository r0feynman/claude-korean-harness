#!/usr/bin/perl
# Claude Code MessageDisplay 훅: 답변이 화면에 표시되기 전에 완전한 영어 문장을 가립니다.
#
# 동작
#   - 답변이 스트리밍될 때 새로 완성된 줄(delta)을 받아, 영어 문장만 〔영어 문장 가림〕으로 바꿔 표시합니다.
#   - 표시만 바뀌고, 저장된 답변과 Claude가 보는 내용은 그대로입니다.
#   - 코드 블록, `인라인 코드`, URL, 링크 주소는 검사하지 않습니다. 영어 단어(Claude, API 등)는 그대로 둡니다.
#   - 가린 문장이 있으면 state/korean-display-<세션>.hidden 표시를 남깁니다.
#     korean-reply-check.pl(Stop 훅)이 이 표시를 보고 답변 전체를 한국어로 다시 쓰게 합니다.
#
# 끄기: 환경 변수 CLAUDE_KOREAN_HOOK_OFF=1
# 오류가 나면 아무것도 바꾸지 않고 원문을 그대로 표시합니다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use File::Path qw(make_path);

exit 0 if $ENV{CLAUDE_KOREAN_HOOK_OFF};

my $PLACEHOLDER = '〔영어 문장 가림〕';
my $STATE_DIR   = "$ENV{HOME}/.claude/korean-harness/state";

my $out = eval { main() };
if ($out) {
    binmode STDOUT;
    print JSON::PP->new->utf8->canonical->encode($out), "\n";
}
exit 0;

sub main {
    my $raw = do { local $/; <STDIN> };
    return unless defined $raw && length $raw;
    my $in = JSON::PP->new->utf8->decode($raw);
    my $delta = $in->{delta};
    make_path($STATE_DIR) unless -d $STATE_DIR;

    my $sid = $in->{session_id} // '';
    $sid =~ s/[^A-Za-z0-9_-]//g;
    my $mid = $in->{message_id} // '';
    $mid =~ s/[^A-Za-z0-9_-]//g;

    # 이 세션에서 표시 필터가 동작 중임을 Stop 훅에 알립니다.
    touch("$STATE_DIR/korean-display-$sid.seen") if $sid ne '';

    # 코드 블록이 여러 flush에 걸칠 수 있으므로 메시지별로 펜스 상태를 기억합니다.
    my $fence_file = $mid ne '' ? "$STATE_DIR/kdisplay-$mid.fence" : undef;
    my $fence = '';
    if ($fence_file && open my $fh, '<:encoding(UTF-8)', $fence_file) {
        $fence = <$fh> // '';
        chomp $fence;
        close $fh;
    }

    my $changed = 0;
    my $result  = '';
    if (defined $delta && length $delta) {
        for my $line (split /(?<=\n)/, $delta) {
            my $nl   = $line =~ s/\n\z// ? "\n" : '';
            my $trim = $line;
            $trim =~ s/^\s+//;
            if ($fence ne '') {
                $fence = '' if $trim =~ /^\Q$fence\E\s*$/;
            } elsif ($trim =~ /^(```+|~~~+)/) {
                $fence = $1;
            } else {
                my $new = hide_english($line);
                if ($new ne $line) { $line = $new; $changed = 1 }
            }
            $result .= $line . $nl;
        }
    }

    if ($fence_file) {
        if ($in->{final}) {
            unlink $fence_file;
            cleanup_old();
        } elsif (open my $fh, '>:encoding(UTF-8)', $fence_file) {
            print $fh "$fence\n";
            close $fh;
        }
    }

    return unless $changed;
    touch("$STATE_DIR/korean-display-$sid.hidden") if $sid ne '';
    return {
        hookSpecificOutput => {
            hookEventName  => 'MessageDisplay',
            displayContent => $result,
        },
    };
}

# 한 줄에서 영어 문장을 가립니다. 문장을 원문에서 찾지 못하면 줄 내용 전체를 가립니다.
sub hide_english {
    my ($line) = @_;
    my @found = english_sentences($line);
    return $line unless @found;
    my $new = $line;
    for my $s (sort { length $b <=> length $a } @found) {
        my $i = index $new, $s;
        if ($i >= 0) {
            substr($new, $i, length $s) = $PLACEHOLDER;
        } else {
            my ($prefix) = $line =~ /^(\s*(?:[-*+]\s+|\d+[.)]\s+|#{1,6}\s+|>\s*)*)/;
            return ($prefix // '') . $PLACEHOLDER;
        }
    }
    $new =~ s/\Q$PLACEHOLDER\E(?:\s*\Q$PLACEHOLDER\E)+/$PLACEHOLDER/g;
    return $new;
}

# korean-reply-check.pl 과 같은 기준으로 "완전한 영어 문장"을 찾습니다.
sub english_sentences {
    my ($t) = @_;
    return () unless defined $t && length $t;
    $t =~ s/`[^`\n]*`//g;                              # 인라인 코드
    $t =~ s/\]\([^)\s]*\)/]/g;                         # 마크다운 링크 주소
    $t =~ s{\b(?:https?|ftp|vnc|ssh|file)://\S+}{}g;   # URL
    $t =~ s/<[^<>\n]{1,200}>//g;                       # HTML 태그

    my @found;
    while ($t =~ /([A-Z][^\p{Hangul}\p{Han}\p{Hiragana}\p{Katakana}.!?\n]*[.!?]+)(?=\s|$|["'”’)\]*_])/g) {
        my $s = $1;
        my @words = $s =~ /(?<![A-Za-z0-9_])[A-Za-z][A-Za-z'’-]*(?![A-Za-z0-9_])/g;
        next if @words < 4;
        my $lower = grep { /^[a-z]/ } @words;
        next if $lower < 2;
        $s =~ s/^\s+|\s+$//g;
        push @found, $s;
    }
    return @found;
}

sub touch {
    my ($f) = @_;
    if (open my $fh, '>', $f) { close $fh }
}

# 하루 넘은 펜스 상태 파일을 정리합니다.
sub cleanup_old {
    for my $f (glob "$STATE_DIR/kdisplay-*.fence") {
        unlink $f if -M $f > 1;
    }
    for my $f (glob "$STATE_DIR/korean-display-*.seen") {
        unlink $f if -M $f > 7;
    }
}
