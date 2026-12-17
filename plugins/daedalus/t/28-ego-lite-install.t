use strict;
use warnings;
use utf8;
use FindBin;
use Test::More;
use File::Temp qw(tempdir);
use Encode qw(decode);

# bin/ego-lite-install를 네트워크 없이 확인합니다.
# PATH 맨 앞에 가짜 uname, curl을 두고, 가짜 curl은 내려받는 대신 무해한 install.sh를 씁니다.

binmode Test::More->builder->$_, ':encoding(UTF-8)' for qw(output failure_output todo_output);

my $plugin = "$FindBin::RealBin/..";
my $script = "$plugin/bin/ego-lite-install";
my $commit = 'aa6659cf86bb3e0e16625baa1d5785bbad0e38f5';
my $url    = "https://raw.githubusercontent.com/citrolabs/ego-lite/$commit/skills/ego-browser/scripts/install.sh";

my $stubs = tempdir(CLEANUP => 1);

sub write_stub {
    my ($name, $body) = @_;
    my $path = "$stubs/$name";
    open my $fh, '>', $path or die "$path: $!";
    print $fh $body;
    close $fh;
    chmod 0755, $path or die "chmod $path: $!";
}

# 가짜 uname: FAKE_UNAME 값을 출력합니다.
write_stub('uname', <<'SH');
#!/bin/sh
echo "$FAKE_UNAME"
SH

# 가짜 curl: 인자를 기록하고, 실패 지시가 있으면 22로 끝냅니다.
# 아니면 -o 다음 경로에 "ran"을 기록하는 install.sh를 씁니다.
write_stub('curl', <<'SH');
#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_LOG/curl.args"
if [ -n "${FAKE_CURL_FAIL:-}" ]; then exit 22; fi
out=
while [ $# -gt 0 ]; do
  if [ "$1" = "-o" ]; then out=$2; shift; fi
  shift
done
cat > "$out" <<'EOF'
echo ran >> "$FAKE_LOG/ran"
exit "${FAKE_INSTALL_STATUS:-0}"
EOF
SH

# 스크립트를 실행하고 (종료 코드, 표준 출력, 표준 오류, 로그 폴더, TMPDIR)를 돌려줍니다.
sub run_install {
    my (%env) = @_;
    my $log = tempdir(CLEANUP => 1);
    my $tmp = tempdir(CLEANUP => 1);
    local $ENV{PATH}   = "$stubs:$ENV{PATH}";
    local $ENV{TMPDIR} = $tmp;
    local $ENV{FAKE_LOG} = $log;
    local $ENV{FAKE_UNAME} = $env{uname} // 'Darwin';
    local $ENV{FAKE_CURL_FAIL} = $env{curl_fail} // '';
    local $ENV{FAKE_INSTALL_STATUS} = $env{install_status} // 0;
    system('/bin/sh', '-c', 'cd "$0" && exec /bin/sh bin/ego-lite-install >"$1" 2>"$2"',
        $plugin, "$log/stdout", "$log/stderr");
    my $code = $? >> 8;
    return ($code, slurp("$log/stdout"), slurp("$log/stderr"), $log, $tmp);
}

sub slurp {
    my ($path) = @_;
    return '' unless -e $path;
    open my $fh, '<:raw', $path or die "$path: $!";
    local $/;
    my $s = <$fh>;
    return decode('UTF-8', $s // '');
}

sub leftovers { my ($tmp) = @_; return glob("$tmp/ego-lite-install.*") }

ok(-f $script, 'bin/ego-lite-install가 있습니다');
like(slurp($script), qr/^#!\/bin\/sh\n/, 'POSIX sh 스크립트입니다');
like(slurp($script), qr/^EGO_LITE_COMMIT=$commit$/m, '검토한 커밋을 고정합니다');

subtest 'macOS가 아니면 거부합니다' => sub {
    my ($code, $out, $err, $log) = run_install(uname => 'Linux');
    is($code, 2, '종료 코드 2');
    like($err, qr/ego lite 자동 설치는 macOS만 지원합니다\. 앱 내장 브라우저를 씁니다\./, '안내를 표준 오류로 냅니다');
    ok(!-e "$log/curl.args", 'curl을 부르지 않습니다');
};

subtest '다운로드에 실패하면 종료 코드 1' => sub {
    my ($code, $out, $err, $log, $tmp) = run_install(curl_fail => 1);
    is($code, 1, '종료 코드 1');
    like($err, qr/설치 스크립트를 받지 못했습니다: \Q$url\E/, '받지 못한 주소를 알려 줍니다');
    ok(!-e "$log/ran", '설치 스크립트를 실행하지 않습니다');
    is_deeply([leftovers($tmp)], [], '임시 폴더를 지웁니다');
};

subtest '설치 스크립트가 실패하면 그 종료 코드로 끝납니다' => sub {
    my ($code, $out, $err, $log, $tmp) = run_install(install_status => 3);
    is($code, 3, '설치 스크립트의 종료 코드');
    ok(-e "$log/ran", '설치 스크립트를 실행했습니다');
    like($err, qr/ego lite 설치에 실패했습니다\. 앱 내장 브라우저를 씁니다\./, '실패 안내');
    unlike($out, qr/첫 설정을 마쳐/, '성공 안내는 내지 않습니다');
    is_deeply([leftovers($tmp)], [], '임시 폴더를 지웁니다');
};

subtest '성공하면 설치 스크립트를 실행하고 안내합니다' => sub {
    my ($code, $out, $err, $log, $tmp) = run_install();
    is($code, 0, '종료 코드 0');
    my $args = slurp("$log/curl.args");
    like($args, qr/(?:^|\s)-fsSL(?:\s|$)/, 'curl -fsSL로 받습니다');
    like($args, qr/(?:^|\s)\Q$url\E(?:\s|$)/, '고정 커밋 주소를 받습니다');
    like($args, qr/-o \Q$tmp\E\/+ego-lite-install\.[^\/\s]+\/install\.sh/, 'TMPDIR 아래 임시 폴더에 받습니다');
    is(slurp("$log/ran"), "ran\n", '받은 설치 스크립트를 한 번 실행했습니다');
    like($out, qr/ego lite 앱이 열립니다\. 앱에서 첫 설정을 마쳐 주세요\. Chrome 데이터 가져오기는 건너뛰기를 권합니다\. 첫 설정을 마치면 ego-browser 명령이 ~\/\.local\/bin에 생깁니다\./,
        '첫 설정 안내를 출력합니다');
    is_deeply([leftovers($tmp)], [], '임시 폴더를 지웁니다');
};

done_testing;
