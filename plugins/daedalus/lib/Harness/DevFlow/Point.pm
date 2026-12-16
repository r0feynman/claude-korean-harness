package Harness::DevFlow::Point;
# 모호 지점 하나를 읽고, 질문할지 가정할지 판정합니다.
# 형식: "내용" 영향=1~3 불확실성=1~3 [가정="Claude가 정한 답"]
use strict;
use warnings;
use utf8;

sub new { my ($class, %a) = @_; bless { ask_min => $a{ask_min} // 6 }, $class }

# 돌려주는 값: (지점 해시, 오류 목록)
sub parse {
    my ($self, $arg) = @_;
    my %p;
    my @err;
    $arg //= '';
    if    ($arg =~ s/^\s*(["'])(.*?)\1//s)          { $p{text} = $2 }
    elsif ($arg =~ s/^\s*([^\s=]+)(?=\s|$)//) { $p{text} = $1 }
    while ($arg =~ /(\S+?)=(?:"([^"]*)"|'([^']*)'|(\S+))/g) {
        my ($k, $v) = ($1, defined $2 ? $2 : defined $3 ? $3 : $4);
        if    ($k eq '영향')     { $p{impact} = $v }
        elsif ($k eq '불확실성') { $p{uncertainty} = $v }
        elsif ($k eq '가정')     { $p{assumption} = $v }
        else                     { push @err, "알 수 없는 항목: $k" }
    }
    push @err, '모호 지점 내용이 없습니다' unless defined $p{text} && length $p{text};
    for ([impact => '영향'], [uncertainty => '불확실성']) {
        my ($k, $name) = @$_;
        push @err, "${name}은 1, 2, 3 중 하나여야 합니다" unless ($p{$k} // '') =~ /^[123]$/;
    }
    return (undef, @err) if @err;
    $p{score}    = $p{impact} * $p{uncertainty};
    $p{decision} = $p{score} >= $self->{ask_min} ? 'ask' : 'assume';
    if ($p{decision} eq 'assume' && !(defined $p{assumption} && length $p{assumption})) {
        return (undef, "점수가 $p{score}점이라 가정으로 기록해야 합니다. 가정=\"Claude가 정한 답\"을 함께 적어 주세요");
    }
    return (\%p);
}

1;
