use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Cwd qw(abs_path);
use TestKit;

# 플러그인 설정 workspace_root(CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT)로 프로젝트 폴더 규칙을 켜는 경우를 확인합니다.
# 표시 파일 방식은 t/20-projects-workspace.t가 기존 스크립트와 비교해 확인합니다.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
delete @ENV{qw(CLAUDE_HARNESS_OFF CLAUDE_HARNESS_DISABLE CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT)};

my $plugin = tempdir(CLEANUP => 1);
make_path("$plugin/etc");
{ open my $fh, '>', "$plugin/etc/modules.conf" or die; print $fh "ProjectsWorkspace\n"; close $fh }

my $home = abs_path(new_home());
local $ENV{HOME} = $home;

# 표시 파일이 없는 워크스페이스
my $ws = abs_path(tempdir(CLEANUP => 1));
make_path("$ws/Projects/todo-app/src", "$ws/Projects/blog");
my $outside = abs_path(tempdir(CLEANUP => 1));

sub prompt { run_hook($home, 'UserPromptSubmit', { prompt => 'hi' }, $plugin) }

sub write_to {
    my ($path, $cwd) = @_;
    run_hook($home, 'PreToolUse',
        { tool_name => 'Write', tool_input => { file_path => $path, content => 'x' }, cwd => $cwd }, $plugin);
}

sub bash_in {
    my ($command, $cwd) = @_;
    run_hook($home, 'PreToolUse', { tool_name => 'Bash', tool_input => { command => $command }, cwd => $cwd }, $plugin);
}

# ---- 설정이 없으면 꺼짐 ----
{
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;
    is prompt()->{out}, '', '설정이 없으면 규칙을 넣지 않음';
    is write_to("$ws/memo.md", $ws)->{code}, 0, '설정이 없으면 막지 않음';
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = '   ';
    is write_to("$ws/memo.md", $ws)->{code}, 0, '빈 값이면 막지 않음';
}

# ---- 고른 폴더에서 연 세션 ----
{
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $ws;
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;
    my $r = prompt();
    like $r->{out}, qr/projects-workspace/, '규칙을 넣음';
    like $r->{out}, qr/\Q$ws\E\/Projects\/<kebab-case-name>/, '새 프로젝트 위치는 고른 폴더의 Projects';
    like $r->{out}, qr/todo-app/, '프로젝트 목록을 넣음';

    my $b = write_to("$ws/memo.md", $ws);
    is $b->{code}, 2, 'Projects 바깥 쓰기를 막음';
    like $b->{err}, qr/Projects\/ 바깥/, '막은 이유를 알림';
    is write_to("$ws/Projects/todo-app/a.txt", $ws)->{code}, 0, '프로젝트 안 쓰기는 허용';
    is write_to("$ws/CLAUDE.md", $ws)->{code}, 0, '허용 예외는 그대로 허용';
    is write_to("$outside/x.txt", $ws)->{code}, 0, '워크스페이스 바깥은 막지 않음';
}

# ---- 하위 폴더에서 연 세션 ----
{
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $ws;
    my $sub = "$ws/Projects/todo-app";
    local $ENV{CLAUDE_PROJECT_DIR} = $sub;
    my $r = prompt();
    like $r->{out}, qr/\Q$ws\E\/Projects\/<kebab-case-name>/, '하위 폴더 세션도 고른 폴더 기준 규칙을 넣음';
    like $r->{out}, qr/blog/, '하위 폴더 세션도 전체 프로젝트 목록을 넣음';

    is write_to("$sub/src/main.js", $sub)->{code}, 0, '연 프로젝트 안 쓰기는 허용';
    is write_to("$ws/Projects/blog/post.md", $sub)->{code}, 0, '다른 프로젝트 안 쓰기도 허용';
    is write_to("$ws/memo.md", $sub)->{code}, 2, '워크스페이스 최상위 쓰기는 막음';
    is bash_in('echo hi > ../../memo.md', $sub)->{code}, 2, '상대 경로로 워크스페이스 최상위에 쓰면 막음';
    is bash_in('echo hi > notes.md', $sub)->{code}, 0, '상대 경로로 연 프로젝트 안에 쓰면 허용';
    # $CLAUDE_PROJECT_DIR는 워크스페이스가 아니라 세션을 연 폴더입니다.
    is bash_in('echo hi > "$CLAUDE_PROJECT_DIR/notes.md"', $sub)->{code}, 0, '$CLAUDE_PROJECT_DIR 아래 쓰기는 연 프로젝트 안이라 허용';
    is bash_in('echo hi > $CLAUDE_PROJECT_DIR/../../memo.md', $sub)->{code}, 2, '$CLAUDE_PROJECT_DIR에서 워크스페이스 최상위로 올라가 쓰면 막음';

    # CLAUDE_PROJECT_DIR가 없으면 입력의 cwd로 판단합니다.
    delete local $ENV{CLAUDE_PROJECT_DIR};
    is write_to("$ws/memo.md", "$sub/src")->{code}, 2, 'cwd가 하위 폴더여도 막음';
}

# ---- 고른 폴더 바깥에서 연 세션 ----
{
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $ws;
    local $ENV{CLAUDE_PROJECT_DIR} = $outside;
    is prompt()->{out}, '', '바깥 세션에는 규칙을 넣지 않음';
    is write_to("$ws/memo.md", $outside)->{code}, 0, '바깥 세션은 워크스페이스 안 쓰기도 막지 않음';

    # 이름이 겹치는 형제 폴더(예: /a/ws와 /a/ws2)를 하위 폴더로 착각하지 않습니다.
    my $sibling = "$ws-2";
    make_path($sibling);
    local $ENV{CLAUDE_PROJECT_DIR} = $sibling;
    is write_to("$sibling/memo.md", $sibling)->{code}, 0, '이름만 비슷한 형제 폴더는 바깥으로 봄';
    rmdir $sibling;
}

# ---- 경로 정리 ----
{
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;

    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = "$ws/";
    is write_to("$ws/memo.md", $ws)->{code}, 2, '끝에 / 가 붙어도 같은 폴더로 봄';

    # ~를 펼칩니다.
    my $hws = "$home/work";
    make_path("$hws/Projects");
    {
        local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = '~/work';
        local $ENV{CLAUDE_PROJECT_DIR} = $hws;
        is write_to("$hws/memo.md", $hws)->{code}, 2, '~로 시작하는 설정값을 펼침';
    }

    # 심볼릭 링크를 풉니다.
    my $links = tempdir(CLEANUP => 1);
    symlink $ws, "$links/ws-link" or die "symlink: $!";
    {
        local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = "$links/ws-link";
        is write_to("$ws/memo.md", $ws)->{code}, 2, '설정값이 링크여도 실제 폴더로 비교';
    }
    {
        local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $ws;
        local $ENV{CLAUDE_PROJECT_DIR} = "$links/ws-link/Projects/todo-app";
        is write_to("$ws/memo.md", "$links/ws-link/Projects/todo-app")->{code}, 2, '작업 폴더가 링크여도 실제 폴더로 비교';
        is write_to("$links/ws-link/memo.md", "$links/ws-link/Projects/todo-app")->{code}, 2,
            '작업 폴더가 링크이면 링크 경로로 쓰는 것도 막음';
        is bash_in('echo hi > ../../memo.md', "$links/ws-link/Projects/todo-app")->{code}, 2,
            '링크 경로 cwd에서 상대 경로로 최상위에 쓰면 막음';
    }
    {
        # 설정값이 링크이면, 링크 경로로 쓰는 파일도 같은 워크스페이스로 봅니다.
        local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = "$links/ws-link";
        local $ENV{CLAUDE_PROJECT_DIR} = "$links/ws-link";
        is write_to("$links/ws-link/memo.md", "$links/ws-link")->{code}, 2, '설정값이 링크이면 링크 경로 쓰기도 막음';
        is write_to("$links/ws-link/Projects/todo-app/a.txt", "$links/ws-link")->{code}, 0, '링크 경로라도 프로젝트 안 쓰기는 허용';
        local $ENV{CLAUDE_PROJECT_DIR} = $ws;
        is write_to("$links/ws-link/memo.md", $ws)->{code}, 2, '세션은 실제 경로, 파일은 링크 경로여도 막음';
        is bash_in("cd $links/ws-link && npm init -y", $ws)->{code}, 2, '링크 경로로 cd한 뒤 최상위에서 npm init 하면 막음';
    }

    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = "$ws/missing-dir";
    is write_to("$ws/memo.md", $ws)->{code}, 0, '없는 폴더면 꺼짐';
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = 'relative/path';
    is write_to("$ws/memo.md", $ws)->{code}, 0, '상대 경로 설정값은 받지 않음';
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = '/';
    is write_to("$ws/memo.md", $ws)->{code}, 0, '최상위 폴더 / 는 받지 않음';
}

# ---- 쓸 수 없는 설정값은 알림 ----
{
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;
    for my $bad ('relative/path', "$ws/missing-dir", '/') {
        local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $bad;
        like prompt()->{out}, qr/쓸 수 없어 프로젝트 폴더 규칙이 꺼져/, "쓸 수 없는 설정값을 알림: $bad";
    }
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $ws;
    local $ENV{CLAUDE_PROJECT_DIR} = $outside;
    is prompt()->{out}, '', '설정값이 맞으면 바깥 세션에는 아무것도 넣지 않음';
}

# ---- 표시 파일과 함께 쓸 때 ----
{
    my $marked = abs_path(tempdir(CLEANUP => 1));
    make_path("$marked/.claude", "$marked/Projects");
    open my $fh, '>', "$marked/.claude/projects-workspace" or die; close $fh;
    local $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT} = $ws;
    local $ENV{CLAUDE_PROJECT_DIR} = $marked;
    is write_to("$marked/memo.md", $marked)->{code}, 2, '설정값과 다른 폴더라도 표시 파일이 있으면 켜짐';
    like prompt()->{out}, qr/\Q$marked\E\/Projects\/<kebab-case-name>/, '표시 파일이 있는 폴더를 기준으로 안내';
}

# ---- 플러그인 설정 선언 ----
{
    require JSON::PP;
    open my $fh, '<', "$FindBin::RealBin/../.claude-plugin/plugin.json" or die;
    my $json = JSON::PP->new->decode(do { local $/; <$fh> });
    my $opt = $json->{userConfig}{workspace_root};
    ok $opt, 'plugin.json에 workspace_root 설정이 있음';
    is $opt->{type}, 'directory', '폴더 고르기 형식';
    ok !$opt->{required}, '필수 값이 아님';
    is_deeply [ sort keys %$opt ], [ sort qw(type title description) ], '문서에 있는 키만 씀';
}

done_testing;
