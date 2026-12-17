package Harness::DevFlow::Protocol;
# dev-flow가 Claude와 주고받는 약속(질문 제목, 선택지, 신호 명령)을 한곳에 모았습니다.
# 문구를 바꾸려면 이 파일만 고치면 되고, 단계 클래스와 안내문이 모두 이 값을 씁니다.
use strict;
use warnings;
use utf8;
use Exporter 'import';

our @EXPORT_OK = qw(
    CONFIRM_HEADER CONFIRM_YES CONFIRM_NO END_HEADER END_YES END_MORE END_FORCE
    ASSUME_HEADER ASSUME_YES ASSUME_NO RECOMMEND_MARK PLAN_HEADER PLAN_YES PLAN_NO
    AGENT_HEADER AGENT_WAIT CANCEL_HEADER CANCEL_KEEP CANCEL_STOP
    parse_signal looks_like_signal is_mutating_tool
);
our %EXPORT_TAGS = (all => \@EXPORT_OK);

use constant {
    CONFIRM_HEADER => '이해 확인',
    CONFIRM_YES    => '맞아요',
    CONFIRM_NO     => '고칠 부분 있어요',
    END_HEADER     => '인터뷰 종료',
    END_YES        => '마치기',
    END_MORE       => '더 물어보기',
    END_FORCE      => '모호한 채로 마치기',
    ASSUME_HEADER  => '가정 확인',
    ASSUME_YES     => '모두 맞아',
    ASSUME_NO      => '고칠 가정 있어요',
    RECOMMEND_MARK => '(추천)',
    PLAN_HEADER    => '계획 승인',
    PLAN_YES       => '승인',
    PLAN_NO        => '고칠 부분 있어요',
    AGENT_HEADER   => '에이전트 추가',
    AGENT_WAIT     => '기다리기',
    CANCEL_HEADER  => '흐름 취소',
    CANCEL_KEEP    => '계속하기',
    CANCEL_STOP    => '그만두기',
};

# 상태를 바꾸지 않는 도구는 막지 않습니다. 여기 있는 도구와, 읽기 전용이 아닌 Bash만 "바꾸는 도구"입니다.
my %MUTATING = map { $_ => 1 } qw(Write Edit MultiEdit NotebookEdit Agent Task EnterWorktree);
# 파일을 바꾸지 못하는 에이전트입니다. 조사와 탐색은 어느 단계에서든 허용합니다.
my %READ_ONLY_AGENT = map { $_ => 1 } qw(web-fetch Explore Plan claude-code-guide);

sub is_mutating_tool {
    my ($ctx, $bash) = @_;
    my $t = $ctx->tool_name;
    if ($t eq 'Agent' || $t eq 'Task') {
        return $READ_ONLY_AGENT{ $ctx->tool_input->{subagent_type} // '' } ? 0 : 1;
    }
    return 1 if $MUTATING{$t};
    return !$bash->is_read_only($ctx->bash_command) if $t eq 'Bash';
    return 0;
}

# 명령이 신호처럼 `: dev-flow`로 시작하는지 봅니다. 다른 명령이 붙었는지는 보지 않습니다.
sub looks_like_signal {
    my ($cmd) = @_;
    return defined $cmd && $cmd =~ /^\s*:\s+dev-flow\b/ ? 1 : 0;
}

# 신호 뒤나 안에 다른 명령을 붙일 수 있는지 봅니다. 명령을 왼쪽부터 읽으며 따옴표 상태를 따라갑니다.
#   작은따옴표 안: 셸이 아무것도 해석하지 않으므로 모든 글자를 허용합니다.
#   큰따옴표 안: 셸이 실행하는 백틱과 `$(`만 막습니다. `\"`처럼 역슬래시 뒤 글자는 이스케이프로 건너뜁니다.
#   따옴표 바깥: `; & | < >`, 백틱, `$(`를 막습니다. 역슬래시 뒤 글자는 이스케이프로 건너뜁니다(`\'`는 따옴표가 아님).
#   어디서든 줄바꿈과 닫히지 않은 따옴표는 막습니다. 앞뒤 공백과 줄바꿈은 무시합니다.
sub _has_shell_syntax {
    my ($cmd) = @_;
    (my $body = $cmd) =~ s/^\s+|\s+\z//g;
    return 1 if $body =~ /[\n\r]/;
    my $quote = '';    # '', "'", '"'
    my @c = split //, $body;
    for (my $i = 0; $i < @c; $i++) {
        my $ch = $c[$i];
        if ($quote eq "'") { $quote = '' if $ch eq "'"; next }
        if ($ch eq '\\') { $i++; next }
        return 1 if $ch eq '`' || ($ch eq '$' && ($c[$i + 1] // '') eq '(');
        if ($quote eq '"') { $quote = '' if $ch eq '"'; next }
        if ($ch eq "'" || $ch eq '"') { $quote = $ch; next }
        return 1 if $ch =~ /[;&|<>]/;
    }
    return length $quote ? 1 : 0;
}

# 신호 명령: Bash로 `: dev-flow <동작> [인자]`를 실행합니다. `:`는 아무 일도 하지 않는 셸 명령이라 안전합니다.
# 명령 전체가 신호 한 줄일 때만 신호로 읽습니다. 다른 명령이 붙어 있으면 빈 목록입니다.
# 돌려주는 값: (동작, 인자) 또는 빈 목록
sub parse_signal {
    my ($cmd) = @_;
    return () unless looks_like_signal($cmd) && !_has_shell_syntax($cmd);
    return () unless $cmd =~ /^\s*:\s+dev-flow\s+([a-z]+)\b\s*(.*?)\s*$/s;
    my ($act, $arg) = ($1, $2);
    $arg =~ s/^(['"])([^'"]*)\1$/$2/s;    # 인자 전체를 감싼 따옴표만 벗깁니다.
    return ($act, $arg);
}

1;
