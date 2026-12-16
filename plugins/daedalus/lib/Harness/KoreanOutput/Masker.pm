package Harness::KoreanOutput::Masker;
# 화면에 표시할 글에서 영어 문장을 〔영어 문장 가림〕으로 바꿉니다.
# 표시만 바꾸고, 저장된 답변과 Claude가 보는 내용은 그대로입니다.
use strict;
use warnings;
use utf8;
use Harness::KoreanOutput::EnglishDetector;

use constant PLACEHOLDER => '〔영어 문장 가림〕';

sub new {
    my ($class, %a) = @_;
    return bless { detector => $a{detector} // Harness::KoreanOutput::EnglishDetector->new }, $class;
}

# 새로 완성된 조각(delta)을 줄 단위로 가립니다. 코드 블록 안의 줄은 그대로 둡니다.
# 돌려주는 값: (바뀐 글, 바뀌었는지 여부)
sub mask_delta {
    my ($self, $delta, $tracker) = @_;
    my ($result, $changed) = ('', 0);
    return ($result, $changed) unless defined $delta && length $delta;
    for my $line (split /(?<=\n)/, $delta) {
        my $nl = $line =~ s/\n\z// ? "\n" : '';
        unless ($tracker->in_code($line)) {
            my $new = $self->mask_line($line);
            if ($new ne $line) { $line = $new; $changed = 1 }
        }
        $result .= $line . $nl;
    }
    return ($result, $changed);
}

# 한 줄에서 영어 문장을 가립니다. 문장을 원문에서 찾지 못하면 목록·제목·인용 기호만 남기고 줄 내용 전체를 가립니다.
sub mask_line {
    my ($self, $line) = @_;
    my $ph = PLACEHOLDER;
    my @found = $self->{detector}->in_line($line);
    return $line unless @found;
    my $new = $line;
    for my $s (sort { length $b <=> length $a } @found) {
        my $i = index $new, $s;
        if ($i >= 0) {
            substr($new, $i, length $s) = $ph;
        } else {
            my ($prefix) = $line =~ /^(\s*(?:[-*+]\s+|\d+[.)]\s+|#{1,6}\s+|>\s*)*)/;
            return ($prefix // '') . $ph;
        }
    }
    $new =~ s/\Q$ph\E(?:\s*\Q$ph\E)+/$ph/g;    # 이어진 가림 표시는 하나로 합칩니다.
    return $new;
}

1;
