package Harness::ProjectsWorkspace::PathPolicy;
# 작업 폴더 안의 경로가 Projects/<kebab-case-name>/ 안에 있는지 판정합니다.
# 기존 project-guard.pl의 norm, inside_root, check_path, check_cwd를 규칙 그대로 옮겼습니다.
# 객체 하나가 도구 호출 하나를 맡습니다. 위반 사항은 객체 안에 쌓이고 violations로 꺼냅니다.
# 같은 명령 안에서 NAME=value로 지정한 변수(vars)도 이 객체가 기억합니다.
use strict;
use warnings;
use utf8;

our $KEBAB = qr/^[a-z0-9]+(?:-[a-z0-9]+)*$/;
# 작업 폴더 최상위에서 예외로 허용하는 항목 (하네스/설정 파일)
our %ROOT_ALLOW = map { $_ => 1 } qw(.claude CLAUDE.md CLAUDE.local.md .mcp.json .gitignore Projects);

# root: 작업 폴더 (abs_path로 정리한 값)
sub new {
    my ($class, %a) = @_;
    return bless { root => $a{root}, proj => "$a{root}/Projects", vars => {}, violations => [] }, $class;
}

sub root       { $_[0]{root} }
sub proj       { $_[0]{proj} }
sub violations { @{ $_[0]{violations} } }
sub set_var    { $_[0]{vars}{ $_[1] } = $_[2] }
sub violate    { push @{ $_[0]{violations} }, $_[1] }

# 경로를 절대 경로로 바꿉니다. 해석할 수 없으면(모르는 변수, 글롭, 기준 폴더 없는 상대 경로) undef입니다.
sub norm {
    my ($self, $p, $base) = @_;
    my $ROOT = $self->{root};
    my $VARS = $self->{vars};
    return undef unless defined $p && length $p;
    # 주의: 기존 project-guard.pl을 그대로 옮긴 줄입니다. 문자 클래스 안의 `$]`가 펄 버전 변수로 바뀌어
    # 정규식이 깨지므로, 기준 폴더 없이(해석할 수 없는 cd 뒤) 이 줄에 오면 오류로 끝납니다.
    # 기존 훅도 이때 오류(종료 코드 255)로 끝나 차단하지 않았습니다. 고치면 차단 결과가 바뀌므로 그대로 둡니다.
    return undef if !defined $base && $p !~ m{^[/~$]};
    $p =~ s/^~(?=\/|$)/$ENV{HOME}/;
    $p =~ s/\$\{?HOME\}?/$ENV{HOME}/g;
    $p =~ s/\$\{?CLAUDE_PROJECT_DIR\}?/$ROOT/g;
    $p =~ s/\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?/exists $VARS->{$1} ? $VARS->{$1} : "\$$1"/ge;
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

sub inside_root {
    my ($self, $a) = @_;
    my $ROOT = $self->{root};
    return $a eq $ROOT || index($a, "$ROOT/") == 0;
}

# 파일/폴더 경로 하나를 검사합니다. $kind: 'file' | 'dir' | 'any'
sub check_path {
    my ($self, $p, $base, $kind, $why) = @_;
    my $ROOT = $self->{root};
    my $abs = $self->norm($p, $base);
    return unless defined $abs && $self->inside_root($abs);
    return if $abs eq $ROOT;
    my @c = split m{/}, substr($abs, length($ROOT) + 1);
    if ($c[0] ne 'Projects') {
        return if $ROOT_ALLOW{$c[0]} && ($c[0] eq '.claude' || @c == 1);
        $self->violate("$why → $abs (Projects/ 바깥)");
        return;
    }
    return if @c == 1;                                   # Projects 폴더 자체
    if ($c[1] !~ $KEBAB) {
        $self->violate("$why → $abs (프로젝트 폴더명 '$c[1]'이 kebab-case가 아님)");
        return;
    }
    if (@c == 2 && $kind eq 'file') {
        $self->violate("$why → $abs (Projects/ 바로 아래에는 파일을 둘 수 없음, 프로젝트 폴더 안에 두세요)");
    }
}

# 현재 폴더에 결과물을 만드는 명령(npm init, git init 등)은 cwd가 프로젝트 폴더 안이어야 합니다.
sub check_cwd {
    my ($self, $dir, $why, $scaffold) = @_;
    my $PROJ = $self->{proj};
    return unless defined $dir;
    return unless $self->inside_root($dir);
    return if $scaffold && $dir eq $PROJ;   # Projects/ 에서 create-* 로 새 프로젝트 폴더 생성은 허용
    if (index($dir, "$PROJ/") == 0) {
        my ($name) = substr($dir, length($PROJ) + 1) =~ m{^([^/]+)};
        return if $name =~ $KEBAB;
        $self->violate("$why (cwd: $dir, 프로젝트 폴더명 '${name}'이 kebab-case가 아님)");
        return;
    }
    $self->violate("$why (cwd: $dir 는 Projects/<프로젝트>/ 바깥)");
}

1;
