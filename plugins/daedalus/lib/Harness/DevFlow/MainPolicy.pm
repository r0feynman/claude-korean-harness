package Harness::DevFlow::MainPolicy;
# 메인 세션(오케스트레이터)이 직접 해도 되는 일을 판정합니다. 계획 단계와 구현 단계에서 씁니다.
#   경로: 설정 main_allow(기본 "*.md", 공백으로 나눔)에 맞는 경로만 고칠 수 있습니다. etc/dev-flow.conf의 기본값과 같습니다.
#         "/"로 끝나는 항목은 상대 경로 앞부분, "*."으로 시작하는 항목은 파일 이름 끝부분, 그 밖은 상대 경로 전체와 비교합니다.
#         절대 경로는 cwd 아래일 때만 상대 경로로 바꿔 비교합니다. cwd 바깥과 ".."이 들어간 경로는 허용하지 않습니다.
#   Bash: 명령 전체가 넘겨받은 테스트 명령과 같으면 허용합니다. 아니면 &&, ||, ;, &, |, 줄바꿈으로 조각을 나누고,
#         2>&1, >/dev/null 같은 리다이렉션을 지운 뒤 조각마다 판정합니다. 조각이 읽기 전용이거나, cd이거나,
#         허용 목록 안의 git/gh이거나, 테스트 명령과 같으면 통과입니다. 그 밖의 리다이렉션(>)과 명령 치환은 막습니다.
#         git은 하위 명령 허용 목록(%GIT_SUB)과 전역 옵션 -C, --no-pager만 받고, --output은 막습니다.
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

sub path_allowed {
    my ($self, $cwd, $path) = @_;
    my $rel = _relative($cwd, $path) // return 0;
    my ($name) = $rel =~ m{([^/]*)$};
    for my $item (@{ $self->{allow} }) {
        if    ($item =~ m{/$})    { return 1 if index($rel, $item) == 0 }
        elsif ($item =~ /^\*\./)  { my $tail = substr $item, 1; return 1 if length $name > length $tail && substr($name, -length $tail) eq $tail }
        else                      { return 1 if $rel eq $item }
    }
    return 0;
}

# cwd 기준 상대 경로로 바꿉니다. 바꿀 수 없거나 허용하지 않는 경로면 undef입니다.
sub _relative {
    my ($cwd, $path) = @_;
    return undef unless defined $path && length $path;
    return undef if grep { $_ eq '..' } split m{/+}, $path;
    if ($path =~ m{^/}) {
        return undef unless defined $cwd && length $cwd;
        (my $base = $cwd) =~ s{/+$}{};
        return undef unless index($path, "$base/") == 0;
        $path = substr $path, length("$base/");
    }
    $path =~ s{^(?:\./+)+}{};
    return length $path ? $path : undef;
}

# 메인 세션이 쓸 수 있는 git 하위 명령입니다. 작업 트리의 파일 내용을 바꾸는 명령(checkout, restore, apply 등)은 없습니다.
my %GIT_SUB = map { $_ => 1 } qw(
    status log diff show rev-parse ls-files blame describe shortlog reflog
    branch switch add commit push fetch pull merge tag remote
);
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

# 돌려주는 값: (1) 또는 (0, 이유)
sub bash_verdict {
    my ($self, $cmd, @tests) = @_;
    my %test = map { _trim($_) => 1 } grep { defined } @tests;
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
    for my $seg (split /\|\||&&|[;&|\n]/, $masked) {
        next unless $seg =~ /\S/;
        my ($ok, $why) = $self->_segment_verdict($seg, $quoted, \%test);
        return (0, $why) unless $ok;
    }
    return (1);
}

# 조각 하나를 판정합니다. 읽기 전용, cd, 허용된 git/gh, 테스트 명령이면 통과입니다.
sub _segment_verdict {
    my ($self, $seg, $quoted, $test) = @_;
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
    return (1) if $name eq 'cd';
    if ($name eq 'git' || $name eq 'gh') {
        return (0, "환경 변수를 붙인 $name 명령은 메인 세션에서 쓸 수 없습니다.") if @env;
        my ($ok, $why) = $name eq 'git' ? _git_verdict(@w[1 .. $#w]) : _gh_verdict(@w[1 .. $#w]);
        return (1) if $ok;
        return (1) if $name eq 'gh' && $self->{bash}->is_read_only($raw);
        return (0, $why);
    }
    return (0, "$name 뒤에 git이나 gh를 붙여 쓸 수 없습니다.")
        if $WRAPPER{$name} && grep { my $n = _command_name($_); $n eq 'git' || $n eq 'gh' } @w[1 .. $#w];
    return (1) if $self->{bash}->is_read_only($raw);
    return (0, "`$raw`은 메인 세션이 실행할 수 있는 명령(읽기 전용, cd, 허용된 git/gh, 테스트 명령)이 아닙니다.");
}

sub _git_verdict {
    my @w = @_;
    while (@w && $w[0] =~ /^-/) {
        my $opt = shift @w;
        next if $opt eq '--no-pager';
        if ($opt eq '-C') { shift @w; next }
        return (0, "git 전역 옵션 `$opt`은 메인 세션에서 쓸 수 없습니다.");
    }
    my $sub = shift @w;
    return (0, 'git 하위 명령이 없습니다.') unless defined $sub && length $sub;
    return (0, "git ${sub}은 메인 세션에서 쓸 수 없습니다. 코드 변경은 서브에이전트에게 맡깁니다.") unless $GIT_SUB{$sub};
    return (0, "git ${sub}의 --output은 파일을 쓰므로 메인 세션에서 쓸 수 없습니다.") if grep { /^--output(?:=|$)/ } @w;
    return (1);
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

# 돌려주는 값: (1) 또는 (0, 이유)
sub check {
    my ($self, $ctx, @tests) = @_;
    my $tool = $ctx->tool_name;
    if ($PATH_TOOL{$tool}) {
        my $path = $ctx->tool_file_path;
        return (1) if $self->path_allowed($ctx->cwd, $path);
        return (0, "`" . ($path // '(경로 없음)') . "`은 메인 세션이 고칠 수 있는 경로("
            . join(', ', $self->allow_list) . ")가 아닙니다.");
    }
    if ($tool eq 'Bash') {
        my $cmd = $ctx->bash_command;
        my ($ok, $why) = $self->bash_verdict($cmd, @tests);
        return (1) if $ok;
        return (0, "`" . ($cmd // "") . "`은 메인 세션에서 실행할 수 없습니다. $why");
    }
    return (1);
}

1;
