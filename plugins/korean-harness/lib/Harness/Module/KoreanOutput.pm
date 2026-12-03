package Harness::Module::KoreanOutput;
# 사용자가 읽지 못하는 영어 문장이 답변에 남지 않게 하는 모듈입니다.
# 기존 korean-display-filter.pl(MessageDisplay)과 korean-reply-check.pl(Stop)을 합친 것입니다.
#   MessageDisplay: 스트리밍되는 조각마다 영어 문장을 화면에서만 〔영어 문장 가림〕으로 바꿉니다.
#                   가린 문장이 있으면 상태 칸에 hidden 표시를 남깁니다.
#   Stop: 표시 필터가 동작 중인 세션(seen)이면 hidden 표시가 있을 때만 한국어로 다시 쓰게 합니다.
#         표시 필터를 거치지 않은 세션이면 트랜스크립트와 last_assistant_message를 직접 검사합니다.
#         다시 쓴 뒤(stop_hook_active=true)에는 막지 않아 무한 반복을 막습니다.
#
# 상태 칸(Store의 KoreanOutput 칸)
#   seen   : 이 세션에서 MessageDisplay가 한 번이라도 실행됨
#   hidden : 가린 문장이 있었음 (Stop이 읽고 지움)
#   fences : 메시지별로 열려 있는 코드 블록 펜스 { message_id => { fence, at } }
#   pos    : 트랜스크립트를 어디까지 검사했는지 (바이트 위치)
#
# 끄기: 환경 변수 CLAUDE_KOREAN_HOOK_OFF=1
# MessageDisplay는 조각마다 실행되므로 가볍게 둡니다. TurnReader는 Stop에서만 불러옵니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Harness::KoreanOutput::FenceTracker;
use Harness::KoreanOutput::Masker;
use Harness::KoreanOutput::EnglishDetector;

use constant FENCE_TTL => 24 * 60 * 60;    # final 조각을 받지 못한 메시지의 펜스 상태를 하루 뒤 정리합니다.

use constant HIDDEN_REASON =>
    '방금 답변에 완전한 영어 문장이 있어서 사용자 화면에서는 〔영어 문장 가림〕으로 가려졌어요. '
    . '사용자는 영어 문장을 읽지 못합니다. 방금 답변 전체를 자연스러운 한국어로 다시 써 주세요. '
    . '코드, 명령어, 파일 경로, 제품·서비스 이름 같은 영어 단어는 그대로 두어도 됩니다. '
    . '영어 원문을 꼭 남겨야 하는 문장(오류 메시지, 인용 등)은 `백틱`이나 코드 블록으로 감싸세요. '
    . '다시 쓸 때는 이 안내 자체를 언급하지 마세요.';
use constant HIDDEN_STATUS => '가려진 영어 문장을 한국어로 다시 쓰고 있어요.';

use constant FOUND_GUIDE =>
    '사용자에게 보이는 답변 전체를 자연스러운 한국어로 다시 써 주세요. '
    . '코드, 명령어, 파일 경로, 제품·서비스 이름은 그대로 두어도 됩니다. '
    . '영어 원문을 꼭 남겨야 하는 문장(오류 메시지, 인용 등)은 `백틱`이나 코드 블록으로 감싸세요. '
    . '다시 쓸 때는 이 안내 자체를 언급하지 마세요.';
use constant FOUND_STATUS => '답변에서 영어 문장이 발견돼 한국어로 다시 쓰고 있어요.';

sub init {
    my ($self) = @_;
    $self->{detector} = Harness::KoreanOutput::EnglishDetector->new;
    $self->{masker}   = Harness::KoreanOutput::Masker->new(detector => $self->{detector});
}

sub events { qw(MessageDisplay Stop) }

sub off { $ENV{CLAUDE_KOREAN_HOOK_OFF} ? 1 : 0 }

sub on_message_display {
    my ($self, $ctx, $state) = @_;
    return undef if $self->off;

    # 이 세션에서 표시 필터가 동작 중임을 Stop에 알립니다.
    $state->set(seen => 1) unless $state->get('seen');

    # 코드 블록이 여러 조각에 걸칠 수 있으므로 메시지별로 펜스 상태를 이어 받습니다.
    my $mid = $ctx->get('message_id') // '';
    $mid =~ s/[^A-Za-z0-9_-]//g;
    my $fences = $state->get('fences');
    $fences = {} unless ref $fences eq 'HASH';
    my $prev = ($mid ne '' && ref $fences->{$mid} eq 'HASH') ? $fences->{$mid}{fence} : '';
    my $tracker = Harness::KoreanOutput::FenceTracker->new(fence => $prev);

    my ($text, $changed) = $self->{masker}->mask_delta($ctx->get('delta'), $tracker);

    if ($mid ne '') {
        if ($ctx->get('final')) {
            delete $fences->{$mid};
            _prune($fences);
        } else {
            $fences->{$mid} = { fence => $tracker->fence, at => time };
        }
        $state->set(fences => $fences);
    }

    return undef unless $changed;
    $state->set(hidden => 1);
    return $self->result->display($text);
}

sub on_stop {
    my ($self, $ctx, $state) = @_;
    return undef if $self->off;

    # 지난번 검사 이후 트랜스크립트에 새로 기록된 글을 모읍니다. 어디까지 읽었는지는 늘 갱신합니다.
    my @texts;
    if (my $path = $ctx->transcript_path) {
        require Harness::KoreanOutput::TurnReader;
        my ($new, $end) = Harness::KoreanOutput::TurnReader->new(path => $path, pos => $state->get('pos'))->read_new;
        push @texts, @$new;
        $state->set(pos => $end) if defined $end;
    }

    # 표시 필터가 동작 중인 세션: 영어 문장은 이미 화면에서 가려졌으므로, 가린 문장이 있었을 때만 다시 쓰게 합니다.
    if ($state->get('seen')) {
        return undef unless $state->get('hidden');
        $state->del('hidden');
        return undef if $ctx->stop_hook_active;
        return $self->result->block(HIDDEN_REASON)->system_message(HIDDEN_STATUS);
    }

    # 이미 한 번 막아서 다시 쓰는 중이면 통과 (무한 반복 방지)
    return undef if $ctx->stop_hook_active;
    my $last = $ctx->last_assistant_message;
    push @texts, $last if defined $last;
    return undef unless @texts;

    my %dup;
    my @found = grep { !$dup{$_}++ } map { $self->{detector}->in_text($_) } @texts;
    return undef unless @found;

    my @show = @found > 3 ? @found[0 .. 2] : @found;
    my $list = join "\n", map { '- "' . _shorten($_) . '"' } @show;
    $list .= "\n- (외 " . (@found - 3) . "개)" if @found > 3;
    return $self->result
        ->block("방금 답변에 완전한 영어 문장이 있어요:\n${list}\n\n" . FOUND_GUIDE)
        ->system_message(FOUND_STATUS);
}

# final 조각을 받지 못한 채 오래된 메시지의 펜스 상태를 지웁니다.
sub _prune {
    my ($fences) = @_;
    my $now = time;
    for my $mid (keys %$fences) {
        my $at = ref $fences->{$mid} eq 'HASH' ? $fences->{$mid}{at} // 0 : 0;
        delete $fences->{$mid} if $now - $at > FENCE_TTL;
    }
}

sub _shorten {
    my ($s) = @_;
    return length($s) > 120 ? substr($s, 0, 117) . '...' : $s;
}

1;
