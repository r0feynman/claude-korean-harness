package Harness::AskDecision::SelfContained;
# AskUserQuestion 질문이 질문 창만 보고도 이해되는지 검사합니다.
# 질문 창이 열려 있으면 본문이 보이지 않을 수 있어서, "위 가정 8가지"처럼 본문을 가리키는 말을 찾습니다.
use strict;
use warnings;
use utf8;

my $WHERE = qr/위|앞|앞서|이전|방금/;
my $PART  = qr/에서|에|의|처럼|와|과|서/;
my $VERB  = qr/말한|말씀드린|설명한|설명드린|정리한|제안한|적은|쓴|나온|보여 드린|보여드린|언급한/;
my $THING = qr/가정|내용|목록|설명|표|항목|정리|제안|사항|안|것|부분|질문/;
my $AFTER = qr/(?=[^가-힣]|$|을|를|이|가|은|는|에|의|대로|처럼|과|와|도|만|으로|로)/;
my @PATTERNS = (
    qr/(?<![가-힣])(?:$WHERE)(?:$PART)?\s*(?:$VERB)?\s*(?:$THING)$AFTER/,    # 위 가정, 앞에서 말한 내용, 위에 정리한 것
    qr/(?<![가-힣])(?:$WHERE)(?:$PART)?\s*(?:$VERB)/,                             # 위에서 설명한, 앞서 말씀드린
    qr/(?<![가-힣])(?:$WHERE)(?:$PART)?\s*\d+\s*(?:가지|개)/,                     # 위 8가지
);

sub new { bless {}, shift }

# 문제 표현 목록을 돌려줍니다. 비어 있으면 통과입니다.
sub problems {
    my ($self, @questions) = @_;
    my @found;
    for my $q (@questions) {
        next unless ref $q eq 'HASH';
        my @texts = ($q->{question} // '', map { $_->{description} // '' } @{ $q->{options} // [] });
        for my $t (@texts) {
            for my $re (@PATTERNS) {
                push @found, $& if $t =~ $re;
            }
        }
    }
    my %seen;
    return grep { !$seen{$_}++ } @found;
}

1;
