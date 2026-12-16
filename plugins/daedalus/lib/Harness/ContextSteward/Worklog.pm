package Harness::ContextSteward::Worklog;
# 작업 폴더 아래(깊이 3 미만)에서 가장 최근에 고친 WORKLOG.md를 찾고 읽습니다.
# 기존 context-steward.pl의 latest_worklog와 압축 뒤 일지 읽기를 그대로 옮겼습니다.
# .git, node_modules, .venv 폴더는 살펴보지 않습니다.
use strict;
use warnings;
use utf8;
use File::Find;

use constant MAX_DEPTH => 3;

# root: 찾기 시작할 작업 폴더
sub new {
    my ($class, %a) = @_;
    return bless { root => $a{root} }, $class;
}

# 가장 최근 WORKLOG.md 경로를 돌려줍니다. days를 주면 그보다 오래된 일지는 없는 것으로 봅니다.
sub latest {
    my ($self, $days) = @_;
    my $root = $self->{root};
    return unless $root && -d $root;
    my ($best, $mtime) = (undef, 0);
    my $depth0 = ($root =~ tr{/}{});
    find({
        no_chdir => 1,
        wanted   => sub {
            my $p = $File::Find::name;
            if (-d $p) {
                my $d = ($p =~ tr{/}{}) - $depth0;
                $File::Find::prune = 1 if $d >= MAX_DEPTH || $p =~ m{/(?:\.git|node_modules|\.venv)$};
                return;
            }
            return unless $p =~ m{/WORKLOG\.md$};
            my $m = (stat $p)[9];
            ($best, $mtime) = ($p, $m) if $m > $mtime;
        },
    }, $root);
    return unless $best;
    return if defined $days && time - $mtime > $days * 86400;
    return $best;
}

# 일지의 마지막 max줄을 읽습니다. 돌려주는 값: (생략한 줄 수, 줄 목록)  줄마다 원래 줄바꿈이 남아 있습니다.
sub tail {
    my ($self, $path, $max) = @_;
    my @lines;
    if (open my $fh, '<:encoding(UTF-8)', $path) { @lines = <$fh>; close $fh }
    my $skipped = 0;
    if (@lines > $max) { $skipped = @lines - $max; @lines = @lines[-$max .. -1] }
    return ($skipped, @lines);
}

1;
