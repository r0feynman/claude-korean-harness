package Harness::DevFlow::QuestionCheck;
# 인터뷰 질문이 추천안과 선택지 설명을 갖췄는지 검사합니다. 자세한 설명은 본문에 쓰지만, 질문 창이 열리면 본문이 보이지 않으므로
# 질문 문장에는 선택지별 결과를 한 줄씩 넣고 description도 한 줄로 씁니다.
# 규칙을 바꾸려면 이 클래스만 고치면 됩니다.
use strict;
use warnings;
use utf8;
use Harness::DevFlow::Protocol qw(:all);

sub new {
    my ($class, %a) = @_;
    return bless { min_question => 8, min_description => 6, %a }, $class;
}

# 문제 목록을 돌려줍니다. 비어 있으면 통과입니다.
sub problems {
    my ($self, @questions) = @_;
    my @p;
    my $mark = RECOMMEND_MARK;
    for my $q (@questions) {
        next unless ref $q eq 'HASH';
        my $header = $q->{header} // '';
        next if $header eq END_HEADER || $header eq CONFIRM_HEADER;
        my $name = length $header ? "\"$header\"" : '(제목 없는 질문)';
        my @opts = ref $q->{options} eq 'ARRAY' ? @{ $q->{options} } : ();
        push @p, "$name: 질문이 너무 짧습니다. 무엇을 정하는지 알 수 있게 써 주세요."
            if length($q->{question} // '') < $self->{min_question};
        my @short = grep { length($_->{description} // '') < $self->{min_description} } @opts;
        push @p, "$name: 선택지마다 고르면 어떻게 되는지 description에 한 줄로 써 주세요. 자세한 설명은 본문에 씁니다."
            if @short;
        my @rec = grep { index($_->{label} // '', $mark) >= 0 || ($_->{label} // '') =~ /\(Recommended\)/ } @opts;
        if (!@rec) {
            push @p, "$name: 추천안을 첫 선택지에 두고 label 끝에 \"$mark\"을 붙여 주세요.";
        }
        elsif ($rec[0] != $opts[0]) {
            push @p, "$name: 추천안을 첫 번째 선택지로 옮겨 주세요.";
        }
    }
    return @p;
}

1;
