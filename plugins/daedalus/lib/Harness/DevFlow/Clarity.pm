package Harness::DevFlow::Clarity;
# 분류표와 모호도 계산을 맡습니다.
#   분류표: 8개 분류마다 명확(1), 일부(0.5), 없음(0)을 매깁니다. "기존코드"만 해당없음을 쓸 수 있습니다.
#   모호도: 분류를 네 기준(목표, 제약, 성공 기준, 맥락)으로 묶어 평균을 내고,
#           1 − (기준 점수 × 가중치의 합)으로 계산합니다. 가중치는 ouroboros 방식을 따랐습니다.
# 분류나 가중치를 바꾸려면 이 클래스의 상수만 고치면 됩니다.
use strict;
use warnings;
use utf8;

use constant CATEGORIES => [qw(목표 범위 하지않을것 동작 예외 제약 완료기준 기존코드)];
use constant LEVELS     => { '명확' => 1, '일부' => 0.5, '없음' => 0 };
use constant NOT_APPLICABLE => '해당없음';
use constant DIMENSIONS => [
    [ '목표 명확성', [qw(목표 범위 하지않을것)] ],
    [ '제약 명확성', [qw(제약 예외)] ],
    [ '성공 기준',   [qw(동작 완료기준)] ],
    [ '맥락 이해',   [qw(기존코드)] ],
];
use constant WEIGHTS => {
    new      => { '목표 명확성' => 0.40, '제약 명확성' => 0.30, '성공 기준' => 0.30, '맥락 이해' => 0 },
    existing => { '목표 명확성' => 0.35, '제약 명확성' => 0.25, '성공 기준' => 0.25, '맥락 이해' => 0.15 },
};

sub new { bless {}, shift }

# "목표=명확 범위=일부 ..." 문자열을 읽어 기존 표에 합칩니다.
# 돌려주는 값: (새 표, 오류 목록)
sub parse {
    my ($self, $arg, $prev) = @_;
    my %t = %{ $prev // {} };
    my %known = map { $_ => 1 } @{ +CATEGORIES };
    my @err;
    for my $pair (split /\s+/, $arg // '') {
        next unless length $pair;
        my ($k, $v) = split /=/, $pair, 2;
        $k =~ s/[\s_]//g if defined $k;
        if (!defined $v || !$known{$k}) { push @err, "알 수 없는 항목: $pair"; next }
        if (exists LEVELS->{$v} || ($k eq '기존코드' && $v eq NOT_APPLICABLE)) { $t{$k} = $v }
        else { push @err, "${k}의 값은 명확, 일부, 없음 중 하나여야 합니다" . ($k eq '기존코드' ? ' (기존코드는 해당없음도 됩니다)' : '') . ": $v" }
    }
    my @missing = grep { !exists $t{$_} } @{ +CATEGORIES };
    push @err, '빠진 분류: ' . join(', ', @missing) if @missing;
    return (\%t, @err);
}

sub mode { ($_[1]{기존코드} // NOT_APPLICABLE) eq NOT_APPLICABLE ? 'new' : 'existing' }

sub ambiguity {
    my ($self, $t) = @_;
    my $w = WEIGHTS->{ $self->mode($t) };
    my $clarity = 0;
    for my $d (@{ +DIMENSIONS }) {
        my ($name, $cats) = @$d;
        next unless $w->{$name};
        my @vals = map { LEVELS->{ $t->{$_} // '없음' } // 0 } @$cats;
        my $avg = 0; $avg += $_ for @vals; $avg /= @vals;
        $clarity += $avg * $w->{$name};
    }
    my $a = 1 - $clarity;
    return $a < 0 ? 0 : sprintf('%.2f', $a) + 0;
}

sub render {
    my ($self, $t) = @_;
    return join ' | ', map { "$_ " . ($t->{$_} // '?') } @{ +CATEGORIES };
}

sub mode_label { $_[0]->mode($_[1]) eq 'new' ? '새로 만들기 가중치' : '기존 코드 가중치' }

1;
