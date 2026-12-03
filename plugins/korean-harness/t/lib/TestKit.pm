package TestKit;
# 테스트 도우미: 임시 HOME에서 Kernel을 실행하고 출력, 오류 출력, 종료 코드를 돌려줍니다.
use strict;
use warnings;
use utf8;
use JSON::PP;
use File::Temp qw(tempdir);
use FindBin;
use Encode qw(decode_utf8);
use Harness::Kernel;
use Exporter 'import';
our @EXPORT = qw(new_home run_hook ask_input answered_input);

our $ROOT = "$FindBin::RealBin/..";

sub new_home { tempdir(CLEANUP => 1) }

# run_hook(home, event, input-hashref, root?) -> { out, err, code, json }
sub run_hook {
    my ($home, $event, $input, $root) = @_;
    my $raw = JSON::PP->new->utf8->encode({ session_id => 'test-session', %$input });
    open my $in, '<', \$raw or die;
    my ($out, $err) = ('', '');
    open my $o, '>', \$out or die;
    open my $e, '>', \$err or die;
    my $code = Harness::Kernel->new(root => $root // $ROOT, home => $home, out => $o, err => $e)
        ->run(event => $event, stdin => $in);
    close $o; close $e;
    my $res = { out => decode_utf8($out), err => decode_utf8($err), code => $code };
    $res->{json} = eval { JSON::PP->new->utf8->decode($out) } if $out =~ /^\{/;
    return $res;
}

# AskUserQuestion 입력: ([header, question, [[label, description], ...]], ...)
sub ask_input {
    my (@qs) = @_;
    return {
        tool_name  => 'AskUserQuestion',
        tool_input => {
            questions => [ map {
                my ($h, $q, $opts) = @$_;
                { header => $h, question => $q, multiSelect => JSON::PP::false,
                  options => [ map { { label => $_->[0], description => $_->[1] } } @$opts ] }
            } @qs ],
        },
    };
}

# PostToolUse 입력: ask_input에 답을 붙입니다. answers: { question => label }
sub answered_input {
    my ($answers, @qs) = @_;
    my $in = ask_input(@qs);
    $in->{tool_response} = { answers => $answers, questions => $in->{tool_input}{questions} };
    return $in;
}

1;
