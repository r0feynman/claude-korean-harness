package Harness::ContextSteward::Usage;
# 트랜스크립트(JSONL)에서 마지막 메인 대화 답변의 토큰 사용량과 모델 이름을 읽습니다.
# 기존 context-steward.pl의 last_usage를 그대로 옮겼습니다.
# 파일 끝에서 최대 3MB만 읽고, 하위 에이전트(isSidechain) 답변은 건너뜁니다.
use strict;
use warnings;
use utf8;
use JSON::PP;

use constant TAIL_BYTES => 3_000_000;

sub new {
    my ($class, %a) = @_;
    return bless { path => $a{path} }, $class;
}

# 돌려주는 값: (토큰 합계, 모델 이름) 또는 빈 목록
# 토큰 합계 = input_tokens + cache_creation_input_tokens + cache_read_input_tokens + output_tokens
sub last_turn {
    my ($self) = @_;
    my $path = $self->{path};
    return unless $path && -f $path;
    my $size = -s $path;
    open my $fh, '<:raw', $path or return;
    my $back = $size < TAIL_BYTES ? $size : TAIL_BYTES;
    seek $fh, $size - $back, 0;
    my $buf = do { local $/; <$fh> };
    close $fh;
    my $json = JSON::PP->new->utf8;
    for my $line (reverse split /\n/, $buf) {
        next unless $line =~ /"usage"/ && $line =~ /"type"\s*:\s*"assistant"/;
        my $e = eval { $json->decode($line) } or next;
        next if $e->{isSidechain};
        my $u = ref $e->{message} eq 'HASH' ? $e->{message}{usage} : undef;
        next unless ref $u eq 'HASH';
        my $t = 0;
        $t += $u->{$_} // 0 for qw(input_tokens cache_creation_input_tokens cache_read_input_tokens output_tokens);
        return ($t, $e->{message}{model} // '') if $t > 0;
    }
    return;
}

1;
