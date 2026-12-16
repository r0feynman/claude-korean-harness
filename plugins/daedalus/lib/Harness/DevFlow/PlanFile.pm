package Harness::DevFlow::PlanFile;
# 구현 계획서(마크다운)를 읽고 검사합니다.
# 머리 칸에 단위, 종류, 선행, 파일, 테스트가 있는 첫 표를 단위 목록으로 읽고,
# "전체 테스트: `명령`" 줄을 전체 테스트 명령으로 읽습니다.
# 선행 관계로 이어지지 않는 단위끼리 같은 파일을 고치면 병렬 충돌로 봅니다.
use strict;
use warnings;
use utf8;

my %COLUMN = (단위 => 'id', 종류 => 'kind', 선행 => 'deps', 파일 => 'files', 테스트 => 'test');
my %KIND   = map { $_ => 1 } qw(코드 문서 설정);

sub new { my ($class) = @_; bless {}, $class }

# 돌려주는 값: (계획 해시, 오류 목록). 오류가 있으면 계획은 undef입니다.
sub parse {
    my ($self, $text) = @_;
    my @lines = split /\r?\n/, $text // '';
    my @err;

    my $full = _full_test(\@lines);
    my $units = _units(\@lines);
    if (!$units) {
        push @err, '계획 표가 없습니다. 머리 칸에 단위, 종류, 선행, 파일, 테스트가 있는 표를 적어 주세요';
    } elsif (!@$units) {
        push @err, '계획 표에 단위가 없습니다';
    } else {
        push @err, _check_units($units);
    }
    push @err, '전체 테스트 줄이 없습니다. "전체 테스트: `명령`" 줄을 적어 주세요'
        unless defined $full && length $full;
    return (undef, @err) if @err;
    return ({ units => $units, full_test => $full });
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

sub _full_test {
    my ($lines) = @_;
    for (@$lines) {
        return _strip($1) if /^\s*전체\s*테스트\s*:\s*(.*)$/;
    }
    return undef;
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

# ---- 검사 ----

sub _check_units {
    my ($units) = @_;
    my (@err, %seen);
    for my $u (@$units) {
        my $id = $u->{id};
        push @err, "단위 이름 '${id}'이 형식에 맞지 않습니다. 영문자로 시작하고 영문자, 숫자, _, -만 씁니다"
            unless $id =~ /^[A-Za-z][A-Za-z0-9_-]*$/;
        push @err, "단위 이름이 중복됩니다: $id" if $seen{$id}++ == 1;
        push @err, "$id: 종류 '$u->{kind}'은 코드, 문서, 설정 중 하나여야 합니다" unless $KIND{ $u->{kind} };
        if ($u->{kind} eq '코드') {
            push @err, "$id: 코드 단위에 테스트 명령이 없습니다" unless length $u->{test};
            push @err, "$id: 코드 단위에 파일이 없습니다" unless @{ $u->{files} };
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
            my %mine = map { $_ => 1 } @{ $units->[$i]{files} };
            my @shared = grep { $mine{$_} } @{ $units->[$j]{files} };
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
