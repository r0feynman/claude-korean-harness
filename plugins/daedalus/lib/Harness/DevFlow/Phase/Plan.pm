package Harness::DevFlow::Phase::Plan;
# 구현 계획 단계: 인터뷰로 정한 요구사항을 테스트할 수 있는 가장 작은 작업 단위로 나눈 계획서를 씁니다.
#   plan 신호: 계획서를 읽어 PlanFile로 검사합니다. 통과하면 상태의 plan 칸에 내용의 MD5와 함께 저장하고 진행 순서를 알려 줍니다.
#              검사에 실패하거나 파일을 읽지 못하면 저장된 계획을 지웁니다.
#              저장소 루트(git 최상위 폴더, git 저장소가 아니면 그때의 cwd)를 plan.root에 함께 저장합니다.
#              기준 폴더가 있는데 <루트>/<기준 폴더>가 폴더가 아니면 검사 오류입니다(루트가 바뀐 경우).
#              선언한 프로젝트 명령은 plan.commands([{ cmd, units }])에 저장하고 통과 안내에 보여 줍니다.
#   "계획 승인" 질문의 답이 "승인", "승인 (추천)", "승인(추천)" 가운데 하나와 같고(앞뒤 공백 무시), 계획서가 검사 뒤에
#   바뀌지 않았으면 구현 단계(implement)로 넘어갑니다. 승인이 아닌 답을 받으면 저장된 계획을 지웁니다.
#   "계획 승인" 질문을 묻기 전에, 검사한 계획이 있으면 질문 문장에 모든 단위 이름이 낱말 단위로 있는지 봅니다.
#   질문 창이 열리면 본문이 가려지므로, 빠진 단위가 있으면 질문 창에 단위마다 한 줄 요약을 넣으라고 막습니다.
#   선언한 프로젝트 명령도 질문 문장에 글자 그대로 있어야 합니다(빠지면 막음).
#   그 전에 계획서가 검사 뒤에 바뀌었거나 읽을 수 없으면 다시 검사받으라고 막습니다.
#   메인 세션과 서브에이전트 모두 MainPolicy가 허용한 경로(기본 *.md)와 Bash만 쓸 수 있고, 쓰기 에이전트는 부를 수 없습니다.
#   경로는 저장소 루트 기준으로 판정합니다(plan.root, 아직 없으면 지금 cwd로 구한 루트). 도구의 상대 경로는 cwd로 풉니다.
#   계획서 폴더를 만드는 `mkdir -p <폴더>`는 대상이 모두 루트의 docs 아래이거나 main_allow 경로의 폴더 부분일 때만 허용합니다.
#   구현 중 plan 신호로 돌아온 뒤 멈춘 서브에이전트에 묶인 단위(work)는 todo로 되돌리고 묶음을 풉니다(tdd 기록은 남김).
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::PlanFile;
use Harness::DevFlow::MainPolicy;
use Digest::MD5 qw(md5_hex);
use Encode qw(encode_utf8 decode_utf8);
use Cwd ();
use File::Spec;

sub name    { 'plan' }
sub signals { qw(plan) }

sub init {
    my ($self) = @_;
    $self->{planfile} = Harness::DevFlow::PlanFile->new;
    $self->{policy}   = Harness::DevFlow::MainPolicy->new(config => $self->config, bash => $self->{bash});
}

sub policy { $_[0]{policy} }

# 승인 질문을 묻는 방법: 규칙 8번과 plan 신호 통과 안내에 함께 씁니다.
sub how_to_approve {
    my ($h, $y, $n, $mark) = (PLAN_HEADER, PLAN_YES, PLAN_NO, RECOMMEND_MARK);
    return "사용자에게 진행 순서를 쉬운 말로 요약한 표를 본문에 보여 줍니다. "
        . "질문 창이 열리면 본문이 가려지므로, 질문 문장에도 단위마다 한 줄씩 `단위: 하는 일` 꼴로 요약을 넣습니다. "
        . "그다음 AskUserQuestion header \"$h\"으로 묻습니다. 선택지는 \"$y $mark\"와 \"$n\"입니다.";
}

sub rules {
    my ($self) = @_;
    my $approve = how_to_approve();
    return <<"EOF";
이 단계에서 구현 계획서를 씁니다.
1. 계획서를 저장소 루트의 `docs/plans/<날짜>-<짧은 제목>.md`에 씁니다.
2. 작업 단위 표를 둡니다. 표 머리는 `| 단위 | 종류 | 선행 | 파일 | 테스트 |`입니다.
   - 단위 이름은 영문자로 시작합니다(예: U1). 종류는 코드, 문서, 설정 중 하나입니다.
   - 선행이 없으면 `-`를 적습니다. 파일과 선행이 여러 개면 쉼표로 나눕니다. 코드 단위에는 파일과 테스트 명령이 꼭 있어야 합니다.
3. `전체 테스트: \`명령\`` 줄을 둡니다.
4. 작업 단위는 테스트할 수 있는 가장 작은 단위로 쪼갭니다.
5. 선행으로 직렬과 병렬을 표시합니다. 선행 관계로 이어지지 않는 단위끼리는 같은 파일을 고치면 안 됩니다.
6. 테스트 환경이 없는 프로젝트는 첫 단위로 테스트 환경을 만듭니다.
7. 다 쓰면 Bash로 `: dev-flow plan <경로>`를 실행합니다. 훅이 계획서를 검사해 결과를 알려 줍니다.
8. 검사를 통과하면 $approve
   승인 질문의 질문 문장에 계획의 단위 이름이 하나라도 빠지면 훅이 막습니다. 선언한 프로젝트 명령도 글자 그대로 넣어야 합니다.
   검사 뒤에 계획서를 고쳤다면 승인받기 전에 다시 `: dev-flow plan <경로>`로 검사받습니다.
9. 계획 단계에서는 계획서와 문서만 고칠 수 있고, 구현 에이전트(쓰기 에이전트)는 부를 수 없습니다. 서브에이전트도 같습니다.
   계획서 폴더가 없으면 `mkdir -p docs/plans`로 만듭니다. 하위 폴더에 있으면 루트의 절대 경로로 만듭니다(`mkdir -p <루트>/docs/plans`).
EOF
}

sub status_line {
    my ($self, $state) = @_;
    my $p = $state->get('plan');
    return '계획서 검사 전' unless ref $p eq 'HASH';
    return "계획서 $p->{path} 검사 통과, 단위 " . scalar(@{ $p->{units} // [] }) . '개, ' . ($p->{approved} ? '승인됨' : '승인 대기');
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    return "[dev-flow] 지금은 구현 계획 단계입니다. 요구사항: " . $self->title_of($state)
        . "\n현재 상태: " . $self->status_line($state) . "\n" . $self->rules;
}

# ---- 도구 실행 전 ----
sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return $self->check_approval_question($ctx, $state) if $ctx->tool_name eq 'AskUserQuestion';
    return undef unless $self->is_mutating($ctx);
    my $t = $ctx->tool_name;
    if ($t eq 'Agent' || $t eq 'Task') {
        return $self->result->block("[dev-flow] 계획 단계라서 쓰기 에이전트를 막았습니다. 구현은 계획을 승인받은 뒤 구현 단계에서 맡깁니다. "
            . "조사는 읽기 전용 에이전트(Explore, Plan)로 할 수 있습니다.");
    }
    my $root = $self->root_for($ctx, $state);
    return undef if $t eq 'Bash' && $self->mkdir_allowed($root, $ctx->bash_command, $ctx->cwd);
    my ($ok, $why) = $self->policy->check_at($ctx, $root);
    return undef if $ok;
    return $self->result->block("[dev-flow] 계획 단계라서 막았습니다. $why 계획 단계에서는 계획서와 문서만 고칠 수 있습니다.");
}

# "계획 승인" 질문의 질문 문장에 검사한 계획의 단위 이름이 모두 낱말 단위로 있어야 합니다(E1이 E10 안에서 맞지 않게).
# 단위 이름은 대소문자를 가리지 않습니다. "E1-E3" 같은 범위 표기는 단위 이름으로 인정하지 않습니다.
# 승인 질문이 여럿이면 질문 문장을 합쳐 한 번에 검사합니다.
# 저장된 프로젝트 명령(plan.commands)도 질문 문장에 글자 그대로(대소문자, 공백까지) 있어야 합니다.
# 질문 창이 열리면 본문이 가려지므로 사용자가 질문 창만 보고 승인할 수 있게 합니다. 검사한 계획이 없으면 막지 않습니다.
# 단위를 보기 전에, 계획서가 검사 뒤에 바뀌었거나 읽을 수 없으면 다시 검사받으라고 막습니다(승인 답을 받을 때와 같은 기준).
sub check_approval_question {
    my ($self, $ctx, $state) = @_;
    my $p = $state->get('plan');
    return undef unless ref $p eq 'HASH' && ref $p->{units} eq 'ARRAY' && @{ $p->{units} };
    my @qs = grep { ref $_ eq 'HASH' && ($_->{header} // '') eq PLAN_HEADER } $ctx->questions;
    return undef unless @qs;
    if (!$self->plan_unchanged($p)) {
        my $path = defined $p->{path} && length $p->{path} ? $p->{path} : '<경로>';
        return $self->result->block("[dev-flow] 계획서가 검사 뒤에 바뀌었습니다(또는 읽을 수 없습니다). "
            . "\"" . PLAN_HEADER . "\" 질문을 묻기 전에 먼저 `: dev-flow plan $path`로 다시 검사받습니다.");
    }
    my $text = join "\n", map { $_->{question} // '' } @qs;
    my @ids = grep { defined && length } map { ref $_ eq 'HASH' ? $_->{id} : undef } @{ $p->{units} };
    my @missing = grep { $text !~ /(?<![A-Za-z0-9_-])\Q$_\E(?![A-Za-z0-9_-])/i } @ids;
    my @cmds = grep { defined && length } map { ref $_ eq 'HASH' ? $_->{cmd} : undef } @{ $p->{commands} // [] };
    my @no_cmd = grep { index($text, $_) < 0 } @cmds;
    return undef unless @missing || @no_cmd;
    my @msg;
    push @msg, "\"" . PLAN_HEADER . "\" 질문의 질문 문장에 다음 단위가 없습니다: "
        . join(', ', @missing) . ". 질문 창이 열리면 본문이 가려지므로, 질문 문장에 단위마다 한 줄씩 "
        . "`단위: 하는 일` 꼴로 요약을 넣어 다시 물어 주세요. \"E1-E3\" 같은 범위 표기는 인정하지 않으므로 단위마다 따로 한 줄씩 씁니다."
        if @missing;
    push @msg, "\"" . PLAN_HEADER . "\" 질문의 질문 문장에 다음 프로젝트 명령이 없습니다: "
        . join(', ', map { "`$_`" } @no_cmd) . ". 사용자가 질문 창에서 승인할 명령을 볼 수 있게, 질문 문장에 선언한 명령을 글자 그대로 넣어 다시 물어 주세요."
        if @no_cmd;
    return $self->result->block(join ' ', '[dev-flow]', @msg);
}

# 저장된 계획서가 검사 때와 같은지 봅니다. 경로나 MD5가 없거나 파일을 읽지 못하면 거짓입니다.
sub plan_unchanged {
    my ($self, $p) = @_;
    return 0 unless defined $p->{path} && length $p->{path} && defined $p->{md5};
    my ($now) = _read($p->{path});
    return defined $now && _md5($now) eq $p->{md5} ? 1 : 0;
}

# 서브에이전트(조사용으로 부른 읽기 전용 에이전트 등)도 메인 세션과 같은 기준으로 판정합니다.
sub before_subagent_tool { my $self = shift; $self->before_tool(@_) }

# 경로 판정의 기준인 저장소 루트: 저장된 plan.root, 없으면(plan 신호 전) 지금 cwd로 구한 루트입니다.
sub root_for {
    my ($self, $ctx, $state) = @_;
    my $p = $state->get('plan');
    return $p->{root} if ref $p eq 'HASH' && defined $p->{root} && length $p->{root};
    return $self->repo_root($ctx->cwd);
}

# `git -C <cwd> rev-parse --show-toplevel`이 되면 그 폴더, 안 되면 cwd 그대로입니다.
# git은 심볼릭 링크를 푼 경로를 주므로(macOS의 /var → /private/var 등), 루트가 cwd의 위 폴더이면 cwd의 표기로 바꿉니다.
sub repo_root {
    my ($self, $cwd) = @_;
    return $cwd unless defined $cwd && length $cwd && -d $cwd;
    return $self->{repo_root}{$cwd} //= _repo_root($cwd);
}

sub _repo_root {
    my ($cwd) = @_;
    my $top = _git_toplevel($cwd);
    return $cwd unless defined $top;
    (my $here = $cwd) =~ s{(?<=.)/+$}{};
    my $real = Cwd::abs_path(encode_utf8($here));
    $real = decode_utf8($real) if defined $real;
    return $top unless defined $real;
    return $here if $real eq $top;
    return $top unless index($real, "$top/") == 0;
    my $tail = substr $real, length $top;    # "/sub/dir"
    return $top unless length $here > length $tail && substr($here, -length $tail) eq $tail;
    return substr $here, 0, length($here) - length($tail);
}

# 셸을 거치지 않고 git을 실행합니다. 표준 오류는 버립니다. 실패하면 undef입니다.
sub _git_toplevel {
    my ($cwd) = @_;
    local $?;
    open(my $saved, '>&', \*STDERR) and open(STDERR, '>', File::Spec->devnull);
    my $ok = open my $fh, '-|', 'git', '-C', encode_utf8($cwd), 'rev-parse', '--show-toplevel';
    open STDERR, '>&', $saved if defined fileno $saved;
    return undef unless $ok;
    my $out = do { local $/; <$fh> };
    close $fh or return undef;
    $out = decode_utf8($out // '');
    $out =~ s/^\s+|\s+$//g;
    return length $out ? $out : undef;
}

# `mkdir -p <폴더...>`가 계획서 폴더를 만드는 명령인지 봅니다. 다른 옵션, 따옴표, 셸 문법이 있으면 거짓입니다.
# 대상은 모두 루트의 docs 또는 docs/ 아래이거나, main_allow 항목의 폴더 부분이어야 합니다.
# mkdir_allowed($root, $cmd, $cwd): 상대 경로는 $cwd(없으면 $root)로 풀고, $root 기준 상대 경로로 비교합니다.
sub mkdir_allowed {
    my ($self, $root, $cmd, $cwd) = @_;
    return 0 unless defined $cmd && $cmd =~ m{^\s*mkdir\s+-p((?:\s+[A-Za-z0-9._/-]+)+)\s*$};
    my @dirs = grep { length } split /\s+/, $1;
    for my $d (@dirs) {
        my $rel = _relative_dir($root, $d, $cwd) // return 0;
        return 0 unless $self->_mkdir_target_ok($rel);
    }
    return 1;
}

sub _mkdir_target_ok {
    my ($self, $rel) = @_;
    return 1 if $rel eq 'docs' || index($rel, 'docs/') == 0;
    for my $item ($self->policy->allow_list) {
        if ($item =~ m{^(.+)/$}) { return 1 if $rel eq $1 || index($rel, "$1/") == 0 }
        elsif ($item =~ m{^(.+)/[^/]+$}) { return 1 if $rel eq $1 }
    }
    return 0;
}

# 폴더 경로를 root 기준 상대 경로로 바꿉니다. 상대 경로는 cwd(없으면 root)로 풉니다.
# root 바깥이거나 root 자신이거나 ".."이 있으면 undef입니다. root를 모르면 상대 경로만 받습니다.
sub _relative_dir {
    my ($root, $d, $cwd) = @_;
    return undef if grep { $_ eq '..' } split m{/+}, $d;
    my $base = _norm($root);
    my $here = defined $cwd && length $cwd ? _norm($cwd) : $base;
    if ($d !~ m{^/}) {
        return _norm($d) unless defined $here;    # root도 cwd도 모르면 그대로 상대 경로
        $d = "$here/$d";
    }
    return undef unless defined $base;
    my $abs = _norm($d) // return undef;
    my $prefix = $base eq '/' ? '/' : "$base/";
    return undef unless index($abs, $prefix) == 0 && length $abs > length $prefix;
    return substr $abs, length $prefix;
}

# 겹친 "/", "." 조각, 끝의 "/"를 지웁니다. 비면 undef입니다.
sub _norm {
    my ($p) = @_;
    return undef unless defined $p && length $p;
    my $abs = $p =~ m{^/};
    my $s = join '/', grep { length && $_ ne '.' } split m{/+}, $p;
    return $abs ? "/$s" : (length $s ? $s : undef);
}

# ---- 신호 ----
sub signal {
    my ($self, $ctx, $state, $flow, $act, $arg) = @_;
    return undef unless $act eq 'plan';
    my $r = $self->result;
    my $path = $self->resolve($ctx, $arg);
    return $r->add_context("[dev-flow] 계획서 경로가 없습니다. `: dev-flow plan <경로>`로 보냅니다.") unless defined $path;

    my ($text, $why) = _read($path);
    if (!defined $text) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 계획서를 읽지 못했습니다: $path ($why)");
    }
    my ($plan, @err) = $self->{planfile}->parse($text);
    if (@err) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 계획서 검사에서 고칠 점이 있습니다. 고친 뒤 다시 `: dev-flow plan $arg`를 실행합니다.\n"
            . join "\n", map { "- $_" } @err);
    }

    my $root = $self->repo_root($ctx->cwd);
    if (defined(my $bad = _base_error($root, $plan->{base}))) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 계획서 검사에서 고칠 점이 있습니다. 고친 뒤 다시 `: dev-flow plan $arg`를 실행합니다.\n- $bad");
    }

    my $commands = $plan->{commands} // [];
    $state->set(plan => { path => $path, units => $plan->{units}, full_test => $plan->{full_test},
        base => $plan->{base}, commands => $commands, root => $root, md5 => _md5($text), approved => 0 });
    return $r->add_context("[dev-flow] 계획서가 검사를 통과했습니다: $path\n진행 순서:\n"
        . $self->order_text($plan)
        . "\n전체 테스트: $plan->{full_test}\n"
        . _commands_text($commands)
        . how_to_approve());
}

# 기준 폴더가 있으면 <루트>/<기준 폴더>가 실제 폴더여야 합니다. 아니면 오류 문구, 맞거나 검사할 수 없으면 undef입니다.
# 프로젝트 폴더에 git init을 해서 루트가 바뀌면 옛 루트 기준의 기준 폴더가 어긋나므로 여기서 알립니다.
sub _base_error {
    my ($root, $base) = @_;
    return undef unless defined $base && length $base && defined $root && length $root;
    return undef if -d encode_utf8("$root/$base");
    return "기준 폴더 '${base}'가 지금 저장소 루트(${root}) 아래에 없습니다(${root}/${base}가 폴더가 아닙니다). "
        . '루트는 git 최상위 폴더(git 저장소가 아니면 지금 cwd)입니다. 기준 폴더를 루트 기준으로 고치거나 지웁니다';
}

# 통과 안내의 프로젝트 명령 목록과 승인 질문 안내입니다. 명령이 없으면 빈 문자열입니다.
sub _commands_text {
    my ($commands) = @_;
    return '' unless @$commands;
    return "프로젝트 명령(승인하면 그 단위를 맡은 서브에이전트만 실행할 수 있습니다):\n"
        . join('', map { "- `$_->{cmd}` (" . join(', ', @{ $_->{units} }) . ")\n" } @$commands)
        . "승인 질문 문장에 프로젝트 명령을 하나씩 글자 그대로 넣어 사용자가 질문 창에서 확인하게 합니다.\n";
}

# 진행 순서: 선행 깊이마다 한 줄. 같은 줄의 단위는 동시에 진행할 수 있습니다.
sub order_text {
    my ($self, $plan) = @_;
    my $waves = $self->{planfile}->waves($plan);
    my $i = 0;
    return join "\n", map { ++$i . '. ' . join(', ', @$_) . (@$_ > 1 ? ' (동시에 진행)' : '') } @$waves;
}

# 승인 답: "승인", "승인 (추천)", "승인(추천)" 가운데 하나와 같아야 합니다(앞뒤 공백 무시).
# "승인 전에 ..." 같은 답은 승인이 아닙니다.
sub is_approval {
    my ($self, $answer) = @_;
    (my $a = $answer // '') =~ s/^\s+|\s+$//g;
    return (grep { $a eq $_ } PLAN_YES, PLAN_YES . ' ' . RECOMMEND_MARK, PLAN_YES . RECOMMEND_MARK) ? 1 : 0;
}

sub resolve {
    my ($self, $ctx, $arg) = @_;
    return undef unless defined $arg && length $arg;
    return $arg if $arg =~ m{^/};
    my $cwd = $ctx->cwd;
    return (defined $cwd && length $cwd) ? "$cwd/$arg" : $arg;
}

sub _md5 { md5_hex(encode_utf8($_[0])) }

sub _read {
    my ($path) = @_;
    open my $fh, '<:encoding(UTF-8)', $path or return (undef, "$!");
    local $/;
    my $text = <$fh>;
    close $fh;
    return ($text // '');
}

# ---- 서브에이전트가 멈출 때 ----
# 구현 중 plan 신호로 계획 단계에 돌아온 경우, 멈춘 서브에이전트에 묶인 단위를 todo로 되돌리고 묶음을 풉니다.
# tdd 기록은 남겨 다시 승인받은 뒤 다른 에이전트가 이어 받습니다. 멈춤은 막지 않습니다.
# 계획 검사에 실패하면 plan이 지워지므로 단위 목록이 아니라 work를 직접 훑습니다.
sub on_subagent_stop {
    my ($self, $ctx, $state, $flow) = @_;
    my $agent = $ctx->agent_id;
    my $w = $state->get('work');
    return undef unless defined $agent && ref $w eq 'HASH';
    my $changed = 0;
    for my $u (values %$w) {
        next unless ref $u eq 'HASH' && defined $u->{agent} && $u->{agent} eq $agent && ($u->{status} // '') ne 'done';
        $u->{status} = 'todo';
        delete @{$u}{qw(agent assigned_at)};
        $changed = 1;
    }
    $state->set(work => $w) if $changed;
    return undef;
}

# ---- 답을 받은 뒤 ----
sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my ($q) = grep { $_->{header} eq PLAN_HEADER } $ctx->answered_questions;
    return undef unless $q;
    my $answer = $q->{answer} // '';
    my $r = $self->result;
    my $plan = $state->get('plan');
    if (!$self->is_approval($answer)) {
        $state->del('plan');
        return $r->add_context("[dev-flow] 승인하지 않았습니다(답: $answer). "
            . "계획서를 고친 뒤 `: dev-flow plan <경로>`로 다시 검사받습니다. 통과하면 header \"" . PLAN_HEADER . "\"으로 다시 묻습니다.");
    }
    if (ref $plan ne 'HASH') {
        return $r->add_context("[dev-flow] 검사를 통과한 계획서가 없어 구현 단계로 넘어가지 않았습니다. "
            . "먼저 Bash로 `: dev-flow plan <경로>`를 실행해 계획서를 검사받은 뒤 다시 승인받습니다.");
    }
    if (!$self->plan_unchanged($plan)) {
        return $r->add_context("[dev-flow] 계획서가 검사 뒤에 바뀌었습니다. `: dev-flow plan $plan->{path}`로 다시 검사받습니다. "
            . "검사를 통과하면 header \"" . PLAN_HEADER . "\"으로 다시 승인받습니다.");
    }
    $state->set(plan => { %$plan, approved => 1 });
    $flow->go($state, 'implement');
    my $next = $flow->{phases}{implement};
    $next->enter($ctx, $state, $flow) if $next && $next->can('enter');    # 예: 계획에서 사라진 단위의 진행 기록 정리
    my $text = "[dev-flow] 사용자가 계획을 승인했습니다. 구현 단계로 넘어갑니다.";
    my $g = $next ? $next->guidance($ctx, $state) : undef;    # 구현 단계가 아직 없으면 붙이지 않습니다.
    $text .= "\n$g" if defined $g && length $g;
    return $r->add_context($text);
}

1;
