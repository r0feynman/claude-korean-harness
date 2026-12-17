package Harness::BashIntent;
# Bash 명령이 읽기만 하는지 판단합니다. 확실히 읽기 전용인 명령만 1을 돌려주고,
# 조금이라도 애매하면 0(바꿀 수 있음)을 돌려줍니다.
#
# 셸 문법도 일부 이해합니다.
# - for, while, if 같은 제어 구문은 키워드를 떼고 안쪽 명령만 판단합니다.
# - $(...)와 `...` 안의 명령도 같은 기준으로 판단합니다. 겹친 $(...)는 판단하지 않고 0으로 봅니다.
# - awk는 프로그램 안에 파일 출력(>), 파이프(|), system()이 없을 때만 읽기 전용으로 봅니다.
# - `명령 --version`, `명령 --help`처럼 인자가 그것 하나뿐이면 읽기 전용으로 봅니다.
# - perl -e와 python -c 한 줄 코드는 파일을 쓰거나 지우거나 다른 명령을 부르는 함수가 없을 때만
#   읽기 전용으로 봅니다. 함수 이름으로 판단하는 어림 검사라서, 코드가 부르는 모듈 안까지는 보지 않습니다.
#   스크립트 파일을 실행하는 경우(perl a.pl, python3 a.py)는 내용을 볼 수 없으므로 0으로 봅니다.
# - env는 옵션 없이 VAR=값만 붙인 경우 뒤의 명령을 같은 기준으로 판단합니다.
# - sed는 스크립트를 명령 단위로 읽어 w/W(파일 쓰기), e(명령 실행)가 없을 때만 읽기 전용으로 봅니다.
# - sort -o, 위치 인자가 둘인 uniq와 xxd(두 번째가 출력 파일), xxd -r, git --output은 쓰기로 봅니다.
use strict;
use warnings;

my %READ_ONLY = map { $_ => 1 } qw(
    : ls cat head tail grep egrep fgrep rg find wc pwd echo printf which type file stat du df date
    jq read sort uniq cut tr diff cmp basename dirname realpath readlink true false test [ [[ less more
    tree whoami id uname printenv shasum md5 column nl od xxd hexdump
);
my %GIT_READ = map { $_ => 1 } qw(status log diff show rev-parse ls-files blame describe shortlog reflog);
# 뒤에 오는 명령을 감싸기만 하는 셸 키워드입니다. 떼고 나머지를 판단합니다.
my %PREFIX_KEYWORD = map { $_ => 1 } (qw(do then else elif if while until ! time), "{");
# 구문을 닫기만 하는 셸 키워드입니다. 뒤에 붙는 입력 리다이렉션(done < a.txt)도 읽기입니다.
my %CLOSE_KEYWORD = map { $_ => 1 } (qw(done fi esac), "}", ")");

sub new { bless {}, shift }

sub is_read_only {
    my ($self, $cmd) = @_;
    return 1 unless defined $cmd && $cmd =~ /\S/;
    # 작은따옴표 안은 셸이 해석하지 않으므로 치환 검사에서 뺍니다.
    (my $unquoted = $cmd) =~ s/'[^']*'/''/g;
    my ($rest, @inner) = _substitutions($unquoted);
    for my $inner (@inner) {
        return 0 unless defined $inner && $self->is_read_only($inner);
    }
    # 치환 자리는 빈 문자열로 바꾼 뒤 나머지를 판단합니다 (예: head=$(git rev-parse HEAD)).
    my $plain = _strip_quotes($rest);
    # 파일로 내보내는 리다이렉션이 있으면 바꾸는 명령으로 봅니다 (/dev/null과 2>&1은 예외).
    (my $r = $plain) =~ s{\d?>&\d|\d?>>?\s*/dev/null}{}g;
    return 0 if $r =~ />/;
    for my $seg (split /\|\||&&|[;|\n]/, $plain) {
        return 0 unless _segment_read_only($seg, $cmd);
    }
    return 1;
}

# $(...)와 `...` 안의 명령을 꺼내고, 그 자리를 ""로 바꾼 문자열과 함께 돌려줍니다.
# 겹쳐 있어 꺼낼 수 없으면 undef를 넣어 판단을 거부합니다.
sub _substitutions {
    my ($s) = @_;
    my @inner;
    push @inner, $1 while $s =~ s/\$\(([^()]*)\)/""/;
    push @inner, $1 while $s =~ s/`([^`]*)`/""/;
    push @inner, undef if $s =~ /\$\(|`/;
    return ($s, @inner);
}

sub _segment_read_only {
    my ($seg, $raw) = @_;
    my @w = grep { length } split /\s+/, $seg;
    while (@w) {
        if ($w[0] =~ /^[A-Za-z_][A-Za-z0-9_]*=/) { shift @w; next }   # VAR=값 접두어
        if ($PREFIX_KEYWORD{ $w[0] })           { shift @w; next }
        if ($w[0] =~ s/^\(+//) { shift @w unless length $w[0]; next }  # (cd x && ls) 같은 묶음
        last;
    }
    return 1 unless @w;
    return 1 if $CLOSE_KEYWORD{ $w[0] };
    my $cmd = $w[0];
    $cmd =~ s/\)+$//;
    $cmd =~ s{.*/}{};
    return 1 if $cmd eq 'cd';
    # for 변수 in 목록: 반복 변수에 값을 넣을 뿐입니다. 목록 안의 치환은 is_read_only가 이미 검사했습니다.
    return 1 if $cmd eq 'for' && @w >= 2 && $w[1] =~ /^[A-Za-z_][A-Za-z0-9_]*$/;
    # 버전이나 도움말만 보는 명령입니다 (예: claude --version).
    return 1 if @w == 2 && $w[1] =~ /^(?:--version|--help|-V)$/;
    return _env_read_only(\@w, $raw) if $cmd eq 'env';
    return _perl_read_only(\@w, $raw) if $cmd eq 'perl';
    return _python_read_only(\@w, $raw) if $cmd =~ /^python(?:3(?:\.\d+)?)?$/;
    if ($cmd eq 'git') {
        my ($sub) = grep { !/^-/ } @w[1 .. $#w];
        return 0 unless defined $sub;
        # --output은 결과를 파일로 씁니다 (--output-indicator-* 같은 표시 옵션은 제외).
        return 0 if grep { /^--output(?:=|$)/ } @w;
        return 1 if $GIT_READ{$sub};
        return 1 if $sub eq 'branch' && !grep { /^-[dDmMcC]$|^--(delete|move|copy)/ || !/^-/ } @w[2 .. $#w];
        return 1 if $sub eq 'remote' && !grep { /^(add|remove|rm|rename|set-url)$/ } @w;
        return 0;
    }
    if ($cmd eq 'gh') {
        return 1 if @w >= 3 && $w[1] =~ /^(pr|issue|repo|run|release)$/ && $w[2] =~ /^(view|list|status|diff|checks)$/;
        return 1 if ($w[1] // '') eq 'auth' && ($w[2] // '') eq 'status';
        return 0;
    }
    return _sed_read_only(\@w, $raw) if $cmd eq 'sed';
    return _sort_read_only(\@w) if $cmd eq 'sort';
    return _positional_count(\@w, qr{^-[fsw]$|^--(?:skip-fields|skip-chars|check-chars)$}) < 2 ? 1 : 0 if $cmd eq 'uniq';
    if ($cmd eq 'xxd') {
        return 0 if grep { /^-+r/ } @w;    # -r(-revert)은 16진수를 되돌려 파일에 씁니다.
        return _positional_count(\@w, qr{^-(?:c|cols|g|groupsize|l|len|o|offset|s|seek|n|name|R)$}) < 2 ? 1 : 0;
    }
    if ($cmd eq 'find') { return (grep { /^-(delete|exec|execdir|ok|fprint)/ } @w) ? 0 : 1 }
    if ($cmd =~ /^[gnm]?awk$/) {
        return 0 if grep { /^-i/ || /^--inplace/ } @w;
        # 따옴표로 감싼 awk 프로그램은 $seg에서 지워졌으므로 원래 명령에서 확인합니다.
        my @programs = $raw =~ /'([^']*)'|"((?:\\.|[^"\\])*)"/g;
        return 0 if grep { defined && /[>|]|\bsystem\s*\(/ } @programs;
        return 1;
    }
    return $READ_ONLY{$cmd} ? 1 : 0;
}

# env [VAR=값 ...] 명령: 뒤의 명령을 같은 기준으로 판단합니다. 명령이 없으면 환경 변수만 출력하므로 읽기입니다.
# env의 옵션(-i, -u, -S, -- 등)은 판단하지 않고 0으로 봅니다.
sub _env_read_only {
    my ($w, $raw) = @_;
    my @rest = @$w[1 .. $#$w];
    for my $a (@rest) {
        next if $a =~ /^[A-Za-z_][A-Za-z0-9_]*=/;
        return 0 if $a =~ /^-/;
        last;
    }
    return _segment_read_only(join(' ', @rest), $raw);
}

# sort는 -o(--output)로 결과를 파일에 쓰고, --compress-program으로 다른 명령을 부릅니다.
# 긴 옵션은 줄여 쓸 수 있으므로(--out=x) 앞부분이 맞으면 막습니다.
sub _sort_read_only {
    my ($w) = @_;
    for my $a (@$w[1 .. $#$w]) {
        last if $a eq '--';
        if ($a =~ /^--([^=]+)/) {
            my $name = $1;
            return 0 if grep { index($_, $name) == 0 } qw(output compress-program);
            next;
        }
        next unless $a =~ /^-(.+)/;
        for my $c (split //, $1) {
            return 0 if $c eq 'o';
            last if $c =~ /[ktST]/;    # 뒤의 글자는 이 옵션의 값입니다 (예: -t,).
        }
    }
    return 1;
}

# 옵션이 아닌 인자 수를 셉니다. $takes_arg에 맞는 옵션은 다음 인자를 값으로 가져갑니다.
# uniq와 xxd는 두 번째 위치 인자를 출력 파일로 씁니다.
sub _positional_count {
    my ($w, $takes_arg) = @_;
    my ($n, $skip, $opts) = (0, 0, 1);
    for my $a (@$w[1 .. $#$w]) {
        if ($skip) { $skip = 0; next }
        if ($opts && $a eq '--') { $opts = 0; next }
        if ($opts && $a =~ /^-./) { $skip = $a =~ $takes_arg; next }
        $n++;
    }
    return $n;
}

# sed는 -i(그 자리 고침), -f(볼 수 없는 스크립트 파일), 스크립트 안의 w/W(파일 쓰기)와 e(명령 실행),
# s 명령의 w, e 플래그가 있으면 0입니다. 따옴표로 감싼 스크립트는 $seg에서 지워졌으므로,
# 원래 명령($raw)에서 sed가 나오는 곳마다 인자를 다시 읽어 검사합니다. 다른 sed까지 함께 보므로 더 엄격해질 뿐입니다.
sub _sed_read_only {
    my ($w, $raw) = @_;
    my $found = 0;
    while ($raw =~ /(?:^|[\s;&|(`])(?:\S*\/)?sed(?=[\s;&|)`]|$)/g) {
        $found = 1;
        return 0 unless _sed_args_read_only(_shell_words(substr $raw, pos $raw));
    }
    return $found;
}

# 셸 인자를 따옴표를 풀어 읽습니다. 따옴표 밖의 ; & | ( ) ` < > 줄바꿈에서 멈춥니다.
# 닫히지 않은 따옴표나 변수 치환($x, "$x", $(...))처럼 값을 알 수 없는 인자는 undef로 돌려줍니다.
sub _shell_words {
    my ($s) = @_;
    my (@words, $cur);
    my $unknown = qr/\$[\w{(@*#?!\$-]/;
    while (length $s) {
        if ($s =~ s/^[^\S\n]+//) { push @words, $cur if defined $cur; undef $cur; next }
        last if $s =~ /^[;&|()`<>\n]/;
        if ($s =~ s/^'([^']*)'//) { $cur .= $1; next }
        if ($s =~ s/^"((?:\\.|[^"\\])*)"//s) {
            my $q = $1;
            return (@words, undef) if $q =~ $unknown;
            $q =~ s/\\([\\"\$`\n])/$1/g;
            $cur .= $q;
            next;
        }
        if ($s =~ s/^\\(.?)//s) { $cur .= $1; next }
        return (@words, undef) if $s =~ /^['"]/;
        $s =~ s/^([^\s'"\\;&|()`<>]+)//;
        return (@words, undef) if ($1 . substr($s, 0, 1)) =~ $unknown;
        $cur .= $1;
    }
    push @words, $cur if defined $cur;
    return @words;
}

# sed 인자에서 스크립트를 모아 검사합니다. -e(--expression)가 없으면 첫 위치 인자가 스크립트입니다.
sub _sed_args_read_only {
    my @args = @_;
    return 0 if grep { !defined } @args;
    my (@scripts, @pos);
    my $opts = 1;
    while (@args) {
        my $a = shift @args;
        if (!$opts || $a !~ /^-./) { push @pos, $a; next }
        if ($a eq '--') { $opts = 0; next }
        if ($a =~ /^--([^=]+)(?:=(.*))?$/s) {
            my ($name, $val) = ($1, $2);
            return 0 if grep { index($_, $name) == 0 } qw(file in-place);
            if (index('expression', $name) == 0) {
                $val //= shift @args;
                return 0 unless defined $val;
                push @scripts, $val;
            }
            shift @args if index('line-length', $name) == 0 && !defined $val;
            next;
        }
        my @c = split //, substr($a, 1);
        while (@c) {
            my $c = shift @c;
            return 0 if $c =~ /[iIf]/;    # -i, -I(BSD): 그 자리 고침, -f: 스크립트 파일
            next unless $c =~ /[el]/;      # -e 스크립트, -l 줄 길이는 값을 가져갑니다.
            my $val = @c ? join('', @c) : shift @args;
            return 0 unless defined $val;
            push @scripts, $val if $c eq 'e';
            last;
        }
    }
    push @scripts, $pos[0] if !@scripts && @pos;
    return 0 unless @scripts;
    return (grep { _sed_script_writes($_) } @scripts) ? 0 : 1;
}

# sed 스크립트를 명령 단위로 읽어 w, W, e 명령과 s 명령의 w, e 플래그를 찾습니다.
# 읽을 수 없는 스크립트도 1(쓸 수 있음)로 봅니다.
sub _sed_script_writes {
    my ($s) = @_;
    pos($s) = 0;
    while (1) {
        $s =~ /\G[\s;]*/gc;
        last if pos($s) >= length $s;
        my $addr = _sed_address(\$s, 0);
        return 1 unless defined $addr;
        if ($addr && $s =~ /\G\s*,\s*/gc) {
            return 1 unless _sed_address(\$s, 1);
        }
        $s =~ /\G[\s!]*/gc;
        return 1 unless $s =~ /\G(.)/gcs;
        my $c = $1;
        return 1 if $c =~ /[wWe]/;
        next if $c =~ /[{}=dDgGhHnNpPxzF]/;
        if ($c =~ /[qQlL]/) { $s =~ /\G[^\S\n]*\d*/gc; next }
        if ($c =~ /[aic]/) { $s =~ /\G(?:\\.|[^\\\n])*/gcs; next }    # 줄 끝까지 넣을 글입니다.
        if ($c =~ /[rR#]/) { $s =~ /\G[^\n]*/gc; next }              # 읽을 파일 이름, 주석
        if ($c =~ /[btTv:]/) { $s =~ /\G[^;\n]*/gc; next }           # 이름표
        if ($c eq 's' || $c eq 'y') {
            return 1 unless $s =~ /\G([^\\\n])/gc;
            my $d = $1;
            return 1 unless _sed_skip_delimited(\$s, $d, $c eq 's') && _sed_skip_delimited(\$s, $d, 0);
            if ($c eq 's') {
                $s =~ /\G[gpiImM0-9]*/gc;
                return 1 if $s =~ /\G[we]/gc;
            }
            next;
        }
        return 1;
    }
    return 0;
}

# 주소 하나를 읽습니다. 읽었으면 1, 없으면 0, 틀린 주소면 undef입니다. 두 번째 주소는 +N, ~N도 받습니다.
sub _sed_address {
    my ($s, $second) = @_;
    return 1 if $$s =~ /\G(?:\d+(?:~\d+)?|\$)/gc;
    return 1 if $second && $$s =~ /\G[+~]\d+/gc;
    my $d;
    if    ($$s =~ /\G\//gc)      { $d = '/' }
    elsif ($$s =~ /\G\\(.)/gcs)  { $d = $1 }
    else                         { return $second ? undef : 0 }
    return undef unless _sed_skip_delimited($s, $d, 1);
    $$s =~ /\G[IM]*/gc;
    return 1;
}

# 구분 문자 $d까지 건너뜁니다. 정규식이면 [...] 안의 구분 문자는 건너뜁니다(BSD sed 방식, GNU는 이런 정규식을 거부합니다).
sub _sed_skip_delimited {
    my ($s, $d, $regex) = @_;
    while ($$s =~ /\G(.)/gcs) {
        my $c = $1;
        return 1 if $c eq $d;
        if ($c eq '\\') { return 0 unless $$s =~ /\G./gcs; next }
        next unless $regex && $c eq '[';
        $$s =~ /\G\^?\]?/gc;
        return 0 unless $$s =~ /\G(?:\[([:.=]).*?\1\]|[^\]])*\]/gcs;
    }
    return 0;
}

# perl은 -e(-E) 한 줄 코드일 때만 판단합니다. -i(파일을 그 자리에서 고침)가 있으면 0입니다.
# 코드는 따옴표가 지워진 $seg가 아니라 원래 명령 전체($raw)에서 찾습니다. 다른 부분까지 함께 검사하므로 더 엄격해질 뿐입니다.
sub _perl_read_only {
    my ($w, $raw) = @_;
    my @args = @$w[1 .. $#$w];
    return 1 if @args == 1 && $args[0] eq '-v';
    my ($has_code, $skip) = (0, 0);
    # perl은 -e 코드 뒤에 오는 스위치도 읽습니다(perl -pe '…' -i f). 그래서 첫 일반 인자까지 모두 살핍니다.
    for my $a (@args) {
        if ($skip) { $skip = 0; next }      # 바로 앞 -e의 코드 인자입니다.
        last if $a eq '--';
        unless ($a =~ /^-(.+)/) {
            last if $has_code;              # -e 뒤의 일반 인자는 입력 파일입니다.
            return 0;                       # -e보다 앞에 스크립트 파일이 오면 판단하지 않습니다.
        }
        my @c = split //, $1;
        while (@c) {
            my $c = shift @c;
            return 0 if $c eq 'i';
            if ($c eq 'e' || $c eq 'E') { $has_code = 1; $skip = !@c; last }    # -e'코드'처럼 붙어 있으면 건너뛸 인자가 없습니다.
            last if $c =~ /[IMmxdDCF]/;    # 뒤의 글자는 이 스위치의 값입니다 (예: -Ilib).
            next unless $c =~ /[0l]/;      # -l과 -0 뒤에는 8진수 값이 붙을 수 있습니다 (예: -l012, -0777).
            last if $c eq '0' && @c && $c[0] eq 'x';    # -0x1F처럼 16진수 값이면 나머지가 모두 값입니다.
            shift @c while @c && $c[0] =~ /[0-7]/;
        }
    }
    return 0 unless $has_code;
    return 0 if $raw =~ /`/;
    return 0 if $raw =~ /\b(?:sysopen|unlink|rename|mkdir|rmdir|symlink|link|chmod|chown|utime|truncate
        |system|exec|qx|readpipe|open2|open3|fork|kill|syscall|dbmopen|copy|move|make_path|mkpath|remove_tree|rmtree
        |write_file|spew\w*|tempfile|getstore|mirror)\b/x;
    return 0 if $raw =~ /\$\^I/;    # $^I에 값을 넣으면 코드 안에서 -i처럼 그 자리 고침이 켜집니다.
    # open은 읽기에도 쓰므로, 쓰기(>, >>, +<)나 명령 연결(|) 모드일 때만 막습니다. q(>), qq{>}처럼 적은 모드도 봅니다.
    return 0 if $raw =~ /\bopen\b/ && $raw =~ /['"]\s*\+?\s*[>|]|\|\s*['"]|['"]\+<|\bqq?\s*[^\w\s]\s*\+?\s*[>|]/;
    return 1;
}

# python은 -c 한 줄 코드일 때만 판단합니다. -m(모듈 실행)이나 스크립트 파일은 0입니다.
sub _python_read_only {
    my ($w, $raw) = @_;
    my $has_code = 0;
    for my $a (@$w[1 .. $#$w]) {
        return 0 unless $a =~ /^-([A-Za-z]+)$/;
        return 0 if $1 =~ /m/;
        if ($1 =~ /c$/) { $has_code = 1; last }
    }
    return 0 unless $has_code;
    return 0 if $raw =~ /`/;
    # 화면 출력인 sys.stdout.write와 sys.stderr.write는 쓰기 검사에서 뺍니다.
    (my $code = $raw) =~ s/\bsys\.std(?:out|err)\.write\b//g;
    return 0 if $code =~ /\b(?:os\.(?:remove|unlink|rename|replace|renames|mkdir|makedirs|rmdir|removedirs|system|popen
        |chmod|chown|symlink|link|truncate|utime|exec\w*|spawn\w*|posix_spawn\w*|write)|shutil|subprocess|pty|exec|eval
        |__import__|write\w*|unlink|mkdir|touch|rename|rmdir|symlink_to|hardlink_to|chmod|sqlite3|tempfile|urlretrieve
        |extract\w*|save\w*|to_(?:csv|json|excel|parquet|pickle|sql|feather|html|latex|markdown|hdf|stata|orc))\b/x;
    # pathlib의 Path.replace는 파일 이름을 바꿉니다. 문자열 replace와 구분하려고 Path가 있을 때만 막습니다.
    return 0 if $code =~ /\bPath\b/ && $code =~ /\.replace\s*\(/;
    # open은 읽기에도 쓰므로, 모드 문자열에 w, a, x, +가 있을 때만 막습니다.
    return 0 if $code =~ /\bopen\s*\(/ && $code =~ /['"][rbtU]*[wax+][rbtU+]*['"]/;
    return 1;
}

sub _strip_quotes {
    my ($s) = @_;
    $s =~ s/'[^']*'/''/g;
    $s =~ s/"(?:\\.|[^"\\])*"/""/g;
    return $s;
}

1;
