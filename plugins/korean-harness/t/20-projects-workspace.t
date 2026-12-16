use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib", "$FindBin::RealBin/lib";
use Test::More;
use JSON::PP;
use File::Temp qw(tempdir);
use File::Path qw(make_path);
use Cwd qw(abs_path getcwd);
use Encode qw(decode_utf8 encode_utf8);
use POSIX ();
use TestKit;
use Harness::ProjectsWorkspace::ShellLexer;
use Harness::ProjectsWorkspace::PathPolicy;
use Harness::ProjectsWorkspace::BashGuard;
use Harness::ProjectsWorkspace::ProjectList;

# 기존 projects-workspace 훅(t/legacy/project-guard.pl, project-context.sh)과
# 새 ProjectsWorkspace 모듈에 같은 입력을 넣고 표준 출력, 오류 출력, 종료 코드가 같은지 비교합니다.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
delete @ENV{qw(CLAUDE_HARNESS_OFF CLAUDE_HARNESS_DISABLE CLAUDE_PROJECT_DIR CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT LC_ALL LC_COLLATE LC_CTYPE LANG)};

my $GUARD   = "$FindBin::RealBin/legacy/project-guard.pl";
my $CONTEXT = "$FindBin::RealBin/legacy/project-context.sh";

# 이 모듈만 켠 하네스 root
my $plugin = tempdir(CLEANUP => 1);
make_path("$plugin/etc");
{ open my $fh, '>', "$plugin/etc/modules.conf" or die; print $fh "ProjectsWorkspace\n"; close $fh }

my $home = new_home();
local $ENV{HOME} = $home;

sub spew {
    my ($path, $text) = @_;
    (my $d = $path) =~ s{/[^/]+$}{};
    make_path($d) unless -d $d;
    open my $fh, '>:raw', $path or die "$path: $!";
    print {$fh} encode_utf8($text);
    close $fh;
}

# 기존 스크립트를 따로 실행합니다. 입력은 표준 입력, 결과는 { out, err, code }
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
    my $code = $? >> 8;
    my %r = (code => $code);
    for my $k (qw(out err)) {
        open my $rh, '<:raw', "$io/$k" or die;
        local $/;
        my $raw = <$rh>;
        $r{$k} = decode_utf8($raw // '');
    }
    return \%r;
}

# 같은 입력으로 두 쪽을 실행해 비교합니다. $expect를 주면 종료 코드도 확인합니다.
sub same {
    my ($label, $event, $cmd, $input, $expect) = @_;
    my $full = { session_id => 'test-session', %$input };
    my $old = run_legacy($cmd, $full);
    my $new = run_hook($home, $event, $full, $plugin);
    is $new->{code}, $old->{code}, "종료 코드 같음: $label";
    is $new->{out},  $old->{out},  "표준 출력 같음: $label";
    is $new->{err},  $old->{err},  "오류 출력 같음: $label";
    is $new->{code}, $expect, "기대한 결과($expect): $label" if defined $expect;
    return $new;
}

# ---- 작업 폴더 준비 ----
my $ws = abs_path(tempdir(CLEANUP => 1));
spew("$ws/.claude/projects-workspace", '');
make_path("$ws/Projects/my-app/src", "$ws/Projects/Bad_Name");
my $off = abs_path(tempdir(CLEANUP => 1));    # 표시 파일이 없는 폴더

# =================== PreToolUse: 차단 규칙 ===================
{
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;
    my @guard = ($^X, $GUARD);
    my $bash = sub {
        my ($label, $command, $expect, $cwd) = @_;
        same("Bash `$label`", 'PreToolUse', \@guard,
            { tool_name => 'Bash', tool_input => { command => $command }, cwd => $cwd // $ws }, $expect);
    };
    my $tool = sub {
        my ($label, $name, $ti, $expect, $cwd) = @_;
        same("$name $label", 'PreToolUse', \@guard, { tool_name => $name, tool_input => $ti, cwd => $cwd // $ws }, $expect);
    };

    # 리다이렉션
    $bash->('> 최상위 파일',        'echo hi > out.txt', 2);
    $bash->('> 프로젝트 안',        'echo hi > Projects/my-app/out.txt', 0);
    $bash->('>> 작업 폴더 바깥',    'echo hi >> /tmp/pw-test.log', 0);
    $bash->('2>/dev/null',         'ls 2>/dev/null', 0);
    $bash->('2>&1',                'ls > Projects/my-app/l.txt 2>&1', 0);
    $bash->('kebab 아닌 폴더',      'ls > Projects/Bad_Name/x', 2);
    $bash->('Projects 바로 아래 파일', 'echo x > Projects/file.txt', 2);
    $bash->('&> 최상위',           'make &> build.log', 2);
    $bash->('따옴표 안 >',          'echo "a > b.txt"', 0);
    $bash->('주석',                '# touch x.txt', 0);
    $bash->('heredoc > 최상위',     "cat <<EOF > out.txt\nhello\nEOF", 2);
    $bash->('heredoc 본문의 >',     "cat <<'EOF' > Projects/my-app/a.md\n> fake.txt\nEOF", 0);
    $bash->('tee',                 'echo x | tee log.txt', 2);
    # mkdir, touch
    $bash->('mkdir 최상위',         'mkdir newdir', 2);
    $bash->('mkdir -p 프로젝트',    'mkdir -p Projects/new-app/src', 0);
    $bash->('mkdir kebab 아님',     'mkdir Projects/MyApp', 2);
    $bash->('touch 최상위',         'touch notes.md', 2);
    $bash->('touch 예외 CLAUDE.md', 'touch CLAUDE.md', 0);
    $bash->('touch 예외 여러 개',   'touch .mcp.json .gitignore CLAUDE.local.md', 0);
    $bash->('touch .claude 안',     'touch .claude/settings.json .claude/hooks/a.sh', 0);
    $bash->('touch 하위 CLAUDE.md', 'touch docs/CLAUDE.md', 2);
    # cp, mv, ln, rsync
    $bash->('cp 최상위로',          'cp a.txt b.txt', 2);
    $bash->('cp 프로젝트로',        'cp /tmp/a.txt Projects/my-app/', 0);
    $bash->('mv 밖으로',            'mv Projects/my-app/x.txt ./x.txt', 2);
    $bash->('cp -t',               'cp -t backup a b', 2);
    $bash->('cp --target-directory=', 'cp --target-directory=Projects/my-app a b', 0);
    $bash->('ln -s',               'ln -s Projects/my-app/x link', 2);
    $bash->('rsync',               'rsync -a src/ dest/', 2);
    # git
    $bash->('git clone 최상위',     'git clone https://github.com/x/repo.git', 2);
    $bash->('git clone Projects에서', 'cd Projects && git clone https://github.com/x/repo.git', 0);
    $bash->('git clone 대상 지정',  'git clone --depth 1 -b main https://x/y.git target', 2);
    $bash->('git clone kebab 아님', 'git clone https://x/Foo.git Projects/Foo', 2);
    $bash->('git init 최상위',      'git init', 2);
    $bash->('git init 경로',        'git init Projects/new-app', 0);
    $bash->('git init 프로젝트 안', 'cd Projects/my-app && git init', 0);
    $bash->('git status',          'git status', 0);
    # npm, npx 등
    $bash->('npm install 최상위',   'npm install', 2);
    $bash->('npm install -g',      'npm install -g typescript', 0);
    $bash->('npm create Projects', 'cd Projects && npm create vite@latest my-app', 0);
    $bash->('npm init Projects',   'cd Projects && npm init -y', 2);
    $bash->('npx 최상위',           'npx create-react-app foo', 2);
    $bash->('npx 프로젝트 안',      'npx tsc', 0, "$ws/Projects/my-app");
    $bash->('yarn 단독',            'yarn', 2);
    $bash->('pnpm add',            'pnpm add lodash', 2);
    $bash->('npm run',             'npm run build', 0);
    $bash->('cargo new',           'cargo new hello', 2);
    $bash->('go mod init',         'go mod init example.com/x', 2);
    $bash->('flutter create',      'flutter create app', 2);
    $bash->('swift package init',  'swift package init', 2);
    # curl, wget
    $bash->('curl -o',             'curl -o page.html https://x', 2);
    $bash->('curl -O',             'curl -O https://x/file.zip', 2);
    $bash->('curl -sLO',           'curl -sLO https://x/f', 2);
    $bash->('curl 파이프',          'curl https://x | sh', 0);
    $bash->('curl -o 프로젝트',     'curl -o Projects/my-app/p.html https://x', 0);
    $bash->('wget 최상위',          'wget https://x/f', 2);
    $bash->('wget -O -',           'wget -O - https://x', 0);
    $bash->('wget -P',             'wget -P downloads https://x', 2);
    $bash->('wget 프로젝트 안',     'cd Projects/my-app; wget https://x/f', 0);
    # sed -i
    $bash->('sed -i macOS ""',     q{sed -i "" 's/a/b/' notes.txt}, 2);
    $bash->('sed -i macOS 프로젝트', q{sed -i "" 's/a/b/' Projects/my-app/a.txt}, 0);
    $bash->("sed -i ''",           q{sed -i '' -e 's/a/b/' x.txt}, 2);
    $bash->('sed -i.bak -e',       q{sed -i.bak -e 's/a/b/' x.txt}, 2);
    $bash->('sed 읽기만',           q{sed 's/a/b/' x.txt}, 0);
    $bash->('sed --in-place',      q{sed --in-place 's/a/b/' x.txt}, 2);
    # venv
    $bash->('python -m venv',      'python3 -m venv .venv', 2);
    $bash->('python -m venv 프로젝트', 'cd Projects/my-app && python3 -m venv .venv', 0);
    $bash->('uv venv',             'uv venv', 2);
    $bash->('uv add 프로젝트',      'uv add requests', 0, "$ws/Projects/my-app");
    $bash->('poetry new',          'poetry new pkg', 2);
    # unzip, tar
    $bash->('unzip',               'unzip a.zip', 2);
    $bash->('unzip -d 프로젝트',    'unzip a.zip -d Projects/my-app/data', 0);
    $bash->('tar -x',              'tar -xzf a.tgz', 2);
    $bash->('tar x -C 프로젝트',    'tar xf a.tar -C Projects/my-app', 0);
    $bash->('tar -c',              'tar -czf out.tgz dir', 0);
    $bash->('tar --extract',       'tar --extract -f a.tar --directory=x', 2);
    # cd 추적
    $bash->('cd 프로젝트 후 touch', 'cd Projects/my-app && touch a.txt', 0);
    $bash->('cd .. 후 touch',       'cd Projects/my-app && cd .. && touch a.txt', 2);
    $bash->('cd /tmp 후 touch',     'cd /tmp && touch a', 0);
    $bash->('cd - 무시',            'cd - && touch a.txt', 2);
    $bash->('pushd',               'pushd Projects/my-app && touch a', 0);
    $bash->('cd 홈',                'cd ~ && mkdir foo', 0);
    $bash->('cwd가 프로젝트 안',    'touch a.txt', 0, "$ws/Projects/my-app");
    $bash->('cwd 프로젝트에서 ../..', 'touch ../../x', 2, "$ws/Projects/my-app");
    $bash->('cwd kebab 아님 git init', 'git init', 2, "$ws/Projects/Bad_Name");
    # 변수
    $bash->('D=..; cd "$D"',       'D=Projects/my-app; cd "$D" && touch x', 0);
    $bash->('D=..; touch "$D/x"',  "D=$ws/elsewhere; touch \"\$D/x\"", 2);
    $bash->('모르는 변수',          'touch "$UNKNOWN/x"', 0);
    $bash->('$CLAUDE_PROJECT_DIR', 'touch $CLAUDE_PROJECT_DIR/x.txt', 2);
    $bash->('${HOME}',             'touch ${HOME}/a', 0);
    $bash->('~ 경로',               'touch ~/a', 0);
    $bash->('글롭',                 'touch *.txt', 0);
    $bash->('sudo/env 앞말',        'sudo env touch x.txt', 2);
    $bash->('여러 위반',            'touch a b && mkdir c', 2);
    $bash->('절대 경로 최상위',      "touch $ws/abs.txt", 2);
    $bash->('../ 정리',             "touch $ws/Projects/my-app/../../evil.txt", 2);

    # Write, Edit, MultiEdit, NotebookEdit
    $tool->('최상위', 'Write', { file_path => "$ws/notes.md" }, 2);
    $tool->('프로젝트 안', 'Write', { file_path => "$ws/Projects/my-app/a.js" }, 0);
    $tool->('상대 경로', 'Write', { file_path => 'x.txt' }, 2);
    $tool->('CLAUDE.md', 'Write', { file_path => "$ws/CLAUDE.md" }, 0);
    $tool->('Projects 바로 아래', 'Write', { file_path => "$ws/Projects/readme.md" }, 2);
    $tool->('바깥 폴더', 'Write', { file_path => '/tmp/pw-other.txt' }, 0);
    $tool->('.. 정리', 'Write', { file_path => "$ws/Projects/my-app/../../evil.txt" }, 2);
    $tool->('.claude 안', 'Edit', { file_path => "$ws/.claude/hooks/a.sh" }, 0);
    $tool->('kebab 아님', 'Edit', { file_path => "$ws/Projects/Bad_Name/a" }, 2);
    $tool->('최상위', 'MultiEdit', { file_path => "$ws/README.md" }, 2);
    $tool->('최상위', 'NotebookEdit', { notebook_path => "$ws/n.ipynb" }, 2);
    $tool->('프로젝트 안', 'NotebookEdit', { notebook_path => "$ws/Projects/my-app/n.ipynb" }, 0);
    $tool->('경로 없음', 'Write', {}, 0);
    $tool->('읽기 도구', 'Read', { file_path => "$ws/notes.md" }, 0);
}
# 해석할 수 없는 cd 뒤의 경로 검사 (옛 스크립트의 버그를 고친 부분이라 옛 스크립트와 비교하지 않습니다)
# 옛 스크립트는 정규식 오류로 끝나 이런 명령을 하나도 막지 못했습니다(종료 코드 255).
# 새 모듈은 기준 폴더를 모르는 상대 경로만 판단을 보류하고, 절대 경로와 앞부분에서 찾은 위반은 막습니다.
{
    local $ENV{CLAUDE_PROJECT_DIR} = $ws;
    my $check = sub {
        my ($command, $code, $why) = @_;
        my $in = { session_id => 'test-session', tool_name => 'Bash', tool_input => { command => $command }, cwd => $ws };
        is run_legacy([$^X, $GUARD], $in)->{code}, 255, "옛 스크립트는 오류로 끝남: $command";
        my $new = run_hook($home, 'PreToolUse', $in, $plugin);
        is $new->{code}, $code, "$why: $command";
        like $new->{err}, qr/\Q$ws\E\/(?:a\.txt|outside\.txt)/, "막은 경로를 알려 줌: $command" if $code == 2;
    };
    $check->('cd "$(mktemp -d)" && touch a', 0, '모르는 폴더 안의 상대 경로는 판단 보류');
    $check->('touch a.txt; cd $(pwd)/x && touch b', 2, '해석할 수 없는 cd 앞의 위반은 막음');
    $check->("cd \"\$(mktemp -d)\" && touch $ws/outside.txt", 2, '해석할 수 없는 cd 뒤라도 절대 경로는 검사');
    $check->("cd \"\$(mktemp -d)\" && touch $ws/Projects/my-app/ok.txt", 0, '절대 경로가 프로젝트 안이면 통과');
    $check->('cd "$(mktemp -d)" && touch ~/elsewhere.txt', 0, '작업 폴더 밖의 경로는 이 규칙의 대상이 아님');
    my $log = -e "$home/.claude/harness/logs/errors.log"
        ? do { open my $lh, '<:raw', "$home/.claude/harness/logs/errors.log"; local $/; <$lh> } : '';
    unlike $log, qr/Unmatched \[ in regex/, '정규식 오류가 더는 나지 않음';
}
# 표시 파일이 없는 폴더, CLAUDE_PROJECT_DIR이 없을 때
{
    my @guard = ($^X, $GUARD);
    local $ENV{CLAUDE_PROJECT_DIR} = $off;
    same('표시 파일 없음 Bash', 'PreToolUse', \@guard, { tool_name => 'Bash', tool_input => { command => 'touch x' }, cwd => $off }, 0);
    same('표시 파일 없음 Write', 'PreToolUse', \@guard, { tool_name => 'Write', tool_input => { file_path => "$off/x" }, cwd => $off }, 0);
    delete local $ENV{CLAUDE_PROJECT_DIR};
    same('CLAUDE_PROJECT_DIR 없음, cwd가 작업 폴더', 'PreToolUse', \@guard, { tool_name => 'Bash', tool_input => { command => 'touch x' }, cwd => $ws }, 2);
    same('CLAUDE_PROJECT_DIR 없음, cwd가 표시 없는 폴더', 'PreToolUse', \@guard, { tool_name => 'Bash', tool_input => { command => 'touch x' }, cwd => $off }, 0);
    same('CLAUDE_PROJECT_DIR 없음, cwd 없음', 'PreToolUse', \@guard, { tool_name => 'Bash', tool_input => { command => 'touch x' } }, 0);
}

# =================== UserPromptSubmit: 규칙 주입 ===================
{
    my @ctx = ('bash', $CONTEXT);
    my $prompt = sub {
        my ($label, $root, $expect_like) = @_;
        local $ENV{CLAUDE_PROJECT_DIR} = $root;
        my $r = same("규칙 주입 $label", 'UserPromptSubmit', \@ctx, { prompt => 'hi' }, 0);
        like $r->{out}, $expect_like, "규칙 주입 내용: $label" if $expect_like;
        return $r;
    };
    my $w = abs_path(tempdir(CLEANUP => 1));
    spew("$w/.claude/projects-workspace", '');

    my $r = $prompt->('표시 파일 없음', $off);
    is $r->{out}, '', '표시 파일이 없으면 아무것도 넣지 않음';
    $prompt->('Projects 폴더 없음', $w, qr/현재 프로젝트 목록:\n  \(아직 없음\)\n\n\z/);
    make_path("$w/Projects");
    $prompt->('Projects 비어 있음', $w, qr/\(아직 없음\)/);

    make_path("$w/Projects/$_") for qw(todo-app market-research no-readme empty-readme blank-lines .hidden B-app a1 abc abc-d);
    spew("$w/Projects/todo-app/README.md", "# 할 일 앱: 웹에서 쓰는 간단한 목록\n\n내용\n");
    spew("$w/Projects/market-research/README.md", "## Market research notes\n");
    spew("$w/Projects/empty-readme/README.md", "");
    spew("$w/Projects/blank-lines/README.md", "\n   \n\t\n#   Spaced title\n");
    spew("$w/Projects/a1/README.md", "  # leading spaces kept\n");
    spew("$w/Projects/abc/README.md", ('x' x 120) . "\n");
    spew("$w/Projects/abc-d/README.md", "#\n");
    spew("$w/Projects/plain-file.txt", "파일은 목록에 없음\n");
    $r = $prompt->('여러 프로젝트', $w, qr/  - todo-app — 할 일 앱: 웹에서 쓰는 간단한 목록\n/);
    like $r->{out}, qr/  - no-readme\n/, 'README가 없으면 이름만';
    unlike $r->{out}, qr/\.hidden|plain-file/, '숨김 폴더와 파일은 빠짐';
    like $r->{out}, qr/  - abc — x{80}\n/, '설명은 80자로 자름';
    like $r->{out}, qr/\Q$w\E\/Projects\/<kebab-case-name>\//, '작업 폴더 경로를 넣음';

    # README 첫 줄이 긴 한글 설명: UTF-8 로캘(글자 단위)과 C 로캘(ASCII만 비교)
    spew("$w/Projects/market-research/README.md", "# " . ('가나다라' x 30) . "\n");
    {
        local $ENV{LC_ALL} = 'en_US.UTF-8';
        $r = $prompt->('UTF-8 로캘, 긴 한글 설명', $w, qr/market-research — (?:가나다라){20}\n/);
        $prompt->('UTF-8 로캘 이름 정렬', $w);
    }
    {
        local $ENV{LANG} = 'ko_KR.UTF-8';
        $prompt->('LANG만 UTF-8', $w);
    }
    spew("$w/Projects/market-research/README.md", "# Market\n");
    {
        local $ENV{LC_ALL} = 'C';
        $prompt->('C 로캘', $w);
    }
    # CLAUDE_PROJECT_DIR이 없으면 현재 폴더 (셸의 PWD 규칙)
    {
        my $here = getcwd();
        chdir $w or die;
        delete local $ENV{CLAUDE_PROJECT_DIR};
        local $ENV{PWD} = $w;
        my @c = ('bash', $CONTEXT);
        my $r2 = same('규칙 주입 현재 폴더(PWD)', 'UserPromptSubmit', \@c, { prompt => 'hi' }, 0);
        like $r2->{out}, qr/todo-app/, '현재 폴더 기준으로 목록을 만듦';
        local $ENV{PWD} = '/nonexistent-dir';
        same('규칙 주입 PWD가 틀릴 때', 'UserPromptSubmit', \@c, { prompt => 'hi' }, 0);
        chdir $off or die;
        local $ENV{PWD} = $off;
        is same('규칙 주입 현재 폴더에 표시 없음', 'UserPromptSubmit', \@c, { prompt => 'hi' }, 0)->{out}, '', '표시 파일 없는 현재 폴더';
        chdir $here;
    }
}

# =================== 단위 테스트: 나눈 클래스 ===================
{
    my $lx = Harness::ProjectsWorkspace::ShellLexer->new;
    my @t = $lx->tokens(q{a "b c" 'd' e\ f >> out 2>&1; g && h | i});
    is_deeply [map { ref $_ ? "<$_->{op}>" : $_ } @t],
        ['a', 'b c', 'd', 'e f', '<>>>', 'out', '2', '<>&>', '1', '<;>', 'g', '<&&>', 'h', '<|>', 'i'], 'ShellLexer: 낱말과 연산자';
    is $lx->strip_heredocs("cat <<EOF > x\nbody > y\nEOF\nls"), "cat <<EOF > x\nls", 'ShellLexer: heredoc 본문 제거';
    is_deeply [map { ref $_ ? "<$_->{op}>" : $_ } $lx->tokens("a # 주석\nb")], ['a', '<;>', 'b'], 'ShellLexer: 주석과 줄바꿈';

    my $p = Harness::ProjectsWorkspace::PathPolicy->new(root => '/w');
    is $p->norm('a/../b/./c', '/w/x'), '/w/x/b/c', 'PathPolicy: 경로 정리';
    is $p->norm('rel', undef), undef, 'PathPolicy: 기준 폴더 없이 상대 경로는 판단 보류';
    is $p->norm('/w/a', undef), '/w/a', 'PathPolicy: 기준 폴더 없어도 절대 경로는 정리';
    is $p->norm('$X/a', '/w'), undef, 'PathPolicy: 모르는 변수는 보류';
    $p->set_var(X => '/w/Projects');
    is $p->norm('$X/a', '/w'), '/w/Projects/a', 'PathPolicy: 아는 변수는 풀기';
    $p->check_path('/w/CLAUDE.md', '/w', 'file', 't');
    $p->check_path('/w/Projects/ok-app/a', '/w', 'file', 't');
    is scalar($p->violations), 0, 'PathPolicy: 예외와 프로젝트 안은 통과';
    $p->check_path('/w/a.txt', '/w', 'file', 'touch');
    $p->check_cwd('/w/Projects/Bad', 'npm install');
    is_deeply [$p->violations], ['touch → /w/a.txt (Projects/ 바깥)', "npm install (cwd: /w/Projects/Bad, 프로젝트 폴더명 'Bad'이 kebab-case가 아님)"], 'PathPolicy: 위반 문구';

    my $g = Harness::ProjectsWorkspace::BashGuard->new(policy => Harness::ProjectsWorkspace::PathPolicy->new(root => '/w'));
    is scalar($g->check('cd Projects/a-b && npm i && touch x', '/w')->violations), 0, 'BashGuard: cd를 따라감';
    is scalar($g->check('cd .. ; touch x', '/w/Projects/a-b')->violations), 1, 'BashGuard: 같은 정책 객체에 위반이 쌓임';

    my $d = tempdir(CLEANUP => 1);
    make_path("$d/b-app", "$d/a-app");
    spew("$d/a-app/README.md", "\n# 설명\n");
    my $list = Harness::ProjectsWorkspace::ProjectList->new(dir => $d);
    local $ENV{LC_ALL} = 'C';
    is $list->render, "  - a-app — 설명\n  - b-app\n", 'ProjectList: 목록 글';
    is(Harness::ProjectsWorkspace::ProjectList->new(dir => "$d/none")->render, "  (아직 없음)\n", 'ProjectList: 없을 때');
    spew("$d/a-app/README.md", ('가' x 30) . "\n");
    my ($e) = $list->entries;
    is $e->{desc}, ('가' x 26) . "\x{FFFD}", 'ProjectList: C 로캘에서는 바이트로 자르고 깨진 글자는 대체 문자';
    local $ENV{LC_ALL} = 'en_US.UTF-8';
    ($e) = $list->entries;
    is $e->{desc}, '가' x 30, 'ProjectList: UTF-8 로캘에서는 글자로 자름';
}

done_testing;
