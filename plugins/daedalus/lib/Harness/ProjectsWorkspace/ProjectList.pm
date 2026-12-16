package Harness::ProjectsWorkspace::ProjectList;
# Projects/ 아래 프로젝트 폴더 목록과 README.md 첫 줄 설명을 만듭니다.
# 기존 project-context.sh의 다음 셸 처리를 그대로 따라 합니다.
#   for d in "$PROJ"/*/        숨김 폴더를 뺀 하위 폴더. 셸은 "이름/" 문자열을 로캘 정렬(strcoll)로 늘어놓습니다.
#   grep -m1 -v '^[[:space:]]*$' README.md | sed 's/^#* *//' | cut -c1-80
#                               cut -c는 UTF-8 로캘이면 글자 80개, 아니면 바이트 80개를 자릅니다.
# 로캘은 셸처럼 환경 변수(LC_ALL, LC_COLLATE, LC_CTYPE, LANG)에서 정하고, 쓰고 나면 원래대로 돌려 둡니다.
# 파일 시스템에서 읽은 이름과 설명은 바이트이므로, 출력용으로 UTF-8 글자열로 바꿔서 돌려줍니다.
use strict;
use warnings;
use utf8;
use Encode ();
use POSIX qw(setlocale strcoll LC_COLLATE LC_CTYPE);

use constant DESC_LIMIT => 80;

# dir: Projects 폴더 경로 (바이트)
sub new {
    my ($class, %a) = @_;
    return bless { dir => $a{dir} }, $class;
}

# 돌려주는 값: ({ name, desc }, ...)  name과 desc는 글자열이고, 설명이 없으면 desc는 빈 문자열입니다.
sub entries {
    my ($self) = @_;
    my $dir = $self->{dir};
    opendir my $dh, $dir or return ();
    my @names = grep { !/^\./ && -d "$dir/$_" } readdir $dh;
    closedir $dh;
    return _with_env_locale(sub {
        my ($utf8) = @_;
        map {
            my $desc = -f "$dir/$_/README.md" ? $self->describe("$dir/$_/README.md", $utf8) : '';
            { name => _text($_), desc => $desc }
        } sort { strcoll("$a/", "$b/") } @names;
    });
}

# README 파일의 첫 번째 빈 줄 아닌 줄에서 앞쪽 #과 공백을 떼고 80자로 자릅니다.
# $utf8이 참이면 글자 단위, 거짓이면 바이트 단위로 자릅니다.
sub describe {
    my ($self, $file, $utf8) = @_;
    open my $fh, '<:raw', $file or return '';
    my $line;
    while (my $l = <$fh>) {
        $l =~ s/\n\z//;
        next if $l =~ /^[ \t\n\r\f\x0B]*$/;
        $line = $l;
        last;
    }
    close $fh;
    return '' unless defined $line;
    $line =~ s/^#* *//;
    return $utf8 ? substr(_text($line), 0, DESC_LIMIT) : _text(substr($line, 0, DESC_LIMIT));
}

# 규칙 안내에 넣을 목록 글입니다. 줄마다 끝에 줄바꿈이 붙습니다.
sub render {
    my ($self) = @_;
    my $text = '';
    for my $e ($self->entries) {
        $text .= "  - $e->{name}" . (length $e->{desc} ? " — $e->{desc}" : '') . "\n";
    }
    return length $text ? $text : "  (아직 없음)\n";
}

# 환경 변수가 정한 로캘로 잠시 바꾸어 코드를 실행합니다. 코드에는 UTF-8 로캘인지 여부를 넘깁니다.
# 로캘 이름이 잘못되었으면 셸처럼 C 로캘을 씁니다.
sub _with_env_locale {
    my ($code) = @_;
    my ($old_collate, $old_ctype) = (setlocale(LC_COLLATE), setlocale(LC_CTYPE));
    setlocale($_, 'C') for LC_COLLATE, LC_CTYPE;
    setlocale(LC_COLLATE, '');
    my $ctype = setlocale(LC_CTYPE, '') // 'C';
    my @r = eval { $code->($ctype =~ /utf-?8/i ? 1 : 0) };
    my $err = $@;
    setlocale(LC_COLLATE, $old_collate) if defined $old_collate;
    setlocale(LC_CTYPE, $old_ctype)     if defined $old_ctype;
    die $err if $err;
    return @r;
}

# 바이트를 UTF-8 글자열로 바꿉니다. 잘못된 바이트는 대체 문자(U+FFFD)가 됩니다.
sub _text { Encode::decode('UTF-8', $_[0]) }

1;
