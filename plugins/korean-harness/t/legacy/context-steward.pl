#!/usr/bin/perl
# context-steward: 컨텍스트가 길어져도 작업 맥락을 잃지 않게 돕는 훅 모음
#
# 사용법 (settings.json 의 command 에서 첫 인자로 이벤트를 넘깁니다)
#   prompt      UserPromptSubmit: 사용량이 50% 이상이고 새 구간(50/60/70/80/90%)에 들어서면,
#               "작업 단계가 끝난 지점에서 작업 일지를 갱신하고 압축이나 새 세션을 권하라"는 지침을 넣습니다.
#               단계 중간이면 아무 말도 하지 말라고 함께 지시하므로, 작업 도중에 끊지 않습니다.
#   precompact  PreCompact: 압축 요약에 반드시 남길 항목을 지시합니다 (stdout이 압축 지침에 덧붙습니다).
#   session     SessionStart: 압축 직후에는 가장 최근 작업 일지(WORKLOG.md)를 다시 넣고,
#               새 세션에서는 최근 작업 일지가 있다는 사실만 한 줄로 알립니다.
#
# 설정 (환경 변수)
#   CLAUDE_CONTEXT_WINDOW=1000000   컨텍스트 창 크기를 직접 지정합니다. 없으면 모델 이름과 사용량으로 추정합니다.
#   CLAUDE_CONTEXT_SOFT_PCT=50      안내를 시작할 사용률(%)입니다.
#   CLAUDE_CONTEXT_HOOK_OFF=1       모두 끕니다.
# 오류가 나면 아무것도 하지 않고 조용히 끝납니다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use File::Path qw(make_path);
use File::Find;

exit 0 if $ENV{CLAUDE_CONTEXT_HOOK_OFF};
binmode STDOUT, ':encoding(UTF-8)';

my $EVENT     = shift @ARGV // '';
my $STATE_DIR = "$ENV{HOME}/.claude/context-steward/state";
my $SOFT_PCT  = ($ENV{CLAUDE_CONTEXT_SOFT_PCT} // '') =~ /^(\d+)$/ ? $1 : 50;

eval { main(); 1 };
exit 0;

sub main {
    my $raw = do { local $/; <STDIN> };
    my $in  = (defined $raw && length $raw) ? JSON::PP->new->utf8->decode($raw) : {};
    my $sid = $in->{session_id} // '';
    $sid =~ s/[^A-Za-z0-9_-]//g;

    if    ($EVENT eq 'prompt')     { on_prompt($in, $sid) }
    elsif ($EVENT eq 'precompact') { on_precompact($in) }
    elsif ($EVENT eq 'session')    { on_session($in, $sid) }
}

# ---------- UserPromptSubmit ----------
sub on_prompt {
    my ($in, $sid) = @_;
    my ($used, $model) = last_usage($in->{transcript_path});
    return unless $used;
    my $win = window_size($model, $used);
    my $pct = int($used * 100 / $win);
    return if $pct < $SOFT_PCT;

    # 같은 구간에서는 한 번만 안내합니다 (50, 60, 70, 80, 90%).
    my $band = int($pct / 10) * 10;
    my $state = $sid ne '' ? "$STATE_DIR/$sid.band" : undef;
    my $last = 0;
    if ($state && open my $fh, '<', $state) { $last = (<$fh> // 0) + 0; close $fh }
    return if $band <= $last;
    if ($state) {
        make_path($STATE_DIR) unless -d $STATE_DIR;
        if (open my $fh, '>', $state) { print $fh "$band\n"; close $fh }
    }

    my $usedk = sprintf '%d만', int($used / 10000 + 0.5);
    my $wink  = sprintf '%d만', int($win / 10000 + 0.5);
    my $urgent = $pct >= 80
        ? "\n- 기본 자동 압축이 가까워졌습니다. 이번 요청 안에서 단계가 끝나는 지점이 오면 작업 일지를 꼭 먼저 갱신합니다."
        : '';
    print <<"EOF";
[컨텍스트 관리] 현재 컨텍스트를 약 $pct% 쓰고 있습니다 ($usedk / $wink 토큰).
- 이번 요청을 처리한 뒤, 지금이 작업의 한 단계가 끝난 지점이면(테스트 통과, 커밋, 하위 작업 완료, 주제 전환) 다음을 합니다.
  1. 진행 중인 프로젝트 폴더의 WORKLOG.md를 갱신합니다: 목표, 내린 결정과 이유, 현재 상태, 바꾼 파일 경로, 다음 할 일, 남은 질문.
  2. 답변 끝에 한 문장으로 권합니다: 같은 작업을 이어가면 /compact, 다른 작업으로 넘어가면 새 세션.
- 작업 단계 중간이면 압축 이야기를 꺼내지 말고 하던 일을 계속합니다.
- 사용자가 압축이나 새 세션을 원하지 않는다고 했다면 다시 권하지 않습니다.$urgent
EOF
}

# ---------- PreCompact ----------
sub on_precompact {
    my ($in) = @_;
    my $log = latest_worklog($ENV{CLAUDE_PROJECT_DIR} || $in->{cwd});
    my $logline = $log ? "\n작업 일지 파일: $log (요약에 이 경로를 적어 두세요.)" : '';
    print <<"EOF";
요약에는 다음을 반드시 남기세요. 이후 작업이 이 요약만 보고 이어집니다.
1. 사용자의 최종 목표와 지금 처리 중인 요청
2. 내린 결정과 그 이유, 사용자가 정한 선호와 규칙
3. 진행 상태: 끝난 것, 진행 중인 것, 남은 것
4. 만들거나 바꾼 파일의 전체 경로
5. 바로 다음에 할 구체적인 단계
6. 사용자의 답을 기다리는 질문
도구 출력 원문과 이미 끝난 탐색 과정은 짧게 줄여도 됩니다.$logline
EOF
}

# ---------- SessionStart ----------
sub on_session {
    my ($in, $sid) = @_;
    my $source = $in->{source} // '';
    my $root   = $ENV{CLAUDE_PROJECT_DIR} || $in->{cwd};

    if ($source eq 'compact') {
        unlink "$STATE_DIR/$sid.band" if $sid ne '';   # 압축 뒤에는 다시 50%부터 안내
        my $log = latest_worklog($root, 7);
        return unless $log;
        my @lines;
        if (open my $fh, '<:encoding(UTF-8)', $log) { @lines = <$fh>; close $fh }
        my $note = '';
        if (@lines > 150) { $note = "(앞부분 " . (@lines - 150) . "줄 생략)\n"; @lines = @lines[-150 .. -1] }
        print "[컨텍스트 관리] 방금 컨텍스트를 압축했습니다. 아래 작업 일지로 맥락을 이어가세요.\n파일: $log\n$note", @lines;
        return;
    }
    if ($source eq 'startup' || $source eq 'clear') {
        my $log = latest_worklog($root, 3);
        return unless $log;
        my @t = localtime((stat $log)[9]);
        my $when = sprintf '%d-%02d-%02d %02d:%02d', $t[5] + 1900, $t[4] + 1, @t[3, 2, 1];
        print "[컨텍스트 관리] 최근 작업 일지가 있습니다: $log (마지막 수정 $when). 사용자가 이 작업을 이어가려 하면 먼저 이 파일을 읽으세요.\n";
    }
}

# ---------- 도우미 ----------
# 트랜스크립트에서 마지막 메인 대화 답변의 토큰 사용량을 읽습니다.
sub last_usage {
    my ($path) = @_;
    return unless $path && -f $path;
    my $size = -s $path;
    open my $fh, '<:raw', $path or return;
    my $back = $size < 3_000_000 ? $size : 3_000_000;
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

# 컨텍스트 창 크기: 환경 변수 > 1M 표시 모델 > 사용량이 20만을 넘으면 1M > 기본 20만
sub window_size {
    my ($model, $used) = @_;
    return $1 if ($ENV{CLAUDE_CONTEXT_WINDOW} // '') =~ /^(\d+)$/;
    return 1_000_000 if $model =~ /\[1m\]|-1m\b/i;
    return 1_000_000 if $model =~ /^claude-(?:opus|sonnet|fable)-5/;
    return 1_000_000 if $used > 200_000;
    return 200_000;
}

# 작업 폴더 아래(깊이 3)에서 가장 최근에 고친 WORKLOG.md를 찾습니다.
sub latest_worklog {
    my ($root, $days) = @_;
    return unless $root && -d $root;
    my ($best, $mtime) = (undef, 0);
    my $depth0 = ($root =~ tr{/}{});
    find({
        no_chdir => 1,
        wanted   => sub {
            my $p = $File::Find::name;
            if (-d $p) {
                my $d = ($p =~ tr{/}{}) - $depth0;
                $File::Find::prune = 1 if $d >= 3 || $p =~ m{/(?:\.git|node_modules|\.venv)$};
                return;
            }
            return unless $p =~ m{/WORKLOG\.md$};
            my $m = (stat $p)[9];
            ($best, $mtime) = ($p, $m) if $m > $mtime;
        },
    }, $root);
    return unless $best;
    return if defined $days && time - $mtime > $days * 86400;
    return $best;
}
