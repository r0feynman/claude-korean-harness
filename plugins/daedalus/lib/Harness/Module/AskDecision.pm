package Harness::Module::AskDecision;
# 사용자가 정해야 하는 것은 본문 글이 아니라 AskUserQuestion 질문 창으로 묻게 하는 모듈입니다.
# 자세한 설명은 본문에 쓰게 하되, 질문 창이 열리면 본문이 보이지 않으므로
# 질문 문장에 선택지별 결과를 한 줄씩 넣어 질문 창만 봐도 고를 수 있게 합니다.
#   UserPromptSubmit: 매 요청마다 한 줄 지침을 넣습니다.
#   Stop: 답변 끝부분에 결정을 묻는 문장이 있으면 AskUserQuestion으로 다시 묻게 합니다 (한 번만).
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::Transcript;
use Harness::AskDecision::Detector;

sub init   { $_[0]{detector} = Harness::AskDecision::Detector->new }
sub events { qw(UserPromptSubmit Stop) }

use constant HOW_TO_ASK =>
    '왜 정해야 하는지와 자세한 설명은 본문에 번호를 붙여 씁니다. '
    . '다만 질문 창이 열리면 본문이 보이지 않으므로, 질문 창만 봐도 고를 수 있게 질문 문장에 선택지별 결과를 한 줄씩 넣고 선택지 description도 한 줄로 씁니다. '
    . '추천안을 첫 선택지에 두고 label 끝에 "(추천)"을 붙입니다.';

sub on_user_prompt_submit {
    my ($self) = @_;
    return $self->result->add_context(
        '[결정 질문] 사용자가 정해야 하는 것은 본문에 글로만 남기지 말고 AskUserQuestion으로 묻습니다. ' . HOW_TO_ASK
    );
}

sub on_stop {
    my ($self, $ctx, $state) = @_;
    return undef if $ctx->stop_hook_active;
    my $text = $ctx->last_assistant_message;
    $text = Harness::Transcript->new(path => $ctx->transcript_path)->current_turn->{final_text}
        unless defined $text;
    my @hits = $self->{detector}->find($text, tail => 5);
    return undef unless @hits;
    my @show = @hits > 3 ? @hits[0 .. 2] : @hits;
    my $list = join "\n", map { "- \"$_\"" } @show;
    my $how = HOW_TO_ASK;
    return $self->result->block(<<"EOF");
방금 답변에 사용자에게 결정을 맡기는 문장이 있습니다:
$list

이 사용자는 결정할 것을 AskUserQuestion 질문 창으로 받기를 원합니다. 같은 내용을 AskUserQuestion으로 다시 물어 주세요. $how 본문에 이미 쓴 자세한 설명은 다시 쓰지 않아도 되지만, 질문 창에는 선택지별 결과를 한 줄씩 넣습니다. 이 안내 자체는 언급하지 마세요. 실제로는 결정이 필요 없는 문장이었다면 질문 없이 짧게 마무리합니다.
EOF
}

1;
