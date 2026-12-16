package Harness::ProjectsWorkspace::BashGuard;
# Bash 명령에서 파일을 만들거나 고치는 곳(리다이렉션, mkdir, cp, git clone, npm install 등)을 찾아
# PathPolicy로 검사합니다. 기존 project-guard.pl의 check_bash를 규칙 그대로 옮겼습니다.
# cd/pushd로 바뀌는 현재 폴더와 NAME=value 변수를 명령 순서대로 따라갑니다.
# 이 클래스는 Harness::BashIntent(읽기 전용 판단)와 목적이 다릅니다.
use strict;
use warnings;
use utf8;
use File::Basename qw(basename);
use Harness::ProjectsWorkspace::ShellLexer;

# policy: Harness::ProjectsWorkspace::PathPolicy (위반 사항은 이 객체에 쌓입니다)
sub new {
    my ($class, %a) = @_;
    return bless { policy => $a{policy}, lexer => Harness::ProjectsWorkspace::ShellLexer->new }, $class;
}

sub nonopt { grep { !/^-/ } @_ }

# 명령 문자열 하나를 검사합니다. $cwd는 명령을 시작하는 폴더입니다.
sub check {
    my ($self, $cmdline, $cwd) = @_;
    my $pol = $self->{policy};
    my @tok = $self->{lexer}->tokens($cmdline);
    my $dir = $cwd;
    my (@w, @redir);
    my $run = sub {
        my @words = @w;
        my @r = @redir;
        @w = (); @redir = ();
        $pol->check_path($_, $dir, 'file', "리다이렉션 쓰기") for @r;
        while (@words && $words[0] =~ /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/s) { $pol->set_var($1, $2); shift @words }
        shift @words while @words && $words[0] =~ /^(sudo|command|builtin|nohup|time|exec|env)$/;
        return unless @words;
        my $cmd  = basename(shift @words);
        my @args = @words;
        $self->command($cmd, \@args, \$dir);
    };

    for (my $k = 0; $k <= $#tok; $k++) {
        my $t = $tok[$k];
        if (ref $t) {
            my $op = $t->{op};
            if ($op =~ /^(>|>>|>\||&>|&>>|>&)$/) {
                my $nx = $tok[$k + 1];
                if (defined $nx && !ref $nx) {
                    $k++;
                    push @redir, $nx unless $nx =~ m{^(\d+|-|/dev/.*)$};
                }
            }
            elsif ($op =~ /^(<|<<|<<<|<<-)$/) { $k++ if defined $tok[$k + 1] && !ref $tok[$k + 1] }
            else { $run->() }        # ; & && || | ( )
            next;
        }
        push @w, $t;
    }
    $run->();
    return $pol;
}

# 명령 하나(이름과 인자)를 검사합니다. $dirref는 현재 폴더를 담은 참조로, cd/pushd가 바꿉니다.
sub command {
    my ($self, $cmd, $argsref, $dirref) = @_;
    my $pol  = $self->{policy};
    my @args = @$argsref;
    my $dir  = $$dirref;

    if ($cmd eq 'cd' || $cmd eq 'pushd') {
        my $t = $args[0] // $ENV{HOME};
        return if $t eq '-';
        $$dirref = $pol->norm($t, $dir);   # 해석할 수 없으면 undef: 이후 상대 경로는 판단 보류
    }
    elsif ($cmd eq 'mkdir')                       { $pol->check_path($_, $dir, 'dir', "mkdir") for nonopt(@args) }
    elsif ($cmd =~ /^(touch|tee|truncate)$/)      { $pol->check_path($_, $dir, 'file', $cmd) for nonopt(@args) }
    elsif ($cmd =~ /^(cp|mv|ln|rsync|install|ditto|scp)$/) {
        my $target;
        for my $k (0 .. $#args) {
            $target = $args[$k + 1] if $args[$k] eq '-t' || $args[$k] eq '--target-directory';
            $target = $1 if $args[$k] =~ /^--target-directory=(.+)/;
        }
        my @na = nonopt(@args);
        $target //= $na[-1] if @na >= 2;
        $pol->check_path($target, $dir, 'any', $cmd) if defined $target;
    }
    elsif ($cmd eq 'sed' && grep { /^-i/ || /^--in-place/ } @args) {
        my @na = grep { length } nonopt(@args);
        shift @na unless grep { $_ eq '-e' || $_ eq '-f' } @args;   # 첫 비옵션 인자는 스크립트
        $pol->check_path($_, $dir, 'file', "sed -i") for @na;
    }
    elsif ($cmd eq 'curl') {
        for my $k (0 .. $#args) {
            $pol->check_path($args[$k + 1], $dir, 'file', "curl -o") if $args[$k] =~ /^(-o|--output)$/ && defined $args[$k + 1];
            $pol->check_cwd($dir, "curl -O") if $args[$k] =~ /^(-O|--remote-name|-[a-zA-Z]*O[a-zA-Z]*)$/ && $args[$k] !~ /o/;
        }
    }
    elsif ($cmd eq 'wget') {
        my ($o, $p);
        for my $k (0 .. $#args) {
            $o = $args[$k + 1] if $args[$k] eq '-O';
            $p = $args[$k + 1] if $args[$k] eq '-P';
        }
        if (defined $o) { $pol->check_path($o, $dir, 'file', "wget -O") unless $o eq '-' }
        elsif (defined $p) { $pol->check_path($p, $dir, 'dir', "wget -P") }
        else { $pol->check_cwd($dir, "wget 다운로드") }
    }
    elsif ($cmd eq 'git') {
        my $sub = $args[0] // '';
        if ($sub eq 'clone') {
            my @rest = @args[1 .. $#args];
            my @pos;
            my %takes = map { $_ => 1 } qw(-b --branch --depth -o --origin -c --config --reference --separate-git-dir -j --jobs --filter -u --upload-pack --template);
            for (my $k = 0; $k <= $#rest; $k++) {
                if ($takes{$rest[$k]}) { $k++; next }
                next if $rest[$k] =~ /^-/;
                push @pos, $rest[$k];
            }
            if (@pos) {
                my $target = $pos[1];
                unless (defined $target) { ($target = basename($pos[0])) =~ s/\.git$// }
                $pol->check_path($target, $dir, 'dir', "git clone");
            }
        }
        elsif ($sub eq 'init') {
            my @na = nonopt(@args[1 .. $#args]);
            if (@na) { $pol->check_path($na[0], $dir, 'dir', "git init") } else { $pol->check_cwd($dir, "git init") }
        }
    }
    elsif ($cmd =~ /^(npm|pnpm|yarn|bun)$/) {
        return if grep { /^(-g|--global)$/ } @args;
        my $sub = $args[0] // ($cmd eq 'yarn' ? 'install' : '');
        $pol->check_cwd($dir, "$cmd $sub", $sub eq "create") if $sub =~ /^(init|create|install|i|add|ci|link|dlx|x|exec)$/;
    }
    elsif ($cmd =~ /^(npx|pnpx|bunx)$/)           { $pol->check_cwd($dir, $cmd, 1) }
    elsif ($cmd eq 'cargo' && @args && $args[0] =~ /^(new|init)$/) {
        my @na = nonopt(@args[1 .. $#args]);
        if (@na) { $pol->check_path($na[0], $dir, 'dir', "cargo $args[0]") } else { $pol->check_cwd($dir, "cargo $args[0]") }
    }
    elsif ($cmd eq 'go' && "@args" =~ /^mod init/)  { $pol->check_cwd($dir, "go mod init") }
    elsif ($cmd =~ /^(uv|poetry|deno)$/ && @args && $args[0] =~ /^(init|new|venv|add|sync)$/) {
        my @na = nonopt(@args[1 .. $#args]);
        if ($args[0] =~ /^(init|new|venv)$/ && @na) { $pol->check_path($na[0], $dir, 'dir', "$cmd $args[0]") }
        else { $pol->check_cwd($dir, "$cmd $args[0]") }
    }
    elsif ($cmd =~ /^python[0-9.]*$/ && "@args" =~ /(?:^|\s)-m\s+venv\s+(\S+)/) { $pol->check_path($1, $dir, 'dir', "python -m venv") }
    elsif ($cmd eq 'flutter' && ($args[0] // '') eq 'create') {
        my @na = nonopt(@args[1 .. $#args]);
        $pol->check_path($na[-1], $dir, 'dir', "flutter create") if @na;
    }
    elsif ($cmd eq 'swift' && "@args" =~ /^package init/) { $pol->check_cwd($dir, "swift package init") }
    elsif ($cmd eq 'unzip') {
        my $d;
        for my $k (0 .. $#args) { $d = $args[$k + 1] if $args[$k] eq '-d' }
        if (defined $d) { $pol->check_path($d, $dir, 'dir', "unzip -d") } else { $pol->check_cwd($dir, "unzip") }
    }
    elsif ($cmd eq 'tar' && @args && ($args[0] =~ /^-?[a-zA-Z]*x/ || grep { $_ eq '--extract' } @args)) {
        my $d;
        for my $k (0 .. $#args) { $d = $args[$k + 1] if $args[$k] eq '-C' || $args[$k] eq '--directory' }
        if (defined $d) { $pol->check_path($d, $dir, 'dir', "tar -x") } else { $pol->check_cwd($dir, "tar -x") }
    }
}

1;
