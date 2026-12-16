package Harness::KoreanOutput::EnglishDetector;
# 글에서 "완전한 영어 문장"을 찾습니다.
#   대문자로 시작해 . ! ? 로 끝나고, 한글·한자·가나 없이 영어 단어 4개 이상(그중 소문자로 시작하는 단어 2개 이상)으로 된 문장입니다.
#   인라인 코드, 마크다운 링크 주소, URL, HTML 태그는 검사하지 않습니다.
# 쓰는 곳은 두 군데입니다.
#   in_line: 화면 표시 필터(MessageDisplay)가 한 줄씩 검사할 때. 코드 블록 여부는 FenceTracker가 따로 판단합니다.
#   in_text: 답변 검사(Stop)가 글 전체를 검사할 때. 코드 블록을 먼저 지웁니다.
use strict;
use warnings;
use utf8;

sub new { bless {}, shift }

# 한 줄(줄바꿈 없음)에서 영어 문장을 찾습니다.
sub in_line {
    my ($self, $t) = @_;
    return () unless defined $t && length $t;
    return _match(_strip_inline($t));
}

# 여러 줄 글에서 영어 문장을 찾습니다. 코드 블록 안은 검사하지 않습니다.
sub in_text {
    my ($self, $t) = @_;
    return () unless defined $t && length $t;
    $t =~ s/^\s*(```|~~~).*?^\s*\1[^\n]*$//gms;   # 코드 블록
    $t =~ s/```.*?```//gs;                         # 닫는 위치가 어긋난 코드 블록
    $t = _strip_inline($t);
    return map { _match($_) } split /\n/, $t;
}

# 검사하지 않을 부분(인라인 코드, 링크 주소, URL, HTML 태그)을 지웁니다. 모두 한 줄 안에서만 지웁니다.
sub _strip_inline {
    my ($t) = @_;
    $t =~ s/`[^`\n]*`//g;                              # 인라인 코드
    $t =~ s/\]\([^)\s]*\)/]/g;                         # 마크다운 링크 주소
    $t =~ s{\b(?:https?|ftp|vnc|ssh|file)://\S+}{}g;   # URL
    $t =~ s/<[^<>\n]{1,200}>//g;                       # HTML 태그
    return $t;
}

# 한 줄에서 기준에 맞는 문장을 모두 찾습니다.
sub _match {
    my ($line) = @_;
    my @found;
    while ($line =~ /([A-Z][^\p{Hangul}\p{Han}\p{Hiragana}\p{Katakana}.!?\n]*[.!?]+)(?=\s|$|["'”’)\]*_])/g) {
        my $s = $1;
        my @words = $s =~ /(?<![A-Za-z0-9_])[A-Za-z][A-Za-z'’-]*(?![A-Za-z0-9_])/g;
        next if @words < 4;
        my $lower = grep { /^[a-z]/ } @words;
        next if $lower < 2;     # "API Key ID Secret." 같은 이름 나열은 제외
        $s =~ s/^\s+|\s+$//g;
        push @found, $s;
    }
    return @found;
}

1;
