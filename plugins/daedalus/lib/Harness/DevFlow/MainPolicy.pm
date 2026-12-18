package Harness::DevFlow::MainPolicy;
# 메인 세션(오케스트레이터)이 직접 해도 되는 일을 판정합니다. 계획 단계와 구현 단계에서 씁니다.
#   경로: 설정 main_allow(기본 "*.md", 공백으로 나눔)에 맞는 경로만 고칠 수 있습니다. etc/dev-flow.conf의 기본값과 같습니다.
#         "/"로 끝나는 항목은 상대 경로 앞부분, "*."으로 시작하는 항목은 파일 이름 끝부분, 그 밖은 상대 경로 전체와 비교합니다.
#         도구의 상대 경로는 cwd로 풀고, 기준 폴더(root) 기준 상대 경로로 바꿔 비교합니다(check_at). check는 cwd를 root로 씁니다.
#         root 바깥과 ".."이 들어간 경로는 허용하지 않습니다.
#   Bash: 명령 전체가 넘겨받은 테스트 명령과 같으면 허용합니다. 아니면 &&, ||, ;, &, |, 줄바꿈으로 조각을 나누고,
#         2>&1, >/dev/null 같은 리다이렉션을 지운 뒤 조각마다 판정합니다. 조각이 읽기 전용이거나, cd이거나,
#         허용 목록 안의 git/gh이거나, 테스트 명령과 같으면 통과입니다. 그 밖의 리다이렉션(>)과 명령 치환은 막습니다.
#         git은 하위 명령 허용 목록(%GIT_SUB)과 전역 옵션 -C, -P, --no-pager, 앞에 붙는 GIT_PAGER/PAGER(cat, less, more)만 받고,
#         --output과 다른 명령을 실행하는 옵션(--upload-pack, --receive-pack, --exec, fetch/pull의 -u)은 막습니다.
#         checkout(-b/-B로 만들기, 있는 파일/폴더가 아닌 이름 하나로 바꾸기), restore(--staged만),
#         reset(--soft, --mixed, 옵션 없이 커밋 하나)은 작업 트리를 바꾸지 않는 꼴만 받습니다.
#         checkout <이름>이 파일인지는 root, cwd, 명령 안의 cd와 -C 폴더 기준으로 봅니다.
#         gh는 %GH_SUB 목록과 쓰기 옵션(-X, -f, -F, --input 등)이 없는 api만 받습니다. 따옴표 안의 글자는 명령으로 보지 않습니다.
use strict;
use warnings;
use utf8;
use Harness::Config;
use Harness::BashIntent;

my %PATH_TOOL = map { $_ => 1 } qw(Write Edit MultiEdit NotebookEdit);
# 설정에 main_allow가 없을 때 쓰는 기본값입니다. 계획 단계와 구현 단계가 함께 씁니다.
use constant MAIN_ALLOW => '*.md';

sub new {
    my ($class, %a) = @_;
    my $cfg = $a{config} // Harness::Config->new;
    my @allow = grep { length } split /\s+/, $cfg->get('main_allow', MAIN_ALLOW);
    return bless { allow => \@allow, bash => $a{bash} // Harness::BashIntent->new }, $class;
}

sub allow_list { @{ $_[0]{allow} } }

# path_allowed($root, $path, $cwd): $cwd를 빼면 상대 경로를 $root로 풉니다.
sub path_allowed {
    my ($self, $root, $path, $cwd) = @_;
    my $rel = _relative($root, $path, $cwd) // return 0;
    my ($name) = $rel =~ m{([^/]*)$};
    for my $item (@{ $self->{allow} }) {
        if    ($item =~ m{/$})    { return 1 if index($rel, $item) == 0 }
        elsif ($item =~ /^\*\./)  { my $tail = substr $item, 1; return 1 if length $name > length $tail && substr($name, -length $tail) eq $tail }
        else                      { return 1 if $rel eq $item }
    }
    return 0;
}

# 경로를 root 기준 상대 경로로 바꿉니다. 상대 경로는 cwd(없으면 root)로 풉니다.
# 바꿀 수 없거나 허용하지 않는 경로(root 바깥, ".." 포함)면 undef입니다.
sub _relative {
    my ($root, $path, $cwd) = @_;
    return undef unless defined $path && length $path;
    return undef if grep { $_ eq '..' } split m{/+}, $path;
    my $base = _norm($root);
    my $here = _here($base, $cwd);
    my $abs  = $path =~ m{^/} ? _norm($path) : defined $here ? _norm("$here/$path") : undef;
    return _norm($path) || undef unless defined $abs;    # root도 cwd도 모르는 상대 경로
    return undef unless defined $base;
    my $prefix = $base eq '/' ? '/' : "$base/";
    return undef unless index($abs, $prefix) == 0 && length $abs > length $prefix;
    return substr $abs, length $prefix;
}

# cwd를 절대 경로로 둡니다. 상대 cwd는 root로 풀고, cwd가 없으면 root입니다.
sub _here {
    my ($base, $cwd) = @_;
    return $base unless defined $cwd && length $cwd;
    return _norm($cwd) if $cwd =~ m{^/} || !defined $base;
    return _norm("$base/$cwd");
}

# 겹친 "/"와 "." 조각을 지웁니다.
sub _norm {
    my ($p) = @_;
    return undef unless defined $p && length $p;
    my $s = join '/', grep { length && $_ ne '.' } split m{/+}, $p;
    return $p =~ m{^/} ? "/$s" : $s;
}

# 메인 세션이 쓸 수 있는 git 하위 명령입니다. 작업 트리의 파일 내용을 바꾸는 명령(apply 등)은 없습니다.
# checkout, restore, reset은 작업 트리를 바꾸지 않는 꼴만, init은 안전한 옵션만 따로 판정합니다(%GIT_ARGS).
my %GIT_SUB = map { $_ => 1 } qw(
    status log diff show rev-parse ls-files blame describe shortlog reflog
    branch switch add commit push fetch pull merge tag remote
);
my %GIT_ARGS = (checkout => \&_git_checkout, restore => \&_git_restore, reset => \&_git_reset, init => \&_git_init);
# 원격과 주고받는 하위 명령입니다. 다른 명령을 실행하는 옵션(--upload-pack 등, 앞부분만 써도 git이 받음)을 막습니다.
my %GIT_REMOTE = map { $_ => 1 } qw(fetch pull push clone ls-remote archive remote submodule);
my @GIT_EXEC_OPT = qw(upload-pack receive-pack exec);
# git 앞에 붙여도 되는 환경 변수와 값입니다. 페이저는 명령을 실행하므로 값도 정해 둡니다.
my $GIT_ENV_OK = qr/^(?:GIT_PAGER|PAGER)=(?:(?:cat|less|more)(?:\s+-[A-Za-z]+)*)?$/;
# git checkout에서 받는 옵션입니다. -f, -m, -p, --ours 같은 작업 트리를 바꾸는 옵션은 없습니다.
my %CHECKOUT_OPT = map { $_ => 1 } qw(-q --quiet --progress --no-progress --detach -t --track --no-track --guess --no-guess);
my %RESET_OPT    = map { $_ => 1 } qw(--soft --mixed -q --quiet --refresh --no-refresh -N --intent-to-add);
my $BRANCH_HINT  = '브랜치를 만들거나 바꾸려면 `git switch -c <이름>`이나 `git switch <이름>`을 씁니다. 파일 되돌리기는 서브에이전트에게 맡깁니다.';
# 메인 세션이 쓸 수 있는 gh 명령입니다. api는 따로 판정합니다.
my %GH_SUB = (
    pr    => { map { $_ => 1 } qw(create view list merge comment checks diff status edit ready) },
    issue => { map { $_ => 1 } qw(create view list comment edit close) },
    repo  => { view => 1 },
    run   => { map { $_ => 1 } qw(view list) },
);
# gh api를 쓰기 요청으로 만드는 옵션입니다. -iX처럼 묶은 짧은 옵션도 봅니다.
my $GH_API_WRITE = qr/^-[A-Za-z]*[XfF]|^--(?:method|field|raw-field|input)(?:=|$)/;
# 지워도 되는 리다이렉션입니다: 2>&1, 1>&2, >/dev/null, 2>/dev/null, &>/dev/null 류.
my $SAFE_REDIR = qr{&>>?\s*/dev/null|\d*>&\d+|\d*>>?\s*/dev/null};
# 뒤의 명령을 감싸기만 하는 셸 키워드입니다. 떼고 나머지를 판정합니다.
my %KEYWORD = map { $_ => 1 } (qw(do then else elif if while until ! time), '{');
# 뒤에 다른 명령을 실행하는 명령입니다. 뒤에 git이나 gh가 오면 막습니다.
my %WRAPPER = map { $_ => 1 } qw(env command builtin exec nohup nice timeout xargs sudo stdbuf);

sub bash_allowed { ($_[0]->bash_verdict(@_[1 .. $#_]))[0] }

# 돌려주는 값: (1) 또는 (0, 이유). 기준 폴더를 모르므로 git checkout <이름>은 막습니다.
sub bash_verdict { my ($self, $cmd, @tests) = @_; $self->bash_verdict_at($cmd, undef, undef, @tests) }

# bash_verdict_at($cmd, $root, $cwd, @tests): git checkout <이름>이 파일인지 $root와 $cwd 기준으로 봅니다.
sub bash_verdict_at {
    my ($self, $cmd, $root, $cwd, @tests) = @_;
    my %test = map { _trim($_) => 1 } grep { defined } @tests;
    # Claude Code는 `cd <지금 cwd> && …`의 cd 부분을 떼고 넘깁니다. cd 대상(상대 경로는 $root 기준)이
    # 지금 cwd와 같으면 cd를 뗀 꼴도 테스트 명령으로 봅니다.
    my $now = defined $cwd && length $cwd ? _here(_norm($root), $cwd) : undef;
    for my $t (defined $now ? keys %test : ()) {
        my ($d, $rest) = $t =~ /^cd\s+('[^']*'|"[^"]*"|[^\s;&|'"]+)\s*&&\s*(\S.*)$/s or next;
        $d =~ s/^(['"])(.*)\1$/$2/;
        my $abs = $d =~ m{^/} ? _norm($d) : defined $root ? _norm("$root/$d") : undef;
        $test{ _trim($rest) } = 1 if defined $abs && $abs eq $now;
    }
    return (1) if $test{ _trim($cmd) };
    # git, gh, 프로세스 치환(<(...))이 없는 읽기 전용 명령은 BashIntent에 맡깁니다($(...) 안의 읽기 명령도 허용).
    return (1) if ($cmd // '') !~ /\b(?:git|gh)\b|[<>]\(/ && $self->{bash}->is_read_only($cmd);
    my ($masked, $quoted) = _mask($cmd);
    return (0, '따옴표가 닫히지 않은 명령은 판정할 수 없습니다.') unless defined $masked;
    # 작은따옴표 안은 셸이 해석하지 않지만, 큰따옴표 안의 치환은 실행됩니다.
    return (0, '명령 치환($(...), `...`)은 메인 세션에서 쓸 수 없습니다.')
        if $masked =~ /\$\(|`|[<>]\(/ || grep { /^"/ && /\$\(|`/ } @$quoted;
    $masked =~ s/$SAFE_REDIR//g;
    return (0, '파일로 내보내는 리다이렉션(>)은 메인 세션에서 쓸 수 없습니다.') if $masked =~ />/;
    my $base  = _norm($root);
    my $here  = _here($base, $cwd);
    # 명령 안에서 cd한 폴더도 모아 둡니다. 어디로 갔는지 모르는 cd(~, $변수, -)가 있으면 unknown입니다.
    my $where = { here => $here, dirs => [ grep { defined } $base, $here ], unknown => 0 };
    for my $seg (split /\|\||&&|[;&|\n]/, $masked) {
        next unless $seg =~ /\S/;
        my ($ok, $why) = $self->_segment_verdict($seg, $quoted, \%test, $where);
        return (0, $why) unless $ok;
    }
    return (1);
}

# 조각 하나를 판정합니다. 읽기 전용, cd, 허용된 git/gh, 테스트 명령이면 통과입니다.
sub _segment_verdict {
    my ($self, $seg, $quoted, $test, $where) = @_;
    my $raw = _trim(_unmask($seg, $quoted, 1));
    return (1) if $test->{$raw};
    my @w = map { _unmask($_, $quoted, 0) } grep { length } split /\s+/, $seg;
    my @env;
    while (@w) {
        if ($w[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { push @env, shift @w; next }
        if ($KEYWORD{ $w[0] })                   { shift @w; next }
        if ($w[0] =~ s/^\(+//)                   { shift @w unless length $w[0]; next }
        last;
    }
    return (1) unless @w;
    my $name = _command_name($w[0]);
    if ($name eq 'cd') { _cd($where, grep { !/^-[LPe@]+$/ } @w[1 .. $#w]); return (1) }
    if ($name eq 'git' || $name eq 'gh') {
        my @bad = $name eq 'git' ? grep { !/$GIT_ENV_OK/ } @env : @env;
        return (0, "환경 변수를 붙인 $name 명령은 메인 세션에서 쓸 수 없습니다"
            . ($name eq 'git' ? ' (GIT_PAGER, PAGER에 cat/less/more만 허용).' : '.')) if @bad;
        my ($ok, $why) = $name eq 'git' ? _git_verdict($where, @w[1 .. $#w]) : _gh_verdict(@w[1 .. $#w]);
        return (1) if $ok;
        return (1) if $name eq 'gh' && $self->{bash}->is_read_only($raw);
        return (0, $why);
    }
    return (0, "$name 뒤에 git이나 gh를 붙여 쓸 수 없습니다.")
        if $WRAPPER{$name} && grep { my $n = _command_name($_); $n eq 'git' || $n eq 'gh' } @w[1 .. $#w];
    return (1) if $self->{bash}->is_read_only($raw);
    return (0, "`$raw`은 메인 세션이 실행할 수 있는 명령(읽기 전용, cd, 허용된 git/gh, 테스트 명령)이 아닙니다.");
}

# cd한 폴더를 $where에 더합니다. 갈 곳을 알 수 없으면 unknown을 켭니다.
sub _cd {
    my ($where, $to) = @_;
    if (!defined $to || $to eq '-' || $to =~ /^~|\$/ || ($to !~ m{^/} && !defined $where->{here})) {
        $where->{unknown} = 1;
        return;
    }
    $where->{here} = _norm($to =~ m{^/} ? $to : "$where->{here}/$to");
    push @{ $where->{dirs} }, $where->{here};
}

sub _git_verdict {
    my ($where, @w) = @_;
    my @cdir;
    while (@w && $w[0] =~ /^-/) {
        my $opt = shift @w;
        next if $opt eq '--no-pager' || $opt eq '-P';
        if ($opt eq '-C') { push @cdir, shift @w; next }
        return (0, "git 전역 옵션 `$opt`은 메인 세션에서 쓸 수 없습니다.");
    }
    my $sub = shift @w;
    return (0, 'git 하위 명령이 없습니다.') unless defined $sub && length $sub;
    return (0, "git ${sub}은 메인 세션에서 쓸 수 없습니다. 코드 변경은 서브에이전트에게 맡깁니다.")
        unless $GIT_SUB{$sub} || $GIT_ARGS{$sub};
    return (0, "git ${sub}의 --output은 파일을 쓰므로 메인 세션에서 쓸 수 없습니다.") if grep { /^--output(?:=|$)/ } @w;
    if ($GIT_REMOTE{$sub}) {
        for my $a (@w) {
            last if $a eq '--';
            my $exec = $a =~ /^--(?:no-)?([a-z][a-z-]*)(?:=|$)/ && grep { index($_, $1) == 0 } @GIT_EXEC_OPT;
            $exec ||= ($sub eq 'fetch' || $sub eq 'pull') && $a =~ /^-[A-Za-z]*u/;
            return (0, "git ${sub}의 `$a`은 다른 명령을 실행할 수 있어 메인 세션에서 쓸 수 없습니다.") if $exec;
        }
    }
    return $GIT_ARGS{$sub}->(_git_dirs($where, @cdir), @w) if $GIT_ARGS{$sub};
    return (1);
}

# git checkout <이름>이 파일인지 볼 폴더들입니다. 모르면 undef입니다.
sub _git_dirs {
    my ($where, @cdir) = @_;
    return undef if $where->{unknown} || !@{ $where->{dirs} };
    my @dirs = @{ $where->{dirs} };
    for my $c (grep { defined && length } @cdir) {
        return undef if $c =~ /^~|\$/;
        @dirs = $c =~ m{^/} ? ($c) : map { "$_/$c" } @dirs;
    }
    return \@dirs;
}

# checkout -b/-B <이름> [시작점], 또는 있는 파일/폴더가 아닌 이름 하나(브랜치 바꾸기)만 받습니다.
sub _git_checkout {
    my ($dirs, @a) = @_;
    my ($new, @pos);
    while (defined(my $x = shift @a)) {
        return (0, "git checkout의 `--` 뒤는 파일 경로입니다. $BRANCH_HINT") if $x eq '--';
        if ($x eq '-b' || $x eq '-B') {
            $new = shift @a;
            return (0, "git checkout $x 뒤에 브랜치 이름이 없습니다. $BRANCH_HINT") unless defined $new && $new =~ /^[^-]/;
            next;
        }
        if ($x =~ /^-./ && !$CHECKOUT_OPT{$x} && $x !~ /^--track=/) {
            return (0, "git checkout의 `$x`은 작업 트리를 바꿀 수 있어 메인 세션에서 쓸 수 없습니다. $BRANCH_HINT");
        }
        push @pos, $x unless $x =~ /^-./;
    }
    if (defined $new) {
        return (1) if @pos <= 1;
        return (0, "git checkout -b 뒤에는 브랜치 이름과 시작점 하나만 씁니다. $BRANCH_HINT");
    }
    return (0, "git checkout은 브랜치 이름 하나만 줄 때 쓸 수 있습니다. $BRANCH_HINT") unless @pos == 1;
    my $name = $pos[0];
    return (0, "git checkout의 `$name`은 경로 패턴입니다. $BRANCH_HINT") if $name =~ /[*?\[]|^:/;
    return (0, "git checkout `$name`이 파일인지 알 수 없습니다(기준 폴더를 모름). $BRANCH_HINT") unless $dirs;
    return (0, "git checkout의 `$name`은 있는 파일이나 폴더 이름이라 파일을 되돌릴 수 있습니다. $BRANCH_HINT")
        if $name ne '-' && grep { -e } $name =~ m{^/} ? ($name) : map { "$_/$name" } @$dirs;
    return (1);
}

# restore는 --staged(스테이지에서 내리기)만 받습니다. --worktree/-W는 작업 트리를 바꿉니다.
sub _git_restore {
    my ($dirs, @a) = @_;
    my $why = 'git restore는 --staged만(--worktree 없이) 메인 세션에서 쓸 수 있습니다. 작업 트리 파일 되돌리기는 서브에이전트에게 맡깁니다.';
    my $staged;
    while (defined(my $x = shift @a)) {
        last if $x eq '--';
        next unless $x =~ /^-./;
        if    ($x eq '--source' || $x eq '-s')        { shift @a }
        elsif ($x =~ /^--source=/ || $x eq '--quiet') { }
        elsif ($x eq '--staged')                      { $staged = 1 }
        elsif ($x =~ /^-([qS]+)$/)                    { $staged ||= $1 =~ /S/ }
        else                                          { return (0, "`$x`: $why") }
    }
    return $staged ? (1) : (0, $why);
}

# reset은 --soft, --mixed, 옵션 없는 꼴에 커밋 하나까지만 받습니다. 경로 인자와 --hard/--merge/--keep은 막습니다.
# git init은 -q, -b <이름>, --initial-branch만 받고 폴더는 하나까지입니다.
# --template은 다른 폴더의 git 훅을 복사해 와서 다음 커밋 때 실행될 수 있으므로 막습니다.
sub _git_init {
    my ($dirs, @a) = @_;
    my @pos;
    while (@a) {
        my $x = shift @a;
        if ($x =~ /^(?:-b|--initial-branch)$/) { shift @a; next }
        next if $x =~ /^(?:-q|--quiet|--initial-branch=.+)$/;
        return (0, "git init의 `$x`은 메인 세션에서 쓸 수 없습니다(-q, -b, --initial-branch만 허용).") if $x =~ /^-/;
        push @pos, $x;
    }
    return @pos <= 1 ? (1) : (0, "git init에는 폴더를 하나만 줍니다.");
}

sub _git_reset {
    my ($dirs, @a) = @_;
    my @pos;
    for my $x (@a) {
        return (0, 'git reset의 `--` 뒤 경로 인자는 메인 세션에서 쓸 수 없습니다. 스테이지에서 내리려면 `git restore --staged <경로>`를 씁니다.')
            if $x eq '--';
        if ($x =~ /^-./) {
            next if $RESET_OPT{$x};
            return (0, "git reset의 `$x`은 메인 세션에서 쓸 수 없습니다(--soft, --mixed만 허용). 작업 트리 되돌리기는 서브에이전트에게 맡깁니다.");
        }
        push @pos, $x;
    }
    return (1) if @pos <= 1;
    return (0, 'git reset에는 커밋 하나만 줄 수 있습니다(경로 인자는 막음). 스테이지에서 내리려면 `git restore --staged <경로>`를 씁니다.');
}

sub _gh_verdict {
    my ($group, $action, @rest) = @_;
    return (0, 'gh 하위 명령이 없습니다.') unless defined $group;
    if ($group eq 'api') {
        my ($bad) = grep { defined && /$GH_API_WRITE/ } ($action, @rest);
        return (1) unless defined $bad;
        return (0, "gh api의 `$bad`는 쓰기 요청이라 메인 세션에서 쓸 수 없습니다. 읽기(GET)만 허용합니다.");
    }
    return (1) if $GH_SUB{$group} && defined $action && $GH_SUB{$group}{$action};
    return (0, join(' ', 'gh', grep { defined } $group, $action) . "은 메인 세션에서 쓸 수 없습니다.");
}

# 경로와 앞의 역슬래시를 뗀 명령 이름입니다 (/usr/bin/git, \git → git).
sub _command_name { my ($w) = @_; $w =~ s{^\\}{}; $w =~ s{.*/}{}; $w }

# 따옴표로 감싼 부분을 "\0번호\0" 자리로 바꿉니다. 따옴표가 닫히지 않으면 undef입니다.
sub _mask {
    my ($s) = @_;
    my @q;
    $s //= '';
    $s =~ s/('[^']*'|"(?:\\.|[^"\\])*")/push @q, $1; "\0$#q\0"/ge;
    return if $s =~ /['"]/;
    return ($s, \@q);
}

# 자리를 원래 글자로 되돌립니다. $keep이 거짓이면 따옴표를 떼고 안쪽 글자만 넣습니다.
sub _unmask {
    my ($s, $q, $keep) = @_;
    $s =~ s/\0(\d+)\0/$keep ? $q->[$1] : substr($q->[$1], 1, -1)/ge;
    return $s;
}

sub _trim { my ($s) = @_; $s //= ''; $s =~ s/^\s+|\s+$//g; $s }

# 돌려주는 값: (1) 또는 (0, 이유). check_at($ctx, $ctx->cwd, @tests)와 같습니다.
sub check { my ($self, $ctx, @tests) = @_; $self->check_at($ctx, $ctx->cwd, @tests) }

# 도구의 상대 경로는 $ctx->cwd로 풀고, main_allow는 $root 기준 상대 경로로 비교합니다.
sub check_at {
    my ($self, $ctx, $root, @tests) = @_;
    my $tool = $ctx->tool_name;
    if ($PATH_TOOL{$tool}) {
        my $path = $ctx->tool_file_path;
        return (1) if $self->path_allowed($root, $path, $ctx->cwd);
        return (0, "`" . ($path // '(경로 없음)') . "`은 메인 세션이 고칠 수 있는 경로("
            . join(', ', $self->allow_list) . ")가 아닙니다.");
    }
    if ($tool eq 'Bash') {
        my $cmd = $ctx->bash_command;
        my ($ok, $why) = $self->bash_verdict_at($cmd, $root, $ctx->cwd, @tests);
        return (1) if $ok;
        return (0, "`" . ($cmd // "") . "`은 메인 세션에서 실행할 수 없습니다. $why");
    }
    return (1);
}

1;
