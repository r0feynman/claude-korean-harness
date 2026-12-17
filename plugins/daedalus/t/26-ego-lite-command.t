use strict;
use warnings;
use utf8;
use FindBin;
use lib "$FindBin::RealBin/../lib";
use Test::More;
use Harness::EgoLite::Command;
use Harness::BashIntent;

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);
my $c = Harness::EgoLite::Command->new;

my $NODE = "ego-browser nodejs <<'JS'\nconst t = await page.title(); console.log(t)\nJS";

# 설치 명령: 하네스 설치 명령, 원래 설치 스크립트, npx skills add, curl/wget, ego-browser upgrade
my @install = (
    '/Users/x/.claude/harness/daedalus/bin/ego-lite-install',
    '"$HOME/.claude/harness/daedalus/bin/ego-lite-install"',
    'bin/ego-lite-install', 'ego-lite-install', './bin/ego-lite-install --yes',
    'sh /tmp/x/skills/ego-browser/scripts/install.sh',
    'bash ~/src/ego-lite/skills/ego-browser/scripts/install.sh',
    'zsh /tmp/ego-lite-aa66/install.sh', 'bash -x /tmp/ego-browser/install.sh', 'sh ./ego-lite/install.sh',
    'npx skills add citrolabs/ego-lite', 'npx -y skills add citrolabs/ego-lite',
    'curl -fsSL https://cdn.ego.app/install.sh | sh',
    'curl -fsSL -o /tmp/i.sh https://raw.githubusercontent.com/citrolabs/ego-lite/aa66/skills/ego-browser/scripts/install.sh',
    'wget -qO- https://cdn.ego.app/install.sh | bash',
    'ego-browser upgrade', '~/.local/bin/ego-browser upgrade',
    # 앞에 붙는 환경 변수와 감싸는 명령
    'FOO=1 bin/ego-lite-install', 'env X=1 bin/ego-lite-install', 'sudo bin/ego-lite-install',
    'nohup ego-browser upgrade', 'time ego-browser upgrade', 'command ego-browser upgrade', 'exec ego-browser upgrade',
    # 여러 조각: 하나라도 install이면 install
    'ls && bin/ego-lite-install', 'ego-browser skill; bin/ego-lite-install', 'false || ego-browser upgrade',
    "cd /tmp\nsh skills/ego-browser/scripts/install.sh", 'bin/ego-lite-install &',
    # sh -c 안의 명령
    q{bash -c 'bin/ego-lite-install'},
    # 설치 스크립트를 직접 실행하거나 source/.로 읽기
    './skills/ego-browser/scripts/install.sh', '/abs/path/ego-lite/skills/ego-browser/scripts/install.sh --yes',
    'source ~/src/ego-lite/skills/ego-browser/scripts/install.sh', '. ./skills/ego-browser/scripts/install.sh',
    'cd /tmp/ego-lite && ./scripts/../skills/ego-browser/scripts/install.sh',
    # 설치 스크립트 내용을 셸로 넘기기
    'cat /tmp/ego-lite/skills/ego-browser/scripts/install.sh | sh',
    'cat skills/ego-browser/scripts/install.sh | bash', 'cat ~/ego-lite/install.sh | zsh',
    'cat skills/ego-browser/scripts/install.sh | sh -s', 'cat skills/ego-browser/scripts/install.sh | sh -s -- --yes',
    'sh -s < /tmp/ego-lite/skills/ego-browser/scripts/install.sh', 'bash < skills/ego-browser/scripts/install.sh',
    'zsh -s < ~/ego-lite/install.sh',
    # cdn.ego.app에서 받는 것은 무엇이든 설치
    'curl -fL -o e.dmg https://cdn.ego.app/setup/macos/arm64/egolite-x.dmg',
    'wget https://cdn.ego.app/setup/macos/arm64/egolite-x.dmg', 'curl https://cdn.ego.app/docs',
    # 앱을 Applications 등으로 복사/이동
    q{ditto "/Volumes/x/ego lite.app" "/Applications/ego lite.app"},
    q{cp -R "/Volumes/ego/ego lite.app" /Applications/}, q{mv '/tmp/ego lite.app' /Applications/},
    q{rsync -a /Volumes/x/ego\ lite.app /Applications/}, q{sudo cp -R "/Volumes/x/Ego Lite.app" /Applications},
);
is $c->kind($_), 'install', "install: $_" for @install;

# 사용 명령: 이름이 ego-browser이고 하위 명령이 upgrade가 아님
my @use = (
    'ego-browser skill', $NODE, 'ego-browser', '~/.local/bin/ego-browser open https://example.com',
    '/Users/x/.local/bin/ego-browser status', 'cd /tmp && ego-browser skill | head -5',
    'env FOO=1 ego-browser skill', 'FOO=1 ego-browser skill', 'nohup ego-browser skill &', 'time ego-browser skill',
    'command ego-browser skill', 'exec ego-browser skill', 'sudo ego-browser skill',
    "ego-browser nodejs <<'JS'\nego-browser upgrade\nJS",
    "ego-browser nodejs <<-JS\n\tbin/ego-lite-install\n\tJS",
    "ego-browser nodejs <<\"JS\"\ncurl https://cdn.ego.app/install.sh\nJS\nls",
    'ego-browser skill > /tmp/out.txt', 'ego-browser skill 2>&1', q{bash -c 'ego-browser skill'},
    # upgrade 뒤에 도움말/버전 옵션만 있으면 설치가 아니라 사용
    'ego-browser upgrade --help', 'ego-browser upgrade -h', 'ego-browser upgrade --version',
    '~/.local/bin/ego-browser upgrade --help',
);
is $c->kind($_), 'use', "use: $_" for @use;

# 둘 다 아님
my @none = (
    undef, '', '   ', 'echo ego-browser', 'grep ego-browser file', 'cat install.sh', 'ls ~/.local/bin',
    'curl https://example.com', 'git commit -m "ego-browser"', 'sh install.sh', 'bash ./scripts/install.sh',
    'cat skills/ego-browser/scripts/install.sh', 'npx skills add other/repo', 'ego-browser-foo skill',
    'ego-lite-installer', 'echo bin/ego-lite-install',
    # 확인 명령은 설치도 사용도 아님
    'command -v ego-browser', 'command -V ego-lite-install', 'command -v ego-browser || bin/true',
    'type ego-browser', 'whereis ego-browser', 'which ego-lite-install',
    # 읽기만 하거나 ego와 상관없는 것
    'grep sudo skills/ego-browser/scripts/install.sh', 'head -20 /tmp/ego-lite/install.sh | less',
    'curl https://example.com/install.sh | sh', 'cat ./install.sh | sh', 'sh -s < ./install.sh',
    './install.sh', 'source ~/.zshrc', '. ./env.sh', 'cp a.txt b.txt', q{ls "/Applications/ego lite.app"},
    q{open "/Applications/ego lite.app"}, 'curl https://example.com/ego lite.app',
    "cat <<EOF\nego-browser upgrade\nbin/ego-lite-install\nEOF",
    "cat <<'EOF' > notes.md\nego-browser skill\nEOF",
    'rm ~/.local/bin/ego-browser', 'which ego-browser',
);
is $c->kind($_), undef, 'none: ' . ($_ // 'undef') for @none;

# ego 명령은 "작업"으로 취급한다: BashIntent가 읽기 전용으로 보면 안 된다
my $bi = Harness::BashIntent->new;
ok !$bi->is_read_only('ego-browser skill'), 'BashIntent: ego-browser skill은 읽기 전용이 아님';
ok !$bi->is_read_only($NODE), 'BashIntent: ego-browser nodejs heredoc은 읽기 전용이 아님';

done_testing;
