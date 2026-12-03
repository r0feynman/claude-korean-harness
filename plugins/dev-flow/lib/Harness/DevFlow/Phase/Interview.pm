package Harness::DevFlow::Phase::Interview;
# 인터뷰 단계: 구현에 필요한데 모호한 부분을 AskUserQuestion으로 묻습니다.
# 사용자가 "인터뷰 종료" 질문에서 "마치기"를 고르면 끝납니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::QuestionCheck;

sub name { 'interview' }

sub init_checker { $_[0]{check} //= Harness::DevFlow::QuestionCheck->new }

sub rules {
    my ($self) = @_;
    my ($eh, $ey, $em, $mark) = (END_HEADER, END_YES, END_MORE, RECOMMEND_MARK);
    return <<"EOF";
- 구현하는 데 필요한데 아직 모호한 부분을 찾아 AskUserQuestion으로 묻습니다. 한 번에 1~4개를 묻습니다.
- 질문 문장에는 왜 정해야 하는지 설명을 씁니다. 추천안을 첫 선택지에 두고 label 끝에 "$mark"를 붙입니다. 선택지마다 description에 고르면 어떻게 되는지와 장단점을 씁니다.
- 더 물을 것이 없으면 header "$eh"로 묻습니다. 선택지는 "$ey $mark"와 "$em"입니다.
- 사용자가 "$ey"를 고르기 전에는 파일 수정, 에이전트 호출, 브랜치 생성이 막힙니다.
EOF
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    my $title = $self->title_of($state);
    my $n = scalar @{ $state->get('answers') // [] };
    return "[dev-flow] 지금은 인터뷰 단계입니다. 요구사항: $title (지금까지 받은 답 ${n}개)\n" . $self->rules;
}

sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    if ($ctx->tool_name eq 'AskUserQuestion') {
        my @p = $self->init_checker->problems($ctx->questions);
        return undef unless @p;
        return $self->result->block("[dev-flow] 인터뷰 질문을 보완한 뒤 다시 물어 주세요.\n" . join "\n", map { "- $_" } @p);
    }
    return undef unless $self->is_mutating($ctx);
    return $self->result->block(
        "[dev-flow] 인터뷰 단계라서 막았습니다. 모호한 부분을 다 물은 뒤 AskUserQuestion(header \"" . END_HEADER
        . "\")에서 사용자가 \"" . END_YES . "\"를 고르면 진행할 수 있습니다."
    );
}

sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my @answered = $ctx->answered_questions;
    my $finished = 0;
    my @log = @{ $state->get('answers') // [] };
    for my $q (@answered) {
        if ($q->{header} eq END_HEADER) {
            $finished = 1 if index($q->{answer} // '', END_YES) == 0;
            next;
        }
        next if $q->{header} eq CONFIRM_HEADER;
        push @log, { header => $q->{header}, question => $q->{question}, answer => $q->{answer} // '' };
    }
    $state->set(answers => \@log);
    return undef unless $finished;

    my $list = join "\n", map { "- $_->{header}: $_->{answer}" } @log;
    $list = '- (추가로 정한 것 없음)' unless length $list;
    $flow->finish($state, $ctx);
    return $self->result->add_context(<<"EOF");
[dev-flow] 인터뷰를 마쳤습니다. 이번 요청에서는 작업을 진행할 수 있습니다.
정한 내용:
$list
다음 단계(구현 계획)는 아직 하네스에 없습니다. 무엇을 할지 사용자에게 AskUserQuestion으로 확인합니다.
EOF
}

1;
