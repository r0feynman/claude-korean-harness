use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use TestKit;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
delete $ENV{$_} for qw(CLAUDE_HARNESS_OFF CLAUDE_HARNESS_DISABLE);

# 이 모듈만 켠 임시 root
my $root = tempdir(CLEANUP => 1);
make_path("$root/etc");
{ open my $fh, '>', "$root/etc/modules.conf" or die; print $fh "EgoLite UserPromptSubmit,PreToolUse,PostToolUse\n"; close $fh }

# 가짜 환경: 운영체제, 홈, PATH, 앱 폴더를 모두 임시 폴더로 바꿉니다.
my $fake = tempdir(CLEANUP => 1);
make_path("$fake/home", "$fake/bin-empty", "$fake/bin-ego", "$fake/apps-empty", "$fake/apps-ego/ego lite.app");
{ open my $fh, '>', "$fake/bin-ego/ego-browser" or die; print $fh "#!/bin/sh\n"; close $fh; chmod 0755, "$fake/bin-ego/ego-browser" }

# status: missing(기본), ready, onboarding, unsupported
sub env_for {
    my ($status) = @_;
    return (
        DAEDALUS_EGO_OS       => $status eq 'unsupported' ? 'linux' : 'darwin',
        DAEDALUS_EGO_HOME     => "$fake/home",
        DAEDALUS_EGO_PATH     => $status eq 'ready' ? "$fake/bin-ego" : "$fake/bin-empty",
        DAEDALUS_EGO_APP_DIRS => $status eq 'onboarding' ? "$fake/apps-empty:$fake/apps-ego" : "$fake/apps-empty",
    );
}
%ENV = (%ENV, env_for('missing'));

my $home = new_home();
my $n = 0;
sub sess { 'ego-' . ++$n }

sub prompt {
    my ($sid, $text) = @_;
    return run_hook($home, 'UserPromptSubmit', { session_id => $sid, prompt => $text }, $root);
}
sub bash_pre {
    my ($sid, $cmd, %extra) = @_;
    return run_hook($home, 'PreToolUse', { session_id => $sid, tool_name => 'Bash', tool_input => { command => $cmd }, %extra }, $root);
}
sub bash_post {
    my ($sid, $cmd) = @_;
    return run_hook($home, 'PostToolUse', { session_id => $sid, tool_name => 'Bash', tool_input => { command => $cmd }, tool_response => { stdout => '' } }, $root);
}
my $Q = 'ego lite를 설치할까요?';
sub answer {
    my ($sid, $label, $header) = @_;
    my $in = answered_input({ $Q => $label }, [ $header // 'ego lite 설치', $Q, [ [ '설치', '' ], [ '설치 안 함', '' ] ] ]);
    return run_hook($home, 'PostToolUse', { session_id => $sid, %$in }, $root);
}

my $INSTALL = '/somewhere/bin/ego-lite-install';

# ---- 키워드 ----
is prompt(sess(), '오늘 날씨 알려 줘')->{out}, '', '키워드가 없으면 출력 없음';
for my $p ('ego로 검색해 줘', 'Ego lite 써 줘', 'EGO 브라우저', 'Ego-browser로 열어', '에고 라이트로 해 줘', '에고라이트') {
    like prompt(sess(), $p)->{out}, qr/\[ego lite\]/, "켜짐: $p";
}
for my $p ('lego 사 줘', 'egoist 뜻', 'ego123 계정', '에고 힘들다', '에고이스트', '에고') {
    is prompt(sess(), $p)->{out}, '', "꺼짐: $p";
}

# ---- 상태별 안내 ----
{
    my $out = prompt(sess(), 'ego로 해 줘')->{out};
    like $out, qr/AskUserQuestion/, 'missing: 질문 안내';
    like $out, qr/ego lite 설치/, 'missing: header';
    like $out, qr/`설치`/, 'missing: 선택지 설치';
    like $out, qr/`설치 안 함`/, 'missing: 선택지 설치 안 함';
    like $out, qr/소스가 공개되지 않은 앱/, 'missing: 위험 - 비공개 소스';
    like $out, qr/격리 표시/, 'missing: 위험 - 격리 표시';
    like $out, qr/sudo/, 'missing: 위험 - sudo';
    like $out, qr/Chrome 데이터 가져오기는 건너뛰기/, 'missing: Chrome 가져오기 건너뛰기 권장';
    like $out, qr/내장 브라우저/, 'missing: 설치 안 함이면 내장 브라우저';
    like $out, qr{`"?(/[^`"]*/bin/ego-lite-install)"?`}, 'missing: 설치 명령은 절대 경로';
    my ($path) = $out =~ m{`"?(/[^`"]*/bin/ego-lite-install)"?`};
    ok defined $path && $path =~ m{^/} && $path !~ m{/\.\./}, '설치 경로가 정규화된 절대 경로';
}
{
    local %ENV = (%ENV, env_for('ready'));
    my $out = prompt(sess(), 'ego로 해 줘')->{out};
    like $out, qr/브라우저 작업은 ego lite로 합니다/, 'ready: 사용 안내';
    like $out, qr/`ego-browser skill`/, 'ready: skill 먼저';
    like $out, qr/`ego-browser nodejs/, 'ready: nodejs heredoc';
    like $out, qr/<<'JS'/, 'ready: 따옴표 붙은 heredoc 태그';
    like $out, qr/: dev-flow task/, 'ready: dev-flow 안내';
    unlike $out, qr/AskUserQuestion/, 'ready: 설치 질문 없음';
    unlike $out, qr{/ego-browser}, 'ready(PATH에 있음): 이름만 씀';
}
# CLI가 ~/.local/bin에만 있고 PATH에는 없으면 안내에 전체 경로를 씁니다.
for my $h ("$fake/home-local", "$fake/home sp") {
    my $cli = "$h/.local/bin/ego-browser";
    make_path("$h/.local/bin");
    { open my $fh, '>', $cli or die; print $fh "#!/bin/sh\n"; close $fh; chmod 0755, $cli }
    my $word = $cli =~ /\s/ ? qq{"$cli"} : $cli;
    {
        local %ENV = (%ENV, env_for('missing'), DAEDALUS_EGO_HOME => $h);
        my $out = prompt(sess(), 'ego로 해 줘')->{out};
        like $out, qr/브라우저 작업은 ego lite로 합니다/, "~/.local/bin만: ready ($h)";
        like $out, qr/`\Q$word\E skill`/, "~/.local/bin만: skill 명령은 전체 경로 ($h)";
        like $out, qr/`\Q$word\E nodejs <<'JS'`/, "~/.local/bin만: nodejs 명령은 전체 경로 ($h)";
        unlike $out, qr/`ego-browser /, "~/.local/bin만: 이름만 쓴 명령 없음 ($h)";
    }
    {
        local %ENV = (%ENV, env_for('missing'), DAEDALUS_EGO_HOME => $h, DAEDALUS_EGO_PATH => "$fake/bin-empty:$h/.local/bin");
        my $out = prompt(sess(), 'ego로 해 줘')->{out};
        like $out, qr/`ego-browser skill`/, "PATH에 ~/.local/bin이 있으면 이름만 씀 ($h)";
        like $out, qr/`ego-browser nodejs <<'JS'`/, "PATH에 ~/.local/bin이 있으면 nodejs도 이름만 ($h)";
    }
}
{
    local %ENV = (%ENV, env_for('onboarding'));
    my $out = prompt(sess(), 'ego로 해 줘')->{out};
    like $out, qr/첫 설정/, 'onboarding: 첫 설정 안내';
    like $out, qr/내장 브라우저/, 'onboarding: 그동안 내장 브라우저';
}
{
    local %ENV = (%ENV, env_for('unsupported'));
    my $out = prompt(sess(), 'ego로 해 줘')->{out};
    like $out, qr/지원하지 않습니다/, 'unsupported: 지원 안 함';
    like $out, qr/macOS/, 'unsupported: macOS만';
    like $out, qr/내장 브라우저/, 'unsupported: 내장 브라우저';
}

# ---- 켜짐 유지 ----
{
    my $s = sess();
    prompt($s, 'ego로 해 줘');
    like prompt($s, '다음 페이지도 열어 줘')->{out}, qr/\[ego lite\]/, '한 번 켜면 다음 요청에도 안내';
    is prompt(sess(), '다음 페이지도 열어 줘')->{out}, '', '다른 세션은 꺼짐';
}

# ---- 설치 승인 ----
{
    my $s = sess();
    prompt($s, 'ego로 해 줘');
    my $r = bash_pre($s, $INSTALL);
    is $r->{code}, 2, '승인 전 설치는 막힘';
    like $r->{err}, qr/AskUserQuestion/, '막힘 이유: 질문 안내';
    like $r->{err}, qr/ego lite 설치/, '막힘 이유: header';

    answer($s, '설치 안 함');
    is bash_pre($s, $INSTALL)->{code}, 2, '설치 안 함이면 계속 막힘';

    answer($s, '설치', '다른 질문');
    is bash_pre($s, $INSTALL)->{code}, 2, '다른 header의 답은 승인이 아님';

    answer($s, '설치');
    is bash_pre($s, $INSTALL)->{code}, 0, '설치 승인 뒤에는 허용';
    is bash_pre($s, $INSTALL)->{code}, 2, '허용하는 순간 승인이 사라짐(실패나 거절로 PostToolUse가 없어도)';

    answer($s, '설치');
    is bash_pre($s, "sh -c '$INSTALL'")->{code}, 0, '승인 뒤 감싼 설치 명령도 허용';
    is bash_pre($s, "sh -c '$INSTALL'")->{code}, 2, '감싼 설치 명령도 승인 한 번에 한 번';

    answer($s, '설치');
    bash_post($s, $INSTALL);
    is bash_pre($s, $INSTALL)->{code}, 2, '설치를 한 번 실행하면 승인이 사라짐';

    answer($s, '설치 (추천)');
    is bash_pre($s, $INSTALL)->{code}, 0, '"(추천)"이 붙어도 승인';
    answer($s, '  설치  ');
    is bash_pre($s, $INSTALL)->{code}, 0, '앞뒤 공백도 승인';
    answer($s, '설치 안 함');
    is bash_pre($s, $INSTALL)->{code}, 2, '나중에 설치 안 함을 고르면 승인 취소';
}
{
    my $s = sess();
    answer($s, '설치');
    is bash_pre($s, $INSTALL)->{code}, 0, '키워드 없이도 승인하면 설치 허용';
    like prompt($s, '계속해 줘')->{out}, qr/\[ego lite\]/, '승인하면 켜짐';
}

# ---- 사용 ----
{
    my $s = sess();
    my $r = bash_pre($s, 'ego-browser skill');
    is $r->{code}, 2, '꺼져 있으면 ego-browser 사용 막힘';
    like $r->{err}, qr/사용자가 ego lite를 요청하지 않았습니다/, '막힘 이유';
    like $r->{err}, qr/앱 내장 브라우저/, '막힘 이유: 내장 브라우저';

    prompt($s, 'ego로 해 줘');
    is bash_pre($s, 'ego-browser skill')->{code}, 0, '켜면 사용 허용';
    is bash_pre($s, "ego-browser nodejs <<'JS'\nconsole.log(1)\nJS")->{code}, 0, 'heredoc 사용 허용';
}

# ---- 관계없는 Bash ----
{
    my $s = sess();
    for my $cmd ('ls -la', 'git status', 'echo ego', 'npm test') {
        is bash_pre($s, $cmd)->{code}, 0, "관계없는 명령은 허용: $cmd";
    }
    is run_hook($home, 'PreToolUse', { session_id => $s, tool_name => 'Read', tool_input => { file_path => '/x' } }, $root)->{code},
        0, 'Bash가 아닌 도구는 허용';
}

# ---- 서브에이전트 ----
{
    my $s = sess();
    my %sub = (agent_id => 'agent-1', agent_type => 'general-purpose');
    is bash_pre($s, 'ego-browser skill', %sub)->{code}, 2, '서브에이전트: 꺼져 있으면 막힘';
    is bash_pre($s, $INSTALL, %sub)->{code}, 2, '서브에이전트: 승인 전 설치 막힘';
    prompt($s, 'ego로 해 줘');
    is bash_pre($s, 'ego-browser skill', %sub)->{code}, 0, '서브에이전트: 켜면 허용';
    answer($s, '설치');
    is bash_pre($s, $INSTALL, %sub)->{code}, 0, '서브에이전트: 승인 뒤 설치 허용';
}

done_testing;
