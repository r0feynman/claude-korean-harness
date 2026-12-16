package Harness::AskDecision::Detector;
# 답변 본문에서 "사용자에게 결정을 맡기는 문장"을 찾습니다.
# 코드 블록, 인라인 코드, 인용문은 검사하지 않습니다.
use strict;
use warnings;
use utf8;

# 결정을 요청하는 동사: "골라 주세요", "정해 주세요" 등
my $ASK_VERB = qr/(?:골라|선택해|정해|결정해)\s*주(?:세요|십시오|시겠어요|실래요)/;
# "알려 주세요"는 무엇을 고를지 묻는 말과 함께 쓸 때만 결정 요청으로 봅니다.
my $TELL_VERB = qr/(?:알려|말씀해)\s*주(?:세요|십시오|시겠어요|실래요)/;
my $CHOICE    = qr/어느|어떤|어떻게|중에|중 하나|할지|인지|원하시는|원하는/;
# 결정을 묻는 의문문: "~할까요?", "~드릴까요?", "원하시나요?" 등
my $ASK_Q = qr/(?:까요|원하시나요|원하세요|괜찮으신가요|괜찮으세요|어떠세요|하시겠어요|하실래요|좋으신가요)\s*[?？]/;

sub new { bless {}, shift }

# 찾은 문장 목록을 돌려줍니다. tail을 주면 끝에서 그 개수만큼의 문장만 검사합니다 (결정 질문은 보통 답변 끝에 있습니다).
sub find {
    my ($self, $text, %opt) = @_;
    return () unless defined $text && length $text;
    $text =~ s/^\s*(```|~~~).*?^\s*\1[^\n]*$//msg;    # 코드 블록
    $text =~ s/`[^`\n]*`/ /g;                          # 인라인 코드
    $text =~ s/^\s*>.*$//mg;                           # 인용문
    my @hits;
    my @all = _sentences($text);
    @all = @all[-$opt{tail} .. -1] if $opt{tail} && @all > $opt{tail};
    for my $s (@all) {
        if ($s =~ $ASK_VERB || $s =~ $ASK_Q || ($s =~ $TELL_VERB && $s =~ $CHOICE)) {
            push @hits, $s;
        }
    }
    return @hits;
}

sub _sentences {
    my ($text) = @_;
    my @out;
    for my $line (split /\n/, $text) {
        $line =~ s/^\s*(?:[-*+]|\d+[.)])\s+//;
        for my $s (split /(?<=[.?!？。])\s+/, $line) {
            $s =~ s/^\s+|\s+$//g;
            push @out, $s if length $s;
        }
    }
    return @out;
}

1;
