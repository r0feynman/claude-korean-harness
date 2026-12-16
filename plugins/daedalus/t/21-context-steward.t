use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use JSON::PP;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Cwd qw(abs_path);
use Encode qw(decode_utf8 encode_utf8);
use POSIX ();
use TestKit;
use Harness::ContextSteward::Usage;
use Harness::ContextSteward::Window;
use Harness::ContextSteward::Worklog;

# 기존 context-steward.pl(prompt, precompact, session)과 새 ContextSteward 모듈에 같은 입력을 넣고
# 표준 출력, 오류 출력, 종료 코드가 같은지 비교합니다.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
delete @ENV{qw(CLAUDE_HARNESS_OFF CLAUDE_HARNESS_DISABLE CLAUDE_PROJECT_DIR
               CLAUDE_CONTEXT_HOOK_OFF CLAUDE_CONTEXT_SOFT_PCT CLAUDE_CONTEXT_WINDOW)};

my $LEGACY = "$FindBin::RealBin/legacy/context-steward.pl";
my %ARG = (UserPromptSubmit => 'prompt', PreCompact => 'precompact', SessionStart => 'session');

my $plugin = tempdir(CLEANUP => 1);
make_path("$plugin/etc");
{ open my $fh, '>', "$plugin/etc/modules.conf" or die; print $fh "ContextSteward\n"; close $fh }

my $home = new_home();
local $ENV{HOME} = $home;
my $tmp = tempdir(CLEANUP => 1);

sub spew {
    my ($path, $text, $age_days) = @_;
    (my $d = $path) =~ s{/[^/]+$}{};
    make_path($d) unless -d $d;
    open my $fh, '>:raw', $path or die "$path: $!";
    print {$fh} encode_utf8($text);
    close $fh;
    if (defined $age_days) { my $t = time - $age_days * 86400; utime $t, $t, $path }
}

sub run_legacy {
    my ($cmd, $input) = @_;
    my $io = tempdir(CLEANUP => 1);
    open my $fh, '>:raw', "$io/in" or die;
    print {$fh} JSON::PP->new->utf8->encode($input);
    close $fh;
    my $pid = fork // die "fork: $!";
    if (!$pid) {
        open STDIN,  '<', "$io/in";
        open STDOUT, '>', "$io/out";
        open STDERR, '>', "$io/err";
        exec @$cmd or POSIX::_exit(127);
    }
    waitpid $pid, 0;
    my %r = (code => $? >> 8);
    for my $k (qw(out err)) {
        open my $rh, '<:raw', "$io/$k" or die;
        local $/;
        $r{$k} = decode_utf8(<$rh> // '');
    }
    return \%r;
}

sub same {
    my ($label, $event, $input) = @_;
    my $full = { session_id => 'test-session', %$input };
    my $old = run_legacy([$^X, $LEGACY, $ARG{$event}], $full);
    my $new = run_hook($home, $event, $full, $plugin);
    is $new->{code}, $old->{code}, "종료 코드 같음: $label";
    is $new->{out},  $old->{out},  "표준 출력 같음: $label";
    is $new->{err},  $old->{err},  "오류 출력 같음: $label";
    return $new;
}

# 트랜스크립트 파일을 만듭니다. 항목: [토큰 수, 모델, 하위 에이전트 여부]
my $tn = 0;
sub transcript {
    my (@turns) = @_;
    my $path = "$tmp/transcript-" . ++$tn . ".jsonl";
    my $json = JSON::PP->new->utf8->canonical;
    my $text = '';
    for my $t (@turns) {
        my ($tokens, $model, $side) = @$t;
        $text .= $json->encode({ type => 'user', message => { role => 'user', content => '질문' } }) . "\n";
        $text .= $json->encode({
            type => 'assistant', isSidechain => $side ? JSON::PP::true : JSON::PP::false,
            message => { model => $model, role => 'assistant',
                usage => { input_tokens => 10, cache_creation_input_tokens => 0,
                           cache_read_input_tokens => $tokens - 110, output_tokens => 100 } },
        }) . "\n";
    }
    spew($path, $text);
    return $path;
}

sub prompt_in { my ($tokens, $model, %o) = @_; return { prompt => 'hi', transcript_path => transcript([$tokens, $model // 'claude-sonnet-4-5']), %o } }

# =================== UserPromptSubmit ===================
{
    my $s = { session_id => 'band-a' };
    my $r = same('50% 미만', 'UserPromptSubmit', { %{ prompt_in(50_000) }, %$s });
    is $r->{out}, '', '50% 미만이면 안내 없음';
    $r = same('50%대 첫 안내', 'UserPromptSubmit', { %{ prompt_in(110_000) }, %$s });
    like $r->{out}, qr/약 55% 쓰고 있습니다 \(11만 \/ 20만 토큰\)/, '50%대 첫 안내 문구';
    unlike $r->{out}, qr/자동 압축이 가까워/, '80% 미만이면 긴급 문구 없음';
    is same('같은 구간 재안내 없음', 'UserPromptSubmit', { %{ prompt_in(110_000) }, %$s })->{out}, '', '같은 구간 다시 안내하지 않음';
    is same('같은 구간 58%', 'UserPromptSubmit', { %{ prompt_in(116_000) }, %$s })->{out}, '', '58%도 같은 구간';
    like same('60%대', 'UserPromptSubmit', { %{ prompt_in(130_000) }, %$s })->{out}, qr/약 65%/, '구간이 오르면 다시 안내';
    $r = same('80% 이상', 'UserPromptSubmit', { %{ prompt_in(170_000) }, %$s });
    like $r->{out}, qr/약 85%.*\n- 기본 자동 압축이 가까워졌습니다/s, '80% 이상 긴급 문구';
    is same('80% 재안내 없음', 'UserPromptSubmit', { %{ prompt_in(172_000) }, %$s })->{out}, '', '80%대 다시 안내하지 않음';
    is same('구간이 내려감', 'UserPromptSubmit', { %{ prompt_in(110_000) }, %$s })->{out}, '', '낮은 구간으로 내려가도 안내하지 않음';
    # 압축하면 구간 기록을 지워 다시 50%부터 안내
    is same('압축(일지 없음)', 'SessionStart', { source => 'compact', cwd => $tmp, %$s })->{out}, '', '일지가 없으면 압축 뒤 출력 없음';
    like same('압축 뒤 다시 안내', 'UserPromptSubmit', { %{ prompt_in(110_000) }, %$s })->{out}, qr/약 55%/, '압축 뒤 다시 안내';
}
{
    like same('1M: 5 모델', 'UserPromptSubmit', { %{ prompt_in(600_000, 'claude-opus-5-1') }, session_id => 'm1' })->{out},
        qr/약 60% 쓰고 있습니다 \(60만 \/ 100만 토큰\)/, '5 세대 모델은 1M 창';
    like same('1M: [1m] 표시', 'UserPromptSubmit', { %{ prompt_in(550_000, 'claude-sonnet-4-5[1m]') }, session_id => 'm2' })->{out},
        qr/약 55%.*100만/, '[1m] 표시 모델은 1M 창';
    like same('1M: -1m 표시', 'UserPromptSubmit', { %{ prompt_in(520_000, 'claude-sonnet-4-5-1m') }, session_id => 'm3' })->{out},
        qr/약 52%/, '-1m 표시 모델은 1M 창';
    is same('1M: 20만 초과 사용량', 'UserPromptSubmit', { %{ prompt_in(300_000) }, session_id => 'm4' })->{out},
        '', '사용량이 20만을 넘으면 1M으로 보고 30%라 안내 없음';
    like same('1M: 20만 초과 55%', 'UserPromptSubmit', { %{ prompt_in(550_000) }, session_id => 'm5' })->{out},
        qr/약 55%.*55만 \/ 100만/, '1M 추정 55%';
    {
        local $ENV{CLAUDE_CONTEXT_WINDOW} = 100_000;
        like same('CLAUDE_CONTEXT_WINDOW', 'UserPromptSubmit', { %{ prompt_in(60_000) }, session_id => 'e1' })->{out},
            qr/약 60%.*6만 \/ 10만/, '창 크기 환경 변수';
        local $ENV{CLAUDE_CONTEXT_WINDOW} = 'abc';
        like same('CLAUDE_CONTEXT_WINDOW 잘못된 값', 'UserPromptSubmit', { %{ prompt_in(120_000) }, session_id => 'e2' })->{out},
            qr/약 60%.*20만/, '잘못된 창 크기는 무시';
    }
    {
        local $ENV{CLAUDE_CONTEXT_SOFT_PCT} = 30;
        like same('CLAUDE_CONTEXT_SOFT_PCT', 'UserPromptSubmit', { %{ prompt_in(70_000) }, session_id => 'e3' })->{out},
            qr/약 35%/, '안내 시작 사용률 환경 변수';
        local $ENV{CLAUDE_CONTEXT_SOFT_PCT} = '3x';
        is same('CLAUDE_CONTEXT_SOFT_PCT 잘못된 값', 'UserPromptSubmit', { %{ prompt_in(70_000) }, session_id => 'e4' })->{out},
            '', '잘못된 사용률은 기본 50%';
    }
    {
        local $ENV{CLAUDE_CONTEXT_HOOK_OFF} = 1;
        is same('CLAUDE_CONTEXT_HOOK_OFF 프롬프트', 'UserPromptSubmit', { %{ prompt_in(170_000) }, session_id => 'e5' })->{out}, '', '끄면 안내 없음';
        is same('CLAUDE_CONTEXT_HOOK_OFF 압축', 'PreCompact', { cwd => $tmp })->{out}, '', '끄면 압축 지침 없음';
    }
    my $side = transcript([120_000, 'claude-sonnet-4-5'], [190_000, 'claude-sonnet-4-5', 1]);
    like same('하위 에이전트 답변은 건너뜀', 'UserPromptSubmit', { transcript_path => $side, session_id => 's1' })->{out},
        qr/약 60%/, '마지막 메인 대화 답변의 사용량';
    is same('트랜스크립트 없음', 'UserPromptSubmit', { session_id => 's2' })->{out}, '', '트랜스크립트가 없으면 안내 없음';
    is same('트랜스크립트 파일 없음', 'UserPromptSubmit', { transcript_path => "$tmp/none.jsonl", session_id => 's3' })->{out}, '', '파일이 없으면 안내 없음';
    # 세션 id가 없으면 구간을 기록하지 않아 매번 안내
    for my $n (1, 2) {
        like same("세션 id 없음 $n", 'UserPromptSubmit', { %{ prompt_in(110_000) }, session_id => '' })->{out}, qr/약 55%/, "세션 id가 없으면 매번 안내 ($n)";
    }
}

# =================== PreCompact ===================
my $ws = abs_path(tempdir(CLEANUP => 1));
{
    my $r = same('PreCompact 일지 없음', 'PreCompact', { cwd => $ws, trigger => 'auto' });
    like $r->{out}, qr/요약에는 다음을 반드시 남기세요.*짧게 줄여도 됩니다\.\n\z/s, '압축 지침';
    spew("$ws/Projects/app/WORKLOG.md", "# 작업 일지\n- 목표: 로그인\n", 10);
    $r = same('PreCompact 일지 있음(cwd)', 'PreCompact', { cwd => $ws });
    like $r->{out}, qr/작업 일지 파일: \Q$ws\E\/Projects\/app\/WORKLOG\.md \(요약에 이 경로를 적어 두세요\.\)\n\z/, '일지 경로(나이 제한 없음)';
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;
    same('PreCompact CLAUDE_PROJECT_DIR', 'PreCompact', { cwd => '/' });
}

# =================== SessionStart ===================
{
    my $w = abs_path(tempdir(CLEANUP => 1));
    local $ENV{CLAUDE_PROJECT_DIR} = $w;
    is same('compact 일지 없음', 'SessionStart', { source => 'compact' })->{out}, '', '일지 없으면 출력 없음';
    is same('startup 일지 없음', 'SessionStart', { source => 'startup' })->{out}, '', '새 세션 일지 없음';

    spew("$w/Projects/old-app/WORKLOG.md", "오래된 일지\n", 5);
    spew("$w/Projects/new-app/WORKLOG.md", "# 작업 일지\n- 목표: 결제 기능\n- 다음: 테스트\n", 1);
    spew("$w/Projects/new-app/deep/WORKLOG.md", "깊이 3은 찾지 않음\n", 0);
    spew("$w/.git/WORKLOG.md", "깃 폴더는 찾지 않음\n", 0);
    spew("$w/node_modules/WORKLOG.md", "node_modules는 찾지 않음\n", 0);
    my $r = same('compact 일지 있음', 'SessionStart', { source => 'compact' });
    like $r->{out}, qr/방금 컨텍스트를 압축했습니다.*\n파일: \Q$w\E\/Projects\/new-app\/WORKLOG\.md\n# 작업 일지\n- 목표: 결제 기능\n- 다음: 테스트\n\z/s, '압축 뒤 가장 최근 일지를 다시 넣음';
    $r = same('startup 일지 있음', 'SessionStart', { source => 'startup' });
    like $r->{out}, qr/^\[컨텍스트 관리\] 최근 작업 일지가 있습니다: \Q$w\E\/Projects\/new-app\/WORKLOG\.md \(마지막 수정 \d{4}-\d\d-\d\d \d\d:\d\d\)/, '새 세션 한 줄 안내';
    like same('clear 일지 있음', 'SessionStart', { source => 'clear' })->{out}, qr/최근 작업 일지가 있습니다/, 'clear도 같은 안내';
    is same('resume', 'SessionStart', { source => 'resume' })->{out}, '', 'resume은 출력 없음';

    # 4일 된 일지: startup(3일)에는 없음, compact(7일)에는 있음
    spew("$w/Projects/new-app/WORKLOG.md", "# 4일 전 일지\n", 4);
    unlink "$w/Projects/old-app/WORKLOG.md";
    is same('startup 3일 넘은 일지', 'SessionStart', { source => 'startup' })->{out}, '', '3일 넘으면 새 세션 안내 없음';
    like same('compact 7일 안 일지', 'SessionStart', { source => 'compact' })->{out}, qr/4일 전 일지/, '7일 안이면 압축 뒤 넣음';
    spew("$w/Projects/new-app/WORKLOG.md", "# 8일 전 일지\n", 8);
    is same('compact 7일 넘은 일지', 'SessionStart', { source => 'compact' })->{out}, '', '7일 넘으면 압축 뒤에도 없음';

    # 150줄이 넘는 일지는 끝 150줄만
    spew("$w/Projects/new-app/WORKLOG.md", join('', map { "줄 $_\n" } 1 .. 200), 0);
    $r = same('compact 긴 일지', 'SessionStart', { source => 'compact' });
    like $r->{out}, qr/\(앞부분 50줄 생략\)\n줄 51\n/, '앞부분 생략 안내';
    like $r->{out}, qr/줄 200\n\z/, '끝 줄까지';

    # cwd 기준(CLAUDE_PROJECT_DIR 없음)
    delete local $ENV{CLAUDE_PROJECT_DIR};
    like same('compact cwd 기준', 'SessionStart', { source => 'compact', cwd => $w })->{out}, qr/줄 200/, 'cwd로 작업 폴더를 찾음';
}
# 알려진 차이: 일지 마지막 줄에 줄바꿈이 없으면 새 모듈은 끝에 줄바꿈 하나를 더 붙입니다 (Result가 항상 붙임).
{
    my $w = abs_path(tempdir(CLEANUP => 1));
    spew("$w/WORKLOG.md", "끝 줄바꿈 없음", 0);
    my $in = { session_id => 'test-session', source => 'compact', cwd => $w };
    my $old = run_legacy([$^X, $LEGACY, 'session'], $in);
    my $new = run_hook($home, 'SessionStart', $in, $plugin);
    is $new->{out}, "$old->{out}\n", '줄바꿈 없는 일지: 새 출력 = 기존 출력 + 줄바꿈';
}

# =================== 단위 테스트: 나눈 클래스 ===================
{
    my $p = transcript([50_000, 'm-a'], [90_000, 'm-b'], [150_000, 'm-c', 1]);
    is_deeply [Harness::ContextSteward::Usage->new(path => $p)->last_turn], [90_000, 'm-b'], 'Usage: 마지막 메인 답변';
    is_deeply [Harness::ContextSteward::Usage->new(path => "$tmp/none")->last_turn], [], 'Usage: 파일 없음';

    my $win = Harness::ContextSteward::Window->new;
    is $win->size('claude-sonnet-4-5', 100), 200_000, 'Window: 기본 20만';
    is $win->size('claude-fable-5', 100), 1_000_000, 'Window: 5 세대 1M';
    is $win->size('x[1M]', 100), 1_000_000, 'Window: [1m] 표시(대소문자 무시)';
    is $win->size('x', 200_001), 1_000_000, 'Window: 사용량이 20만 초과면 1M';
    local $ENV{CLAUDE_CONTEXT_WINDOW} = 500_000;
    is $win->size('claude-opus-5', 100), 500_000, 'Window: 환경 변수가 우선';

    my $d = abs_path(tempdir(CLEANUP => 1));
    my $wl = Harness::ContextSteward::Worklog->new(root => $d);
    is $wl->latest, undef, 'Worklog: 없음';
    spew("$d/a/WORKLOG.md", "a\n", 2);
    spew("$d/b/WORKLOG.md", "b\n", 1);
    is $wl->latest, "$d/b/WORKLOG.md", 'Worklog: 가장 최근';
    is $wl->latest(0.5), undef, 'Worklog: 나이 제한';
    is(Harness::ContextSteward::Worklog->new(root => "$d/none")->latest, undef, 'Worklog: 폴더 없음');
    spew("$d/b/WORKLOG.md", join('', map { "$_\n" } 1 .. 5), 0);
    is_deeply [$wl->tail("$d/b/WORKLOG.md", 3)], [2, "3\n", "4\n", "5\n"], 'Worklog: 끝 줄과 생략 수';
}

done_testing;
