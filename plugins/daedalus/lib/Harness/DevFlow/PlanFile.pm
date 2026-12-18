package Harness::DevFlow::PlanFile;
# 구현 계획서(마크다운)를 읽고 검사합니다.
# 머리 칸에 단위, 종류, 선행, 파일, 테스트가 있는 첫 표를 단위 목록으로 읽고,
# "전체 테스트: `명령`" 줄을 전체 테스트 명령으로 읽습니다.
# "기준 폴더: `경로`" 줄이 있으면 계획의 파일 경로와 테스트 명령의 기준 폴더로 읽습니다.
# 코드 단위는 파일 목록에 테스트 파일(TddUnit 기준)이 하나 이상 있어야 합니다.
# 단위마다 파일을 기준 폴더와 합쳐 정규화한 저장소 루트 기준 경로를 paths(files와 같은 순서)에 둡니다.
# files는 적은 그대로 둡니다. 정규화 결과가 루트를 벗어나거나 파일이 / 로 시작하면 오류입니다.
# 선행 관계로 이어지지 않는 단위끼리 같은 파일(paths 기준)을 고치면 병렬 충돌로 봅니다.
# "## 프로젝트 명령" 절(다음 # 머리말 전까지, 코드 블록 밖)의 "- `명령 앞부분` (단위, 단위) 설명" 항목을
# commands([{ cmd, units }], 계획서 순서)로 읽습니다. 절이 없으면 빈 목록입니다.
# 꼴이 틀린 항목, 없는 단위, 낱말 하나뿐인 명령, shell로 끝나는 명령,
# 셸·인터프리터·감싸기·삭제 명령으로 시작하는 명령, 셸 특수 글자가 든 명령은 오류입니다.
use strict;
use warnings;
use utf8;
use Harness::DevFlow::TddUnit;

my %COLUMN = (단위 => 'id', 종류 => 'kind', 선행 => 'deps', 파일 => 'files', 테스트 => 'test');
my %KIND   = map { $_ => 1 } qw(코드 문서 설정);
my $TDD    = Harness::DevFlow::TddUnit->new(data => {});

# 프로젝트 명령의 첫 낱말로 쓸 수 없는 이름(셸, 인터프리터, 감싸기, 삭제 명령)입니다.
my %BANNED_HEAD = map { $_ => 1 } qw(
    sh bash zsh dash ksh fish python python3 perl ruby node deno bun php lua
    env sudo su doas rm eval exec xargs nohup nice timeout command builtin stdbuf time watch
);
my $SHELL_META = qr/[;&|<>\$`'"\\\n]/;

sub new { my ($class) = @_; bless {}, $class }

# 돌려주는 값: (계획 해시, 오류 목록). 오류가 있으면 계획은 undef입니다.
sub parse {
    my ($self, $text) = @_;
    my @lines = split /\r?\n/, $text // '';
    my @err;

    my $full = _full_test(\@lines);
    my ($base, $base_err) = _base(\@lines);
    push @err, $base_err if $base_err;
    my $units = _units(\@lines);
    if (!$units) {
        push @err, '계획 표가 없습니다. 머리 칸에 단위, 종류, 선행, 파일, 테스트가 있는 표를 적어 주세요';
    } elsif (!@$units) {
        push @err, '계획 표에 단위가 없습니다';
    } else {
        push @err, _check_units($units, $base);
    }
    push @err, '전체 테스트 줄이 없습니다. "전체 테스트: `명령`" 줄을 적어 주세요'
        unless defined $full && length $full;
    my ($commands, @cmd_err) = _commands(\@lines, $units || []);
    push @err, @cmd_err;
    return (undef, @err) if @err;
    return ({ units => $units, full_test => $full, base => $base, commands => $commands });
}

# 돌려주는 값: 선행 깊이별 단위 이름 목록의 목록. 목록 안은 표 순서를 따릅니다.
sub waves {
    my ($self, $plan) = @_;
    my %unit = map { $_->{id} => $_ } @{ $plan->{units} };
    my (%depth, @waves);
    push @{ $waves[ _depth($_->{id}, \%unit, \%depth) ] }, $_->{id} for @{ $plan->{units} };
    return [ grep { defined } @waves ];
}

sub _depth {
    my ($id, $unit, $depth) = @_;
    return $depth->{$id} if defined $depth->{$id};
    $depth->{$id} = 0;    # 순환이 있어도 멈추도록 먼저 0을 적습니다
    my $d = 0;
    for my $dep (grep { $unit->{$_} } @{ $unit->{$id}{deps} }) {
        my $n = _depth($dep, $unit, $depth) + 1;
        $d = $n if $n > $d;
    }
    return $depth->{$id} = $d;
}

# ---- 읽기 ----

sub _strip {
    my ($v) = @_;
    $v //= '';
    $v =~ s/^\s+|\s+$//g;
    $v = $1 if $v =~ /^`(.*)`$/s;
    $v =~ s/^\s+|\s+$//g;
    return $v;
}

sub _list {
    my ($v) = @_;
    return [] if _strip($v) eq '-';
    return [ grep { length && $_ ne '-' } map { _strip($_) } split /,/, $v // '' ];
}

sub _cells {
    my ($line) = @_;
    $line =~ s/^\s*\|//;
    $line =~ s/\|\s*$//;
    return map { _strip($_) } split /\|/, $line, -1;
}

sub _line_value {
    my ($lines, $label) = @_;
    for (@$lines) {
        return _strip($1) if /^\s*$label\s*:\s*(.*)$/;
    }
    return undef;
}

sub _full_test { _line_value($_[0], qr/전체\s*테스트/) }

# 돌려주는 값: (기준 폴더, 오류). 줄이 없으면 빈 문자열입니다.
# 앞의 ./ 와 끝의 / 를 떼고, . 은 빈 문자열로 봅니다.
sub _base {
    my ($lines) = @_;
    my $v = _line_value($lines, qr/기준\s*폴더/) // '';
    return ('', "기준 폴더 '${v}'는 절대 경로입니다. 저장소 안의 상대 경로(예: plugins/daedalus)로 적습니다")
        if $v =~ m{^/};
    return ('', "기준 폴더 '${v}'에 ..이 들어 있습니다. 저장소 안의 상대 경로로 적습니다")
        if $v =~ m{(?:^|/)\.\.(?:/|$)};
    $v =~ s{^(?:\./)+}{};
    $v =~ s{/+$}{};
    $v = '' if $v eq '.';
    return ($v);
}

# 계획 표를 찾아 단위 목록을 돌려줍니다. 표가 없으면 undef입니다.
sub _units {
    my ($lines) = @_;
    my $i = 0;
    while ($i < @$lines) {
        if ($lines->[$i] !~ /^\s*\|/) { $i++; next }
        my @block;
        push @block, $lines->[$i++] while $i < @$lines && $lines->[$i] =~ /^\s*\|/;
        my @head = _cells(shift @block);
        my %col;
        for my $n (0 .. $#head) { $col{ $COLUMN{ $head[$n] } } = $n if $COLUMN{ $head[$n] } }
        next if keys %col < keys %COLUMN;

        my @units;
        for my $row (@block) {
            next if $row =~ /^[\s|:\-]*$/;    # 구분 줄
            my @c = _cells($row);
            push @units, {
                id    => $c[ $col{id} ] // '',
                kind  => $c[ $col{kind} ] // '',
                deps  => _list($c[ $col{deps} ]),
                files => _list($c[ $col{files} ]),
                test  => $c[ $col{test} ] // '',
            };
        }
        return \@units;
    }
    return undef;
}

# "## 프로젝트 명령" 절의 목록 항목을 읽고 검사합니다. 코드 블록(``` 또는 ~~~) 안은 보지 않습니다.
# 돌려주는 값: (명령 목록, 오류 목록). 명령 목록은 [{ cmd, units }]이고 계획서 순서를 따릅니다.
sub _commands {
    my ($lines, $units) = @_;
    my %unit = map { $_->{id} => 1 } @$units;
    my (@cmds, @err);
    my ($in, $fence) = (0, '');
    for my $line (@$lines) {
        if ($line =~ /^\s*(```+|~~~+)/) {
            my $mark = substr $1, 0, 3;
            $fence = !length $fence ? $mark : $fence eq $mark ? '' : $fence;
            next;
        }
        next if length $fence;
        if ($line =~ /^\s*#/) {
            $in = $line =~ /^\s*#+\s*프로젝트\s*명령\s*$/ ? 1 : 0;
            next;
        }
        next unless $in && $line =~ /^\s*[-*+]\s+(.*?)\s*$/;
        my $item = $1;
        my ($cmd, $list) = $item =~ /^`([^`]*)`\s*\(([^()]*)\)(?:\s.*)?$/;
        if (!defined $cmd) {
            push @err, "프로젝트 명령 줄 '${item}'의 꼴이 틀렸습니다. "
                . '"- `명령 앞부분` (단위, 단위) 설명" 꼴로 적습니다(설명은 없어도 됩니다)';
            next;
        }
        $cmd =~ s/\s+/ /g;
        $cmd =~ s/^ | $//g;
        my @u = grep { length } map { _strip($_) } split /,/, $list;
        my @bad = _check_command($cmd);
        if (!@u) {
            push @bad, "프로젝트 명령 '${cmd}'에 단위가 비어 있습니다. 괄호 안에 쓸 단위를 적습니다";
        }
        push @bad, "프로젝트 명령 '${cmd}': 계획 표에 없는 단위 $_" for grep { !$unit{$_} } @u;
        push @err, @bad;
        push @cmds, { cmd => $cmd, units => \@u } unless @bad;
    }
    return (\@cmds, @err);
}

# 명령 앞부분 하나를 검사합니다. 돌려주는 값: 오류 목록(셸 특수 글자가 있으면 그 오류 하나만).
sub _check_command {
    my ($cmd) = @_;
    return ("프로젝트 명령 '${cmd}'에 셸 특수 글자가 있습니다. "
        . q{; & | < > $ ` ' " \ 와 줄바꿈은 쓸 수 없습니다}) if $cmd =~ $SHELL_META;
    my @w = split / /, $cmd;
    return ("프로젝트 명령 '${cmd}'은 낱말이 하나뿐입니다. 하위 명령까지 적어 범위를 좁힙니다(예: adb shell input tap)")
        if @w < 2;
    my @err;
    push @err, "프로젝트 명령 '${cmd}'은 shell로 끝납니다. 기기 쪽 셸 전체를 여는 앞부분이라 쓸 수 없습니다. 그 뒤의 명령까지 적습니다"
        if $w[-1] eq 'shell';
    my $head = (split m{/}, $w[0])[-1] // '';
    push @err, "프로젝트 명령 '${cmd}'의 첫 낱말 ${head}은 셸, 인터프리터, 감싸기, 삭제 명령이라 선언할 수 없습니다"
        if $BANNED_HEAD{$head};
    return @err;
}

# ---- 검사 ----

sub _check_units {
    my ($units, $base) = @_;
    my (@err, %seen);
    for my $u (@$units) {
        my $id = $u->{id};
        push @err, _set_paths($u, $base);
        push @err, "단위 이름 '${id}'이 형식에 맞지 않습니다. 영문자로 시작하고 영문자, 숫자, _, -만 씁니다"
            unless $id =~ /^[A-Za-z][A-Za-z0-9_-]*$/;
        push @err, "단위 이름이 중복됩니다: $id" if $seen{$id}++ == 1;
        push @err, "$id: 종류 '$u->{kind}'은 코드, 문서, 설정 중 하나여야 합니다" unless $KIND{ $u->{kind} };
        if ($u->{kind} eq '코드') {
            push @err, "$id: 코드 단위에 테스트 명령이 없습니다" unless length $u->{test};
            if (!@{ $u->{files} }) {
                push @err, "$id: 코드 단위에 파일이 없습니다";
            } elsif (!grep { $TDD->is_test_file($_) } @{ $u->{files} }) {
                push @err, "${id}은 코드 단위인데 파일 목록에 테스트 파일이 없습니다. "
                    . '테스트 파일(예: t/x.t, tests/test_x.py)을 함께 적습니다';
            }
        }
    }
    my %unit = map { $_->{id} => $_ } @$units;
    for my $u (@$units) {
        push @err, "$u->{id}: 없는 선행 단위 $_" for grep { !$unit{$_} } @{ $u->{deps} };
    }
    my @cycle = _cycle($units, \%unit);
    return (@err, '선행 순환: ' . join(' → ', @cycle)) if @cycle;
    return (@err, _conflicts($units, \%unit));
}

# 단위의 files를 기준 폴더와 합쳐 정규화한 루트 기준 경로를 {paths}에 둡니다.
# 돌려주는 값: 오류 목록. 오류가 난 파일은 paths에 적은 그대로 둡니다.
sub _set_paths {
    my ($u, $base) = @_;
    my @err;
    $u->{paths} = [];
    for my $f (@{ $u->{files} }) {
        my ($p, $why) = _root_path($base, $f);
        push @{ $u->{paths} }, $p // $f;
        push @err, "$u->{id}: 파일 '${f}'${why}" if $why;
    }
    return @err;
}

# 돌려주는 값: (루트 기준 경로) 또는 (undef, 오류 문장 뒷부분).
# . 과 빈 칸을 지우고 .. 은 앞 칸과 함께 지웁니다.
sub _root_path {
    my ($base, $file) = @_;
    return (undef, '는 절대 경로입니다. 기준 폴더 기준 상대 경로로 적습니다') if $file =~ m{^/};
    my @out;
    for my $part (split m{/}, length $base ? "$base/$file" : $file) {
        next if $part eq '' || $part eq '.';
        if ($part ne '..') { push @out, $part; next }
        return (undef, '가 저장소 루트를 벗어납니다. 기준 폴더에서 저장소 루트 안을 가리키도록 적습니다')
            unless @out;
        pop @out;
    }
    return (undef, '는 저장소 루트 자체를 가리킵니다. 파일 경로를 적습니다') unless @out;
    return (join '/', @out);
}

# 선행 순환이 있으면 순환 경로(처음 단위로 끝남)를 돌려줍니다.
sub _cycle {
    my ($units, $unit) = @_;
    my %state;    # 1 = 살피는 중, 2 = 끝남
    for my $u (@$units) {
        next if $state{ $u->{id} };
        my @c = _visit($u->{id}, $unit, \%state, []);
        return @c if @c;
    }
    return;
}

sub _visit {
    my ($id, $unit, $state, $path) = @_;
    $state->{$id} = 1;
    push @$path, $id;
    for my $dep (grep { $unit->{$_} } @{ $unit->{$id}{deps} }) {
        if (($state->{$dep} // 0) == 1) {
            my ($at) = grep { $path->[$_] eq $dep } 0 .. $#$path;
            return (@$path[ $at .. $#$path ], $dep);
        }
        next if $state->{$dep};
        my @c = _visit($dep, $unit, $state, $path);
        return @c if @c;
    }
    pop @$path;
    $state->{$id} = 2;
    return;
}

# 선행을 따라 서로 닿지 않는 두 단위가 같은 파일을 가지면 오류입니다.
sub _conflicts {
    my ($units, $unit) = @_;
    my %before = map { $_->{id} => _ancestors($_->{id}, $unit) } @$units;
    my @err;
    for my $i (0 .. $#$units) {
        for my $j ($i + 1 .. $#$units) {
            my ($x, $y) = map { $_->{id} } @$units[ $i, $j ];
            next if $x eq $y || $before{$x}{$y} || $before{$y}{$x};
            my %mine = map { $_ => 1 } @{ $units->[$i]{paths} };
            my @shared = grep { $mine{$_} } @{ $units->[$j]{paths} };
            next unless @shared;
            push @err, "병렬 충돌: ${x}와 ${y}는 선행으로 이어지지 않는데 같은 파일("
                . join(', ', @shared) . ")을 고칩니다. 한쪽을 다른 쪽의 선행으로 두어 직렬로 바꿉니다";
        }
    }
    return @err;
}

sub _ancestors {
    my ($id, $unit) = @_;
    my %seen;
    my @todo = @{ $unit->{$id}{deps} };
    while (defined(my $d = shift @todo)) {
        next if $seen{$d}++ || !$unit->{$d};
        push @todo, @{ $unit->{$d}{deps} };
    }
    return \%seen;
}

1;
