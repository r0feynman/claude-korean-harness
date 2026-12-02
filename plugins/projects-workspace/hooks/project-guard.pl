#!/usr/bin/perl
# projects-workspace 플러그인 — PreToolUse 가드
# 작업 폴더(CLAUDE_PROJECT_DIR) 안에서 Projects/<kebab-case-name>/ 바깥에 파일을 만들거나 고치려는
# Write / Edit / MultiEdit / NotebookEdit / Bash 호출을 차단한다 (exit 2).
# 작업 폴더에 .claude/projects-workspace 파일이 있을 때만 동작한다 (켜는 방법은 README 참고).
# 작업 폴더 바깥 경로(임시 폴더, 홈 설정 등)는 관여하지 않는다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use File::Basename qw(dirname basename);
use Cwd qw(abs_path);

my ($ROOT, $PROJ);   # 입력을 읽은 뒤 정한다
my $KEBAB = qr/^[a-z0-9]+(?:-[a-z0-9]+)*$/;
# 작업 폴더 최상위에서 예외로 허용하는 항목 (하네스/설정 파일)
my %ROOT_ALLOW = map { $_ => 1 } qw(.claude CLAUDE.md CLAUDE.local.md .mcp.json .gitignore Projects);

my $raw = do { local $/; <STDIN> };
my $in  = eval { decode_json($raw) };
exit 0 unless ref $in eq "HASH";

my $root = $ENV{CLAUDE_PROJECT_DIR} || $in->{cwd} || "";
exit 0 unless length $root;
$ROOT = abs_path($root) // $root;
exit 0 unless -e "$ROOT/.claude/projects-workspace";   # 켜진 작업 폴더에서만 동작
$PROJ = "$ROOT/Projects";

my $tool = $in->{tool_name}  // '';
my $ti   = $in->{tool_input} // {};
my $cwd  = $in->{cwd} || $ROOT;
my @violations;
my %VARS;   # 같은 명령 안에서 NAME=value 로 지정한 변수

# ---------- 경로 유틸 ----------
sub norm {
    my ($p, $base) = @_;
    return undef unless defined $p && length $p;
    return undef if !defined $base && $p !~ m{^[/~$]};
    $p =~ s/^~(?=\/|$)/$ENV{HOME}/;
    $p =~ s/\$\{?HOME\}?/$ENV{HOME}/g;
    $p =~ s/\$\{?CLAUDE_PROJECT_DIR\}?/$ROOT/g;
    $p =~ s/\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?/exists $VARS{$1} ? $VARS{$1} : "\$$1"/ge;
    return undef if $p =~ /[\$`*?]/;          # 해석 불가한 변수/글롭은 판단 보류
    return undef if $p !~ m{^/} && !defined $base;
    $p = "$base/$p" unless $p =~ m{^/};
    my @out;
    for my $c (split m{/}, $p) {
        next if $c eq '' || $c eq '.';
        if ($c eq '..') { pop @out; next }
        push @out, $c;
    }
    return '/' . join('/', @out);
}

sub inside_root { my $a = shift; return $a eq $ROOT || index($a, "$ROOT/") == 0 }

# 파일/폴더 경로 하나를 검사. $kind: 'file' | 'dir' | 'any'
sub check_path {
    my ($p, $base, $kind, $why) = @_;
    my $abs = norm($p, $base);
    return unless defined $abs && inside_root($abs);
    return if $abs eq $ROOT;
    my @c = split m{/}, substr($abs, length($ROOT) + 1);
    if ($c[0] ne 'Projects') {
        return if $ROOT_ALLOW{$c[0]} && ($c[0] eq '.claude' || @c == 1);
        push @violations, "$why → $abs (Projects/ 바깥)";
        return;
    }
    return if @c == 1;                                   # Projects 폴더 자체
    if ($c[1] !~ $KEBAB) {
        push @violations, "$why → $abs (프로젝트 폴더명 '$c[1]'이 kebab-case가 아님)";
        return;
    }
    if (@c == 2 && $kind eq 'file') {
        push @violations, "$why → $abs (Projects/ 바로 아래에는 파일을 둘 수 없음, 프로젝트 폴더 안에 두세요)";
    }
}

# 현재 폴더에 결과물을 만드는 명령(npm init, git init 등)은 cwd가 프로젝트 폴더 안이어야 함
sub check_cwd {
    my ($dir, $why, $scaffold) = @_;
    return unless defined $dir;
    return unless inside_root($dir);
    return if $scaffold && $dir eq $PROJ;   # Projects/ 에서 create-* 로 새 프로젝트 폴더 생성은 허용
    if (index($dir, "$PROJ/") == 0) {
        my ($name) = substr($dir, length($PROJ) + 1) =~ m{^([^/]+)};
        return if $name =~ $KEBAB;
        push @violations, "$why (cwd: $dir, 프로젝트 폴더명 '${name}'이 kebab-case가 아님)";
        return;
    }
    push @violations, "$why (cwd: $dir 는 Projects/<프로젝트>/ 바깥)";
}

# ---------- Bash 파서 ----------
sub strip_heredocs {
    my ($s) = @_;
    my $out = '';
    while ($s =~ /<<-?[ \t]*(['"]?)([A-Za-z_][A-Za-z0-9_]*)\1/) {
        my ($delim, $pre, $rest) = ($2, $` . $&, $');
        my $nl = index($rest, "\n");
        if ($nl < 0) { return $out . $pre . $rest }
        $out .= $pre . substr($rest, 0, $nl + 1);
        my $body = substr($rest, $nl + 1);
        $s = ($body =~ /^[ \t]*\Q$delim\E[ \t]*(?:\n|$)/m) ? $' : '';
    }
    return $out . $s;
}

sub tokenize {
    my ($s) = @_;
    my (@t, $cur);
    my ($i, $n) = (0, length $s);
    my $flush = sub { push @t, $cur if defined $cur; undef $cur };
    while ($i < $n) {
        my $c = substr($s, $i, 1);
        if ($c eq "'") {
            my $j = index($s, "'", $i + 1); $j = $n if $j < 0;
            $cur = ($cur // '') . substr($s, $i + 1, $j - $i - 1); $i = $j + 1; next;
        }
        if ($c eq '"') {
            my ($j, $buf) = ($i + 1, '');
            while ($j < $n && substr($s, $j, 1) ne '"') {
                if (substr($s, $j, 1) eq '\\' && $j + 1 < $n) { $buf .= substr($s, $j + 1, 1); $j += 2; next }
                $buf .= substr($s, $j, 1); $j++;
            }
            $cur = ($cur // '') . $buf; $i = $j + 1; next;
        }
        if ($c eq '\\') {
            my $nx = substr($s, $i + 1, 1);
            $cur = ($cur // '') . $nx unless $nx eq "\n";
            $i += 2; next;
        }
        if ($c eq "\n") { $flush->(); push @t, { op => ';' }; $i++; next }
        if ($c =~ /\s/) { $flush->(); $i++; next }
        if ($c eq '#' && !defined $cur) { my $j = index($s, "\n", $i); $i = $j < 0 ? $n : $j; next }
        if ($c =~ /[;&|()<>]/) {
            $flush->();
            my $op = $c;
            my $nx = substr($s, $i + 1, 1);
            if (($c eq '>' && $nx =~ /[>|&]/) || ($c eq '&' && $nx =~ /[&>]/)
                || ($c eq '|' && $nx eq '|') || ($c eq '<' && $nx eq '<')) { $op .= $nx; $i++ }
            if (($op eq '&>' && substr($s, $i + 1, 1) eq '>') || ($op eq '<<' && substr($s, $i + 1, 1) =~ /[<-]/)) {
                $op .= substr($s, $i + 1, 1); $i++;
            }
            push @t, { op => $op }; $i++; next;
        }
        $cur = ($cur // '') . $c; $i++;
    }
    $flush->();
    return @t;
}

sub nonopt { grep { !/^-/ } @_ }

sub check_bash {
    my ($cmdline) = @_;
    my @tok = tokenize(strip_heredocs($cmdline));
    my $dir = $cwd;
    my (@w, @redir);
    my $run = sub {
        my @words = @w;
        my @r = @redir;
        @w = (); @redir = ();
        check_path($_, $dir, 'file', "리다이렉션 쓰기") for @r;
        while (@words && $words[0] =~ /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/s) { $VARS{$1} = $2; shift @words }
        shift @words while @words && $words[0] =~ /^(sudo|command|builtin|nohup|time|exec|env)$/;
        return unless @words;
        my $cmd  = basename(shift @words);
        my @args = @words;

        if ($cmd eq 'cd' || $cmd eq 'pushd') {
            my $t = $args[0] // $ENV{HOME};
            return if $t eq '-';
            $dir = norm($t, $dir);   # 해석할 수 없으면 undef: 이후 상대 경로는 판단 보류
        }
        elsif ($cmd eq 'mkdir')                       { check_path($_, $dir, 'dir', "mkdir") for nonopt(@args) }
        elsif ($cmd =~ /^(touch|tee|truncate)$/)      { check_path($_, $dir, 'file', $cmd) for nonopt(@args) }
        elsif ($cmd =~ /^(cp|mv|ln|rsync|install|ditto|scp)$/) {
            my $target;
            for my $k (0 .. $#args) {
                $target = $args[$k + 1] if $args[$k] eq '-t' || $args[$k] eq '--target-directory';
                $target = $1 if $args[$k] =~ /^--target-directory=(.+)/;
            }
            my @na = nonopt(@args);
            $target //= $na[-1] if @na >= 2;
            check_path($target, $dir, 'any', $cmd) if defined $target;
        }
        elsif ($cmd eq 'sed' && grep { /^-i/ || /^--in-place/ } @args) {
            my @na = grep { length } nonopt(@args);
            shift @na unless grep { $_ eq '-e' || $_ eq '-f' } @args;   # 첫 비옵션 인자는 스크립트
            check_path($_, $dir, 'file', "sed -i") for @na;
        }
        elsif ($cmd eq 'curl') {
            for my $k (0 .. $#args) {
                check_path($args[$k + 1], $dir, 'file', "curl -o") if $args[$k] =~ /^(-o|--output)$/ && defined $args[$k + 1];
                check_cwd($dir, "curl -O") if $args[$k] =~ /^(-O|--remote-name|-[a-zA-Z]*O[a-zA-Z]*)$/ && $args[$k] !~ /o/;
            }
        }
        elsif ($cmd eq 'wget') {
            my ($o, $p);
            for my $k (0 .. $#args) {
                $o = $args[$k + 1] if $args[$k] eq '-O';
                $p = $args[$k + 1] if $args[$k] eq '-P';
            }
            if (defined $o) { check_path($o, $dir, 'file', "wget -O") unless $o eq '-' }
            elsif (defined $p) { check_path($p, $dir, 'dir', "wget -P") }
            else { check_cwd($dir, "wget 다운로드") }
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
                    check_path($target, $dir, 'dir', "git clone");
                }
            }
            elsif ($sub eq 'init') {
                my @na = nonopt(@args[1 .. $#args]);
                if (@na) { check_path($na[0], $dir, 'dir', "git init") } else { check_cwd($dir, "git init") }
            }
        }
        elsif ($cmd =~ /^(npm|pnpm|yarn|bun)$/) {
            return if grep { /^(-g|--global)$/ } @args;
            my $sub = $args[0] // ($cmd eq 'yarn' ? 'install' : '');
            check_cwd($dir, "$cmd $sub", $sub eq "create") if $sub =~ /^(init|create|install|i|add|ci|link|dlx|x|exec)$/;
        }
        elsif ($cmd =~ /^(npx|pnpx|bunx)$/)           { check_cwd($dir, $cmd, 1) }
        elsif ($cmd eq 'cargo' && @args && $args[0] =~ /^(new|init)$/) {
            my @na = nonopt(@args[1 .. $#args]);
            if (@na) { check_path($na[0], $dir, 'dir', "cargo $args[0]") } else { check_cwd($dir, "cargo $args[0]") }
        }
        elsif ($cmd eq 'go' && "@args" =~ /^mod init/)  { check_cwd($dir, "go mod init") }
        elsif ($cmd =~ /^(uv|poetry|deno)$/ && @args && $args[0] =~ /^(init|new|venv|add|sync)$/) {
            my @na = nonopt(@args[1 .. $#args]);
            if ($args[0] =~ /^(init|new|venv)$/ && @na) { check_path($na[0], $dir, 'dir', "$cmd $args[0]") }
            else { check_cwd($dir, "$cmd $args[0]") }
        }
        elsif ($cmd =~ /^python[0-9.]*$/ && "@args" =~ /(?:^|\s)-m\s+venv\s+(\S+)/) { check_path($1, $dir, 'dir', "python -m venv") }
        elsif ($cmd eq 'flutter' && ($args[0] // '') eq 'create') {
            my @na = nonopt(@args[1 .. $#args]);
            check_path($na[-1], $dir, 'dir', "flutter create") if @na;
        }
        elsif ($cmd eq 'swift' && "@args" =~ /^package init/) { check_cwd($dir, "swift package init") }
        elsif ($cmd eq 'unzip') {
            my $d;
            for my $k (0 .. $#args) { $d = $args[$k + 1] if $args[$k] eq '-d' }
            if (defined $d) { check_path($d, $dir, 'dir', "unzip -d") } else { check_cwd($dir, "unzip") }
        }
        elsif ($cmd eq 'tar' && @args && ($args[0] =~ /^-?[a-zA-Z]*x/ || grep { $_ eq '--extract' } @args)) {
            my $d;
            for my $k (0 .. $#args) { $d = $args[$k + 1] if $args[$k] eq '-C' || $args[$k] eq '--directory' }
            if (defined $d) { check_path($d, $dir, 'dir', "tar -x") } else { check_cwd($dir, "tar -x") }
        }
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
}

# ---------- 도구별 처리 ----------
if ($tool =~ /^(Write|Edit|MultiEdit)$/) {
    check_path($ti->{file_path}, $cwd, 'file', $tool);
}
elsif ($tool eq 'NotebookEdit') {
    check_path($ti->{notebook_path}, $cwd, 'file', $tool);
}
elsif ($tool eq 'Bash') {
    check_bash($ti->{command} // '');
}

exit 0 unless @violations;

binmode STDERR, ":encoding(UTF-8)";
my $msg = "⛔ [projects-workspace] Projects/ 바깥에는 파일을 만들거나 수정할 수 없어 차단했습니다.\n";
$msg .= "  - $_\n" for @violations;
$msg .= "프로젝트가 필요한 작업이면 $PROJ/<kebab-case-name>/ 폴더를 만들고 그 안에서 작업하세요 "
      . "(Bash는 먼저 cd 하거나 절대경로 사용).\n"
      . "허용 예외: .claude/, CLAUDE.md, CLAUDE.local.md, .mcp.json, .gitignore\n";
print STDERR $msg;
exit 2;
