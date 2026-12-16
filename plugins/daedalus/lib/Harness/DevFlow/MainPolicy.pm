package Harness::DevFlow::MainPolicy;
# 메인 세션(오케스트레이터)이 직접 해도 되는 일을 판정합니다. 계획 단계와 구현 단계에서 씁니다.
#   경로: 설정 main_allow(기본 "docs/ *.md", 공백으로 나눔)에 맞는 경로만 고칠 수 있습니다.
#         "/"로 끝나는 항목은 상대 경로 앞부분, "*."으로 시작하는 항목은 파일 이름 끝부분, 그 밖은 상대 경로 전체와 비교합니다.
#         절대 경로는 cwd 아래일 때만 상대 경로로 바꿔 비교합니다. cwd 바깥과 ".."이 들어간 경로는 허용하지 않습니다.
#   Bash: 읽기 전용이거나, 모든 조각(&&, ||, ;, | 로 나눔)이 git, gh, cd로 시작하거나 넘겨받은 테스트 명령과 같으면 허용합니다.
#         파일로 내보내는 리다이렉션(>)이 있으면 허용하지 않습니다. 따옴표 안의 글자는 명령으로 보지 않습니다.
use strict;
use warnings;
use utf8;
use Harness::Config;
use Harness::BashIntent;

my %MAIN_CMD = map { $_ => 1 } qw(git gh cd);
my %PATH_TOOL = map { $_ => 1 } qw(Write Edit MultiEdit NotebookEdit);

sub new {
    my ($class, %a) = @_;
    my $cfg = $a{config} // Harness::Config->new;
    my @allow = grep { length } split /\s+/, $cfg->get('main_allow', 'docs/ *.md');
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

sub bash_allowed {
    my ($self, $cmd, @tests) = @_;
    return 1 if $self->{bash}->is_read_only($cmd);
    my %test = map { _trim($_) => 1 } grep { defined } @tests;
    my $whole = _trim($cmd);
    return 1 if $test{$whole};
    # 작은따옴표 안은 셸이 해석하지 않습니다. 큰따옴표 안의 치환($(...), `...`)은 실행되므로 그대로 둡니다.
    (my $plain = $whole) =~ s/'[^']*'/''/g;
    return 0 if $plain =~ /\$\(|`/;
    $plain =~ s/"(?:\\.|[^"\\])*"/""/g;
    (my $redir = $plain) =~ s{\d?>&\d|\d?>>?\s*/dev/null}{}g;
    return 0 if $redir =~ />/;
    for my $seg (split /\|\||&&|[;|\n]/, $plain) {
        my $s = _trim($seg);
        next unless length $s;
        my ($word) = $s =~ /^(\S+)/;
        next if $MAIN_CMD{$word};
        next if $test{$s};
        return 0;
    }
    return 1;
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
        return (1) if $self->bash_allowed($cmd, @tests);
        return (0, "`$cmd`은 메인 세션이 실행할 수 있는 명령(읽기 전용, git, gh, cd, 테스트 명령)이 아닙니다.");
    }
    return (1);
}

1;
