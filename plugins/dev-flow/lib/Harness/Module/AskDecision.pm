package Harness::Module::AskDecision;
# 사용자가 정해야 하는 것은 본문 글이 아니라 AskUserQuestion 질문 창으로 묻게 하는 모듈입니다.
#   UserPromptSubmit: 매 요청마다 한 줄 지침을 넣습니다.
#   PreToolUse: AskUserQuestion 질문이 본문을 가리키는 말("위 가정 8가지" 등)에 기대면 돌려보냅니다.
#   Stop: 답변 끝부분에 결정을 묻는 문장이 있으면 AskUserQuestion으로 다시 묻게 합니다 (한 번만).
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::Transcript;
use Harness::AskDecision::Detector;
use Harness::AskDecision::SelfContained;

sub init {
    my ($self) = @_;
    $self->{detector} = Harness::AskDecision::Detector->new;
    $self->{selfcheck} = Harness::AskDecision::SelfContained->new;
}
sub events { qw(UserPromptSubmit PreToolUse Stop) }

sub on_user_prompt_submit {
    my ($self) = @_;
    return $self->result->add_context(
        '[결정 질문] 사용자가 정해야 하는 것은 본문에 글로 남기지 말고 AskUserQuestion으로 묻습니다. '
        . '질문마다 왜 정해야 하는지 설명하고, 추천안을 첫 선택지에 두고 label 끝에 "(추천)"을 붙입니다. '
        . '질문 창만 보고도 이해되도록 "위 내용" 같은 말 대신 내용을 질문 안에 직접 적습니다.'
    );
}

sub on_pre_tool_use {
    my ($self, $ctx) = @_;
    return undef unless $ctx->tool_name eq 'AskUserQuestion';
    my @found = $self->{selfcheck}->problems($ctx->questions);
    return undef unless @found;
    return $self->result->block(
        '[결정 질문] 질문 창이 열려 있으면 본문이 보이지 않을 수 있습니다. 본문을 가리키는 표현('
        . join(', ', map { "\"$_\"" } @found)
        . ') 대신, 가리키는 내용을 질문 문장이나 선택지 설명에 직접 적어 다시 물어 주세요.'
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
    return $self->result->block(<<"EOF");
방금 답변에 사용자에게 결정을 맡기는 문장이 있습니다:
$list

이 사용자는 결정할 것을 AskUserQuestion 질문 창으로 받기를 원합니다. 같은 내용을 AskUserQuestion으로 다시 물어 주세요. 질문마다 왜 정해야 하는지 설명하고, 추천안을 첫 선택지에 두고 label 끝에 "(추천)"을 붙입니다. 질문 창만 보고도 이해되도록 내용을 질문 안에 직접 적습니다. 이미 쓴 본문은 반복하지 말고, 이 안내 자체도 언급하지 마세요. 실제로는 결정이 필요 없는 문장이었다면 질문 없이 짧게 마무리합니다.
EOF
}

1;
