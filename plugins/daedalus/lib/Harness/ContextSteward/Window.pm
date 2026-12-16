package Harness::ContextSteward::Window;
# 컨텍스트 창 크기를 정합니다. 기존 context-steward.pl의 window_size를 그대로 옮겼습니다.
# 우선순위: 환경 변수 CLAUDE_CONTEXT_WINDOW > 1M 표시 모델 > 1M 기본 모델 > 사용량이 20만을 넘으면 1M > 기본 20만
use strict;
use warnings;
use utf8;

use constant SMALL => 200_000;
use constant LARGE => 1_000_000;

sub new { bless {}, shift }

sub size {
    my ($self, $model, $used) = @_;
    return $1 if ($ENV{CLAUDE_CONTEXT_WINDOW} // '') =~ /^(\d+)$/;
    return LARGE if $model =~ /\[1m\]|-1m\b/i;
    return LARGE if $model =~ /^claude-(?:opus|sonnet|fable)-5/;
    return LARGE if $used > SMALL;
    return SMALL;
}

1;
