#!/usr/bin/perl
# Claude Code Stop 훅: 답변에 완전한 영어 문장이 있으면 멈추지 않고 한국어로 다시 쓰게 합니다.
# korean-harness 플러그인의 일부입니다. MessageDisplay 훅(korean-display-filter.pl)과 함께 동작합니다.
#
# 동작
#   - 이번 차례(마지막 사용자 메시지 이후)에 Claude가 쓴 글을 확인합니다.
#   - 코드 블록, `인라인 코드`, URL, 링크 주소는 검사에서 뺍니다.
#   - 대문자로 시작해 . ! ? 로 끝나고, 한글 없이 영어 단어 4개 이상으로 된 문장을 "완전한 영어 문장"으로 봅니다.
#   - 찾으면 decision=block 으로 Claude에게 한국어로 다시 쓰라고 돌려보냅니다.
#   - 다시 쓴 뒤(stop_hook_active=true)에는 막지 않아 무한 반복을 막습니다.
#
# 끄기: 환경 변수 CLAUDE_KOREAN_HOOK_OFF=1
# 오류가 나면 아무것도 막지 않고 조용히 끝납니다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use File::Path qw(make_path);

exit 0 if $ENV{CLAUDE_KOREAN_HOOK_OFF};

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

    # 세션마다 "어디까지 검사했는지"를 기록해 같은 문장을 다시 잡지 않습니다.
    my $sid = $in->{session_id} // '';
    $sid =~ s/[^A-Za-z0-9_-]//g;
    my $state = $sid ne '' ? "$ENV{HOME}/.claude/korean-harness/state/korean-reply-check-$sid.pos" : undef;

    my @texts;
    push @texts, new_texts($in->{transcript_path}, $state) if $in->{transcript_path};

    # MessageDisplay 필터(korean-display-filter.pl)가 동작 중인 세션:
    # 영어 문장은 이미 화면에서 가려졌으므로, 가린 문장이 있었을 때만 한국어로 다시 쓰게 합니다.
    my $dir = "$ENV{HOME}/.claude/korean-harness/state";
    if ($sid ne '' && -e "$dir/korean-display-$sid.seen") {
        my $hidden = "$dir/korean-display-$sid.hidden";
        return unless -e $hidden;
        unlink $hidden;
        return if $in->{stop_hook_active};
        return {
            decision => 'block',
            reason   => "방금 답변에 완전한 영어 문장이 있어서 사용자 화면에서는 〔영어 문장 가림〕으로 가려졌어요. "
                      . "사용자는 영어 문장을 읽지 못합니다. 방금 답변 전체를 자연스러운 한국어로 다시 써 주세요. "
                      . "코드, 명령어, 파일 경로, 제품·서비스 이름 같은 영어 단어는 그대로 두어도 됩니다. "
                      . "영어 원문을 꼭 남겨야 하는 문장(오류 메시지, 인용 등)은 `백틱`이나 코드 블록으로 감싸세요. "
                      . "다시 쓸 때는 이 안내 자체를 언급하지 마세요.",
            systemMessage => '가려진 영어 문장을 한국어로 다시 쓰고 있어요.',
        };
    }

    # 이미 한 번 막아서 다시 쓰는 중이면 통과 (무한 반복 방지)
    return if $in->{stop_hook_active};
    if (defined $in->{last_assistant_message} && !ref $in->{last_assistant_message}) {
        push @texts, $in->{last_assistant_message};
    }
    return unless @texts;

    my %seen;
    my @found = grep { !$seen{$_}++ } map { english_sentences($_) } @texts;
    return unless @found;

    my @show = @found > 3 ? @found[0 .. 2] : @found;
    my $list = join "\n", map { '- "' . shorten($_) . '"' } @show;
    $list .= "\n- (외 " . (@found - 3) . "개)" if @found > 3;

    return {
        decision => 'block',
        reason   => "방금 답변에 완전한 영어 문장이 있어요:\n$list\n\n"
                  . "사용자에게 보이는 답변 전체를 자연스러운 한국어로 다시 써 주세요. "
                  . "코드, 명령어, 파일 경로, 제품·서비스 이름은 그대로 두어도 됩니다. "
                  . "영어 원문을 꼭 남겨야 하는 문장(오류 메시지, 인용 등)은 `백틱`이나 코드 블록으로 감싸세요. "
                  . "다시 쓸 때는 이 안내 자체를 언급하지 마세요.",
        systemMessage => '답변에서 영어 문장이 발견돼 한국어로 다시 쓰고 있어요.',
    };
}

# 지난번 검사 이후 새로 기록된 Claude의 text 블록들을 모읍니다.
# 기록이 없으면(이 세션의 첫 검사) 마지막 사용자 메시지 이후만 봅니다.
sub new_texts {
    my ($path, $state) = @_;
    my $size = -s $path;
    return unless defined $size;

    my $pos;
    if ($state && open my $sf, '<', $state) {
        my $v = <$sf>;
        close $sf;
        $pos = $1 if defined $v && $v =~ /^(\d+)/;
    }
    undef $pos if defined $pos && $pos > $size;    # 기록이 파일보다 크면 무시

    my (@texts, $end);
    if (defined $pos) {
        open my $fh, '<:raw', $path or return;
        seek $fh, $pos, 0;
        my $json = JSON::PP->new->utf8;
        $end = $pos;
        while (my $line = <$fh>) {
            last unless $line =~ /\n\z/;           # 아직 쓰는 중인 마지막 줄은 다음에 봅니다
            $end += length $line;
            next unless $line =~ /"type"\s*:\s*"assistant"/;
            my $e = eval { $json->decode($line) } or next;
            next if $e->{isSidechain} || ($e->{type} // '') ne 'assistant';
            my $c = ref $e->{message} eq 'HASH' ? $e->{message}{content} : undef;
            next unless ref $c eq 'ARRAY';
            for my $blk (@$c) {
                push @texts, $blk->{text}
                    if ref $blk eq 'HASH' && ($blk->{type} // '') eq 'text' && defined $blk->{text};
            }
        }
        close $fh;
    } else {
        @texts = turn_texts($path);
        $end = last_complete_line_end($path, $size);
    }

    if ($state && defined $end) {
        (my $dir = $state) =~ s{/[^/]+$}{};
        make_path($dir) unless -d $dir;
        if (open my $sf, '>', $state) { print $sf "$end\n"; close $sf; }
    }
    return @texts;
}

sub last_complete_line_end {
    my ($path, $size) = @_;
    return $size if $size == 0;
    open my $fh, '<:raw', $path or return $size;
    my $back = $size < 65536 ? $size : 65536;
    seek $fh, $size - $back, 0;
    my $buf = '';
    read $fh, $buf, $back;
    close $fh;
    my $i = rindex $buf, "\n";
    return $i < 0 ? $size - $back : $size - $back + $i + 1;
}

# 마지막 "진짜" 사용자 메시지 이후 Claude가 쓴 text 블록들을 모읍니다.
sub turn_texts {
    my ($path) = @_;
    open my $fh, '<:raw', $path or return;
    my @lines = <$fh>;
    close $fh;

    my $json = JSON::PP->new->utf8;
    my @texts;
    for (my $i = $#lines; $i >= 0; $i--) {
        my $line = $lines[$i];
        next unless $line =~ /"type"\s*:\s*"(?:user|assistant)"/;
        my $e = eval { $json->decode($line) } or next;
        next if $e->{isSidechain};
        my $type = $e->{type} // '';
        my $msg  = $e->{message};
        next unless ref $msg eq 'HASH';
        my $c = $msg->{content};

        if ($type eq 'user') {
            next if $e->{isMeta};
            if (!ref $c) {
                last;    # 사용자가 직접 쓴 메시지 → 이번 차례의 시작
            }
            if (ref $c eq 'ARRAY') {
                my $is_tool_result = grep { ref $_ eq 'HASH' && ($_->{type} // '') eq 'tool_result' } @$c;
                last unless $is_tool_result;
            }
            next;
        }
        if ($type eq 'assistant' && ref $c eq 'ARRAY') {
            for my $blk (reverse @$c) {
                next unless ref $blk eq 'HASH' && ($blk->{type} // '') eq 'text';
                unshift @texts, $blk->{text} if defined $blk->{text};
            }
        }
    }
    return @texts;
}

# 글에서 "완전한 영어 문장"을 찾아 돌려줍니다.
sub english_sentences {
    my ($t) = @_;
    return () unless defined $t && length $t;

    $t =~ s/^\s*(```|~~~).*?^\s*\1[^\n]*$//gms;   # 코드 블록
    $t =~ s/```.*?```//gs;                         # 닫는 위치가 어긋난 코드 블록
    $t =~ s/`[^`\n]*`//g;                          # 인라인 코드
    $t =~ s/\]\([^)\s]*\)/]/g;                     # 마크다운 링크 주소
    $t =~ s{\b(?:https?|ftp|vnc|ssh|file)://\S+}{}g;  # URL
    $t =~ s/<[^<>\n]{1,200}>//g;                   # HTML 태그

    my @found;
    for my $line (split /\n/, $t) {
        while ($line =~ /([A-Z][^\p{Hangul}\p{Han}\p{Hiragana}\p{Katakana}.!?\n]*[.!?]+)(?=\s|$|["'”’)\]*_])/g) {
            my $s = $1;
            my @words = $s =~ /(?<![A-Za-z0-9_])[A-Za-z][A-Za-z'’-]*(?![A-Za-z0-9_])/g;
            next if @words < 4;
            my $lower = grep { /^[a-z]/ } @words;
            next if $lower < 2;     # "API Key ID Secret." 같은 이름 나열은 제외
            $s =~ s/^\s+|\s+$//g;
            push @found, $s;
        }
    }
    return @found;
}

sub shorten {
    my ($s) = @_;
    return length($s) > 120 ? substr($s, 0, 117) . '...' : $s;
}
