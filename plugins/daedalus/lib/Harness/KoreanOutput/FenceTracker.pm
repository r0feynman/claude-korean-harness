package Harness::KoreanOutput::FenceTracker;
# 스트리밍되는 답변에서 지금 줄이 코드 블록 안인지 추적합니다.
# 코드 블록은 여러 조각(flush)에 걸칠 수 있으므로, 열린 펜스(``` 또는 ~~~)를 fence로 꺼내 저장했다가
# 다음 조각에서 new(fence => ...)로 이어 받습니다.
use strict;
use warnings;
use utf8;

sub new {
    my ($class, %a) = @_;
    return bless { fence => $a{fence} // '' }, $class;
}

# 지금 열려 있는 펜스 문자열입니다. 코드 블록 밖이면 빈 문자열입니다.
sub fence { $_[0]{fence} }

# 한 줄(줄바꿈 없음)을 읽고, 그 줄이 코드 쪽(펜스 줄 또는 블록 안)이면 참을 돌려줍니다.
sub in_code {
    my ($self, $line) = @_;
    (my $trim = $line) =~ s/^\s+//;
    if ($self->{fence} ne '') {
        $self->{fence} = '' if $trim =~ /^\Q$self->{fence}\E\s*$/;
        return 1;
    }
    if ($trim =~ /^(```+|~~~+)/) {
        $self->{fence} = $1;
        return 1;
    }
    return 0;
}

1;
