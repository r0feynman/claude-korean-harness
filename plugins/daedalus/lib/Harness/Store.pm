package Harness::Store;
# 세션별 상태를 JSON 파일 하나에 저장합니다. 모듈마다 자기 이름의 칸(scope)만 쓸 수 있어서,
# 한 모듈의 상태를 고쳐도 다른 모듈의 상태는 건드리지 않습니다.
# 같은 세션에서 훅이 동시에 실행될 수 있으므로 파일 잠금으로 순서를 지킵니다.
use strict;
use warnings;
use JSON::PP;
use Fcntl qw(:flock);
use File::Path qw(make_path);

sub new {
    my ($class, %a) = @_;
    my $self = bless { dir => $a{dir}, session => $a{session} // '', data => {}, dirty => 0 }, $class;
    return $self if $self->{session} eq '';    # 세션을 모르면 메모리에서만 씁니다.
    make_path($self->{dir}) unless -d $self->{dir};
    my $file = "$self->{dir}/$self->{session}.json";
    $self->{file} = $file;
    if (open my $lk, '>>', "$file.lock") { flock $lk, LOCK_EX; $self->{lock} = $lk }
    if (-s $file && open my $fh, '<:raw', $file) {
        local $/;
        my $raw = <$fh>;
        close $fh;
        my $d = eval { JSON::PP->new->utf8->decode($raw) };
        $self->{data} = $d if ref $d eq 'HASH';
    }
    return $self;
}

sub scope { Harness::Store::Scope->new($_[0], $_[1]) }

sub save {
    my ($self) = @_;
    return unless $self->{dirty} && $self->{file};
    my $tmp = "$self->{file}.tmp.$$";
    open my $fh, '>:raw', $tmp or return;
    print {$fh} JSON::PP->new->utf8->canonical->pretty->encode($self->{data});
    close $fh;
    rename $tmp, $self->{file};
    $self->{dirty} = 0;
}

sub DESTROY { my $lk = $_[0]{lock}; close $lk if $lk }

package Harness::Store::Scope;

sub new {
    my ($class, $store, $ns) = @_;
    $store->{data}{$ns} = {} unless ref $store->{data}{$ns} eq 'HASH';
    return bless { store => $store, ns => $ns }, $class;
}

sub _d    { $_[0]{store}{data}{ $_[0]{ns} } }
sub get   { $_[0]->_d->{ $_[1] } }
sub set   { my ($s, %kv) = @_; @{ $s->_d }{ keys %kv } = values %kv; $s->{store}{dirty} = 1; $s }
sub del   { my ($s, @k) = @_; delete @{ $s->_d }{@k}; $s->{store}{dirty} = 1; $s }
sub clear { my ($s) = @_; %{ $s->_d } = (); $s->{store}{dirty} = 1; $s }
sub all   { +{ %{ $_[0]->_d } } }

1;
