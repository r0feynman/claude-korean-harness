package Harness::DevFlow::Phase::Implement;
# 구현 단계: 승인된 계획(상태의 plan 칸)에 따라 작업 단위를 서브에이전트에게 맡깁니다.
#   메인 세션은 오케스트레이터입니다. 코드와 테스트는 직접 고치지 않고, MainPolicy가 허용한 경로(계획서와 문서)와
#   Bash(읽기 전용, git, gh, 그리고 계획의 단위 테스트와 전체 테스트 명령)만 씁니다.
#   단위별 진행 상태는 상태의 work 칸에 둡니다: work => { <단위> => { status => 'todo'|'active'|'done', ... } }
#   work에 없는 단위는 todo입니다. work를 읽고 쓰는 일은 work, unit_status, set_unit 메서드로만 합니다.
#   에이전트 배정: 메인 세션이 부르는 에이전트는 읽기 전용까지 모두 개수에 들어가고, 상한($flow->slots)을 넘으면 막습니다.
#   쓰기 에이전트는 프롬프트에 `: dev-flow unit <단위>`로 단위 하나를 알려야 하고, 통과하면 그 단위를 active로 표시합니다.
#   상한은 "에이전트 추가" 질문에 사용자가 "N개까지 허용"으로 답하면 올립니다.
#   TDD 관문: 서브에이전트가 `: dev-flow unit <단위>`를 보내면 그 단위에 묶습니다(work.<단위>.agent).
#   묶인 서브에이전트는 그 단위의 파일만 고칠 수 있고, 코드 단위는 TddUnit(work.<단위>.tdd)이 red → green → refactor를 지킵니다.
#   테스트는 `<단위 테스트 명령>; echo "dev-flow-exit=$?"` 형식으로 실행하고, 결과의 종료 코드를 읽어 단계를 옮깁니다.
#   완료: `: dev-flow done <단위>`로 단위를 끝내고(코드 단위는 TddUnit can_finish를 통과해야 함), 모두 끝나면 메인 세션이
#   `: dev-flow complete`로 요구사항을 마칩니다. 단위를 끝내지 않은 서브에이전트의 SubagentStop은 한 번 막습니다.
#   배정만 되고 설정 assign_ttl(초)이 지나도록 에이전트가 묶이지 않은 단위는 todo로 봅니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::MainPolicy;
use Harness::DevFlow::TddUnit;

use constant STATUS_LABEL => { todo => '대기', active => '진행 중', done => '완료' };

sub name    { 'implement' }
sub signals { qw(unit done complete) }
my %SIGNAL = (unit => 'signal_unit', done => 'signal_done', complete => 'signal_complete');

my %PATH_TOOL = map { $_ => 1 } qw(Write Edit MultiEdit NotebookEdit);
# 테스트 실행 명령 앞에 붙일 수 있는 `cd <폴더> && `. 폴더 이름에 명령을 끼울 수 있는 글자는 받지 않습니다.
my $CD = qr{cd\s+(?:"[^"\$`]*"|'[^']*'|[^\s;&|`\$()<>"']+)\s*&&\s*};

sub init {
    my ($self) = @_;
    $self->{policy} = Harness::DevFlow::MainPolicy->new(config => $self->config, bash => $self->{bash});
    my $ttl = $self->config->get('assign_ttl', 600);
    $self->{assign_ttl} = (defined $ttl && $ttl =~ /^\d+$/) ? 0 + $ttl : 600;
}

sub policy { $_[0]{policy} }

# DevFlow 모듈: 넘겨받은 $flow가 없으면(예: 계획 단계가 안내문만 빌려 갈 때) 만들 때 받은 flow를 씁니다.
sub flow { my ($self, $flow) = @_; $flow // $self->{flow} }

# 서브에이전트 개수(AgentSlots). flow가 없으면 undef입니다.
sub slots {
    my ($self, $state, $flow) = @_;
    $flow = $self->flow($flow);
    return $flow ? $flow->slots($state) : undef;
}

# ---- 계획과 진행 상태 ----
sub _hash { my ($v) = @_; ref $v eq 'HASH' ? $v : {} }
sub plan  { my ($self, $state) = @_; _hash($state->get('plan')) }
sub work  { my ($self, $state) = @_; _hash($state->get('work')) }
sub units { my ($self, $state) = @_; @{ $self->plan($state)->{units} // [] } }
sub unit  { my ($self, $state, $id) = @_; my ($u) = grep { $_->{id} eq ($id // '') } $self->units($state); $u }
sub is_code { my ($self, $unit) = @_; ($unit->{kind} // '') eq '코드' }
sub files_text { my ($self, $unit) = @_; join ', ', @{ $unit->{files} // [] } }

# 고치려고 꺼낸 work 해시입니다. 상태에 없으면 만들어 넣습니다. 안쪽을 고친 뒤에는 save_work를 부릅니다.
sub work_for_update {
    my ($self, $state) = @_;
    my $w = $state->get('work');
    $state->set(work => $w = {}) unless ref $w eq 'HASH';
    return $w;
}
sub save_work { my ($self, $state) = @_; $state->set(work => $self->work_for_update($state)) }

# 코드 단위의 TDD 진행(TddUnit). 데이터가 없으면 red로 만듭니다. 바꿨으면 save_work를 부릅니다.
sub tdd {
    my ($self, $state, $id) = @_;
    my $w = $self->work_for_update($state);
    $w->{$id} = {} unless ref $w->{$id} eq 'HASH';
    $w->{$id}{tdd} = {} unless ref $w->{$id}{tdd} eq 'HASH';
    return Harness::DevFlow::TddUnit->new(data => $w->{$id}{tdd});
}

# 이 에이전트에게 묶인 진행 중 단위 (없으면 undef)
sub agent_unit {
    my ($self, $state, $agent) = @_;
    return undef unless defined $agent;
    my $w = $self->work($state);
    for my $u ($self->units($state)) {
        my $x = $w->{ $u->{id} };
        return $u if ref $x eq 'HASH' && ($x->{status} // '') eq 'active' && ($x->{agent} // '') eq $agent;
    }
    return undef;
}

sub unit_status {
    my ($self, $state, $id) = @_;
    my $u = $self->work($state)->{$id};
    return 'todo' unless ref $u eq 'HASH' && $u->{status};
    return 'todo' if $self->assignment_expired($u);
    return $u->{status};
}

# 배정만 되고 assign_ttl이 지나도록 에이전트가 묶이지 않은 단위 (Agent 호출이 다른 훅에 막힌 경우 등)
sub assignment_expired {
    my ($self, $u) = @_;
    return $u->{status} eq 'active' && !defined $u->{agent} && defined $u->{assigned_at}
        && time - $u->{assigned_at} > $self->{assign_ttl};
}

# 단위 하나의 칸을 고칩니다. 주지 않은 칸은 그대로 두고, undef로 준 칸은 지웁니다.
sub set_unit {
    my ($self, $state, $id, %fields) = @_;
    my %work = %{ $self->work($state) };
    my %unit = (%{ $work{$id} // {} }, %fields);
    delete @unit{ grep { !defined $fields{$_} } keys %fields };
    $work{$id} = \%unit;
    $state->set(work => \%work);
}

# 아직 끝나지 않은 단위들 (계획 순서)
sub remaining_units { my ($self, $state) = @_; grep { $self->unit_status($state, $_) ne 'done' } map { $_->{id} } $self->units($state) }

# 아직 끝나지 않은 선행 단위들
sub waiting_deps {
    my ($self, $state, $unit) = @_;
    return grep { $self->unit_status($state, $_) ne 'done' } @{ $unit->{deps} // [] };
}
sub deps_done { my ($self, $state, $unit) = @_; !$self->waiting_deps($state, $unit) }

# 지금 시작할 수 있는 단위: 자신은 todo이고 선행이 모두 done입니다. 계획의 순서를 따릅니다.
sub ready_units {
    my ($self, $state) = @_;
    return map { $_->{id} }
        grep { $self->unit_status($state, $_->{id}) eq 'todo' && $self->deps_done($state, $_) } $self->units($state);
}

# 메인 세션이 실행해도 되는 테스트 명령: 계획의 단위 테스트와 전체 테스트
sub test_commands {
    my ($self, $state) = @_;
    my $p = $self->plan($state);
    return grep { defined && length } (map { $_->{test} } $self->units($state)), $p->{full_test};
}

# ---- 안내문 ----
sub progress_table {
    my ($self, $state) = @_;
    return join "\n", '| 단위 | 종류 | 상태 |', '|---|---|---|',
        map { "| $_->{id} | $_->{kind} | " . STATUS_LABEL->{ $self->unit_status($state, $_->{id}) } . ' |' } $self->units($state);
}

sub rules {
    my ($self, $limit) = @_;
    my ($h, $w, $mark) = (AGENT_HEADER, AGENT_WAIT, RECOMMEND_MARK);
    return <<"EOF";
이 단계에서 메인 세션은 오케스트레이터입니다.
1. 코드와 테스트는 직접 고치지 않습니다. 작업 단위마다 서브에이전트(Agent)에게 맡깁니다.
2. 작업 단위 하나를 맡길 때 Agent 프롬프트에 "가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행하라"는 지시를 넣습니다.
3. 선행 단위가 모두 끝난 단위만 맡깁니다. 서로 병렬인 단위는 함께 맡길 수 있습니다.
4. 동시에 실행 중인 서브에이전트는 ${limit}개까지입니다. 읽기 전용 에이전트도 개수에 들어갑니다.
   더 띄워야 하면 AskUserQuestion header "$h"으로 승인받습니다. 선택지는 "<상한+1>개까지 허용 $mark"와 "$w"입니다.
5. 작업 단위가 끝날 때마다 사용자에게 단위별 상태를 짧은 표로 보여 줍니다.
6. 계획서와 문서 고치기, 커밋, 테스트 실행은 메인 세션이 직접 해도 됩니다.
EOF
}

sub guidance {
    my ($self, $ctx, $state) = @_;
    my $full = $self->plan($state)->{full_test};
    my $slots = $self->slots($state);
    return "[dev-flow] 지금은 구현 단계입니다. 요구사항: " . $self->title_of($state) . "\n"
        . "진행 표:\n" . $self->progress_table($state) . "\n"
        . $self->ready_text($state) . "\n"
        . (defined $full ? "전체 테스트: $full\n" : '')
        . ($slots ? '동시 실행 서브에이전트: 실행 중 ' . $slots->active . '개 / 상한 ' . $slots->limit . "개\n" : '')
        . $self->rules($slots ? $slots->limit : 5);
}

sub ready_text {
    my ($self, $state) = @_;
    my @ready = $self->ready_units($state);
    return '지금 시작할 수 있는 단위: ' . (@ready ? join(', ', @ready) : '없음');
}

# ---- 도구 실행 전 (메인 세션) ----
sub before_tool {
    my ($self, $ctx, $state, $flow) = @_;
    my $t = $ctx->tool_name;
    return $self->before_agent($ctx, $state, $flow) if $t eq 'Agent' || $t eq 'Task';
    return undef unless $self->is_mutating($ctx);
    my ($ok, $why) = $self->policy->check($ctx, $self->test_commands($state));
    return undef if $ok;
    return $self->result->block("[dev-flow] $why 구현 단계에서 메인 세션은 코드를 직접 고치지 않습니다. "
        . "이 일은 작업 단위를 맡은 서브에이전트에게 맡깁니다.");
}

# ---- 에이전트 배정 ----
# 자리와 단위를 모두 검사한 뒤에만 단위 상태를 바꿉니다. 막히면 아무것도 바꾸지 않습니다.
sub before_agent {
    my ($self, $ctx, $state, $flow) = @_;
    my $slots = $self->slots($state, $flow);
    if ($slots && !$slots->has_room) {
        my ($n, $limit) = ($slots->active, $slots->limit);
        return $self->result->block("[dev-flow] 동시에 실행 중인 서브에이전트가 상한에 닿아 막았습니다(실행 중 ${n}개, 상한 ${limit}개). "
            . "읽기 전용 에이전트도 개수에 들어갑니다. 하나가 끝나기를 기다리거나, 더 띄워야 하면 AskUserQuestion으로 승인받습니다. "
            . 'header "' . AGENT_HEADER . '", 선택지 "' . ($limit + 1) . '개까지 허용 ' . RECOMMEND_MARK . '"과 "' . AGENT_WAIT . '".');
    }
    return undef unless $self->is_mutating($ctx);    # 읽기 전용 에이전트는 단위를 맡지 않습니다.
    my ($id, $why) = $self->assignable_unit($state, $ctx->tool_input->{prompt});
    return $self->result->block("[dev-flow] 구현 단계에서 쓰기 에이전트 배정을 막았습니다. $why " . $self->ready_text($state))
        unless defined $id;
    $self->set_unit($state, $id, status => 'active', assigned_at => time);
    return undef;
}

# 프롬프트에 적힌 단위 이름들 (중복은 하나로, 적힌 순서대로)
sub prompt_units {
    my ($self, $prompt) = @_;
    my %seen;
    return grep { !$seen{$_}++ } ($prompt // '') =~ /:\s*dev-flow\s+unit\s+([A-Za-z][A-Za-z0-9_-]*)/g;
}

# 돌려주는 값: (단위 이름) 또는 (undef, 이유)
sub assignable_unit {
    my ($self, $state, $prompt) = @_;
    my @ids = $self->prompt_units($prompt);
    return (undef, '프롬프트에 맡길 작업 단위가 없습니다. Agent 프롬프트에 "가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행하라"는 지시를 넣습니다.')
        unless @ids;
    return (undef, '프롬프트에 작업 단위가 여럿(' . join(', ', @ids) . ') 있습니다. 에이전트 하나에는 단위 하나만 맡기고, 병렬 단위는 에이전트를 따로 띄웁니다.')
        if @ids > 1;
    my ($id) = @ids;
    my $unit = $self->unit($state, $id) or return (undef, $self->not_in_plan($state, $id));
    my $status = $self->unit_status($state, $id);
    return (undef, "`$id`은 이미 끝났습니다.") if $status eq 'done';
    return (undef, "`$id`은 이미 다른 에이전트가 맡고 있습니다.") if $status eq 'active';
    my @wait = $self->waiting_deps($state, $unit);
    return (undef, "`$id`의 선행 단위(" . join(', ', @wait) . ')가 아직 끝나지 않았습니다.') if @wait;
    return ($id);
}

sub not_in_plan {
    my ($self, $state, $id) = @_;
    return "`$id`은 계획에 없는 단위입니다. 계획의 단위: " . join(', ', map { $_->{id} } $self->units($state)) . '.';
}

# ---- 신호 ----
sub signal {
    my ($self, $ctx, $state, $flow, $act, $arg) = @_;
    my $method = $SIGNAL{$act} or return undef;
    return $self->$method($ctx, $state, $flow, $arg);
}

# ---- 서브에이전트: 단위 알리기 (unit 신호) ----
sub signal_unit {
    my ($self, $ctx, $state, $flow, $arg) = @_;
    my $r = $self->result;
    return $r->add_context('[dev-flow] `: dev-flow unit` 신호는 작업 단위를 맡은 서브에이전트가 보냅니다. '
        . '메인 세션은 Agent 프롬프트에 이 신호를 가장 먼저 실행하라는 지시를 넣어 단위를 맡깁니다.') unless $ctx->is_subagent;
    my ($unit, $why) = $self->bindable_unit($ctx, $state, $arg);
    return $r->add_context("[dev-flow] 작업 단위를 맡지 못했습니다. $why") unless $unit;
    $self->set_unit($state, $unit->{id}, agent => $ctx->agent_id);
    if ($self->is_code($unit)) {    # 같은 에이전트가 다시 보내면 지금 TDD 단계를 그대로 둡니다.
        $self->tdd($state, $unit->{id});
        $self->save_work($state);
    }
    return $r->add_context($self->unit_brief($state, $unit));
}

# 돌려주는 값: (단위) 또는 (undef, 이유)
sub bindable_unit {
    my ($self, $ctx, $state, $id) = @_;
    return (undef, '단위 이름이 없습니다. `: dev-flow unit <단위>`로 보냅니다.') unless defined $id && length $id;
    my $unit = $self->unit($state, $id) or return (undef, $self->not_in_plan($state, $id));
    my $agent = $ctx->agent_id;
    my $mine = $self->agent_unit($state, $agent);
    return (undef, "이 에이전트는 이미 $mine->{id}을 맡고 있습니다. 에이전트 하나는 단위 하나만 맡습니다.")
        if $mine && $mine->{id} ne $id;
    my $status = $self->unit_status($state, $id);
    return (undef, "`$id`은 이미 끝난 단위입니다.") if $status eq 'done';
    return (undef, "`$id`은 메인 세션이 아직 맡기지 않았습니다. 메인 세션이 Agent로 맡긴 단위만 알릴 수 있습니다.")
        unless $status eq 'active';
    my $owner = $self->work($state)->{$id}{agent};
    return (undef, "`$id`은 다른 에이전트가 이미 맡고 있습니다.") if defined $owner && $owner ne $agent;
    return ($unit);
}

# 테스트 실행 명령: `<단위 테스트 명령>; echo "dev-flow-exit=$?"` (앞에 `cd <폴더> && `를 붙일 수 있음)
sub run_command { my ($self, $unit) = @_; "$unit->{test}; echo \"dev-flow-exit=\$?\"" }

sub is_test_run {
    my ($self, $unit, $cmd) = @_;
    my $test = $unit->{test};
    return 0 unless defined $test && length $test && defined $cmd;
    return $cmd =~ /^\s*(?:$CD)?\Q$test\E\s*;\s*echo\s+"?dev-flow-exit=\$\?"?\s*$/ ? 1 : 0;
}

sub unit_brief {
    my ($self, $state, $unit) = @_;
    my $id = $unit->{id};
    my $text = "[dev-flow] 작업 단위 $id($unit->{kind})을 맡았습니다.\n"
        . '고칠 수 있는 파일: ' . $self->files_text($unit) . "\n"
        . "목록에 없는 파일이 필요하면 고치지 말고 메인 세션에 계획 수정을 요청합니다.\n";
    if ($self->is_code($unit)) {
        my $run = $self->run_command($unit);
        $text .= <<"EOF";
TDD 순서를 지킵니다. 훅이 단계마다 고칠 수 있는 파일을 정합니다.
1. red: 테스트 파일만 고치고, 테스트를 실행해 실패를 확인합니다.
2. green: 구현 파일만 고쳐 테스트를 통과시킵니다. 테스트 파일은 잠깁니다.
3. refactor: 정리한 뒤 테스트를 다시 실행해 통과시킵니다.
테스트는 정확히 이 형식으로 실행합니다(필요하면 앞에 `cd <폴더> && `를 붙입니다). 훅이 결과의 종료 코드를 읽어 단계를 옮깁니다.
$run
지금 단계: @{[ $self->tdd($state, $id)->stage ]}
EOF
    }
    else {
        $text .= "이 단위는 TDD 순서 없이 파일 목록 안에서만 고칩니다. 확인 방법: " . ($unit->{test} // '(없음)') . "\n";
    }
    return $text . "다 끝나면 Bash로 `: dev-flow done $id`을 실행합니다.";
}

# ---- 서브에이전트: 도구 실행 전 ----
sub before_subagent_tool {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $self->is_mutating($ctx);
    my $unit = $self->agent_unit($state, $ctx->agent_id)
        or return $self->result->block('[dev-flow] 맡은 작업 단위가 없어 막았습니다. 먼저 `: dev-flow unit <단위>`를 실행해 맡은 단위를 알립니다.');
    my $tool = $ctx->tool_name;
    return $self->check_subagent_edit($ctx, $state, $unit) if $PATH_TOOL{$tool};
    return $self->check_subagent_bash($ctx, $state, $unit) if $tool eq 'Bash';
    return undef;
}

sub check_subagent_edit {
    my ($self, $ctx, $state, $unit) = @_;
    my $path = $ctx->tool_file_path;
    my $file = $self->plan_file($ctx->cwd, $path, $unit);
    return $self->result->block('[dev-flow] `' . ($path // '(경로 없음)') . "`은 $unit->{id}의 파일 목록("
        . $self->files_text($unit) . ')에 없습니다. 계획에 없는 파일입니다. 메인 세션에 계획 수정을 요청합니다.')
        unless defined $file;
    return undef unless $self->is_code($unit);
    my $tdd = $self->tdd($state, $unit->{id});
    my ($ok, $why) = $tdd->can_edit($file);    # 테스트 파일 판정은 계획에 적힌 경로로 합니다.
    return $self->result->block("[dev-flow] $unit->{id}: $why") unless $ok;
    $tdd->edited;
    $self->save_work($state);
    return undef;
}

sub check_subagent_bash {
    my ($self, $ctx, $state, $unit) = @_;
    return undef if $self->is_test_run($unit, $ctx->bash_command);
    return undef unless $self->is_code($unit) && $self->tdd($state, $unit->{id})->stage eq 'red';
    return $self->result->block("[dev-flow] $unit->{id}: red 단계에서는 테스트를 쓰고 실행하는 일만 합니다. "
        . '테스트는 `' . $self->run_command($unit) . '` 형식으로 실행합니다.');
}

# 고치려는 경로가 단위의 어느 파일인지 찾습니다. 계획의 경로는 cwd가 아닌 하위 폴더 기준일 수 있으므로,
# 정규화한 경로가 "/<계획 파일>"로 끝나거나 cwd 기준 상대 경로와 같으면 같은 파일로 봅니다. 돌려주는 값: 계획 파일 또는 undef
sub plan_file {
    my ($self, $cwd, $path, $unit) = @_;
    my $p = _norm($path) // return undef;
    my $rel = $p;
    if ($p =~ m{^/} && defined $cwd && length $cwd) {
        (my $base = $cwd) =~ s{/+$}{};
        $rel = substr $p, length("$base/") if index($p, "$base/") == 0;
    }
    for my $f (@{ $unit->{files} // [] }) {
        my $nf = _norm($f) // next;
        $nf =~ s{^/+}{};
        return $f if $rel eq $nf || substr("/$p", -length("/$nf")) eq "/$nf";
    }
    return undef;
}

# "./"와 겹친 "/"를 정리합니다. ".."이 들어간 경로는 판정하지 않습니다(undef).
sub _norm {
    my ($p) = @_;
    return undef unless defined $p && length $p;
    $p =~ s/^\s+|\s+$//g;
    return undef if grep { $_ eq '..' } split m{/+}, $p;
    $p =~ s{/+}{/}g;
    1 while $p =~ s{(^|/)\./}{$1};
    return length $p ? $p : undef;
}

# ---- 서브에이전트: 테스트 실행 뒤 ----
sub after_bash {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $ctx->is_subagent;
    my $unit = $self->agent_unit($state, $ctx->agent_id) or return undef;
    return undef unless $self->is_code($unit) && $self->is_test_run($unit, $ctx->bash_command);
    my $r = $self->result;
    my @codes = $ctx->bash_stdout =~ /dev-flow-exit=(\d+)/g;
    return $r->add_context('[dev-flow] 테스트 결과에서 `dev-flow-exit=숫자`를 찾지 못해 기록하지 않았습니다. 테스트는 `'
        . $self->run_command($unit) . '` 형식으로 다시 실행합니다.') unless @codes;
    my $tdd = $self->tdd($state, $unit->{id});
    my $msg = $tdd->record_run($codes[-1]);
    $self->save_work($state);
    return $r->add_context("[dev-flow] $unit->{id} 테스트 결과(종료 코드 $codes[-1]): $msg 지금 단계: " . $tdd->stage);
}

# ---- 단위 끝내기 (done 신호) ----
sub signal_done {
    my ($self, $ctx, $state, $flow, $id) = @_;
    my $r = $self->result;
    my ($unit, $why) = $self->finishable_unit($ctx, $state, $id);
    return $r->add_context("[dev-flow] 작업 단위를 끝내지 못했습니다. $why") unless $unit;
    if ($self->is_code($unit)) {
        $self->tdd($state, $id)->finish;
        $self->save_work($state);
    }
    $self->set_unit($state, $id, status => 'done', agent => undef, assigned_at => undef);
    return $r->add_context($self->done_text($state, $unit));
}

# 돌려주는 값: (단위) 또는 (undef, 이유). 서브에이전트는 자신이 맡은 단위만, 메인 세션은 선행이 끝난 단위를 끝낼 수 있습니다.
sub finishable_unit {
    my ($self, $ctx, $state, $id) = @_;
    return (undef, '단위 이름이 없습니다. `: dev-flow done <단위>`로 보냅니다.') unless defined $id && length $id;
    my $unit = $self->unit($state, $id) or return (undef, $self->not_in_plan($state, $id));
    return (undef, "`$id`은 이미 끝났습니다.") if $self->unit_status($state, $id) eq 'done';
    if ($ctx->is_subagent) {
        my $mine = $self->agent_unit($state, $ctx->agent_id);
        return (undef, "서브에이전트는 자신이 맡은 단위만 끝낼 수 있습니다. `$id`을 맡지 않았습니다.")
            unless $mine && $mine->{id} eq $id;
    }
    my @wait = $self->waiting_deps($state, $unit);
    return (undef, "`$id`의 선행 단위(" . join(', ', @wait) . ')가 아직 끝나지 않았습니다.') if @wait;
    if ($self->is_code($unit)) {
        my ($ok, $no) = $self->tdd($state, $id)->can_finish;
        return (undef, "$id: $no") unless $ok;
    }
    return ($unit);
}

sub done_text {
    my ($self, $state, $unit) = @_;
    my $text = "[dev-flow] 작업 단위 $unit->{id}을 끝냈습니다.\n진행 표:\n" . $self->progress_table($state) . "\n"
        . $self->ready_text($state) . "\n"
        . "메인 세션은 사용자에게 진행 표를 보여 줍니다. 서브에이전트라면 최종 보고에 이 표를 넣습니다.";
    return $text if $self->remaining_units($state);
    my $full = $self->plan($state)->{full_test} // '(없음)';
    return "$text\n모든 단위가 끝났습니다. 메인 세션은 전체 테스트(`$full`)를 실행해 통과를 확인한 뒤 Bash로 `: dev-flow complete`를 보냅니다.";
}

# ---- 요구사항 마치기 (complete 신호, 메인 세션) ----
sub signal_complete {
    my ($self, $ctx, $state, $flow) = @_;
    my $r = $self->result;
    return $r->add_context('[dev-flow] `: dev-flow complete`는 메인 세션이 보냅니다. '
        . '서브에이전트는 맡은 단위를 `: dev-flow done <단위>`로 끝내고 결과를 보고합니다.') if $ctx->is_subagent;
    my @left = $self->remaining_units($state);
    return $r->add_context('[dev-flow] 남은 단위가 있어 요구사항을 마치지 않았습니다. 남은 단위: ' . join(', ', @left) . ".\n"
        . $self->ready_text($state)) if @left;
    my $full  = $self->plan($state)->{full_test} // '(없음)';
    my $table = $self->progress_table($state);
    my %final = map { ($_->{id} => $self->unit_status($state, $_->{id})) } $self->units($state);
    $self->flow($flow)->finish($state, $ctx, units => \%final);
    return $r->add_context("[dev-flow] 요구사항을 마쳤습니다. 전체 테스트(`$full`) 출력과 단위별 진행 표를 증거로 사용자에게 보고합니다.\n"
        . "진행 표:\n$table");
}

# ---- 서브에이전트 시작과 끝 ----
sub on_subagent_start {
    my ($self, $ctx, $state, $flow) = @_;
    return $self->result->add_context(<<'EOF');
[dev-flow] 지금은 구현 단계입니다. 작업 단위를 맡았으면 가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행합니다. 훅이 고칠 수 있는 파일과 지금 단계를 알려 줍니다.
코드 단위는 TDD 순서를 지킵니다: red(테스트 파일만 고치고 실행해 실패 확인) → green(구현 파일만 고쳐 통과) → refactor(정리 뒤 다시 통과).
테스트는 `<단위 테스트 명령>; echo "dev-flow-exit=$?"` 형식으로 실행합니다.
다 끝나면 Bash로 `: dev-flow done <단위>`를 실행합니다. 끝내지 못하면 이유를 보고합니다. 조사만 맡았다면 이 안내는 무시합니다.
EOF
}

# 맡은 단위를 끝내지 않고 멈추려 하면 한 번 막습니다. 다시 멈추려 하면(stop_hook_active) 단위를 todo로 되돌려 다른 에이전트가 이어 받게 합니다.
sub on_subagent_stop {
    my ($self, $ctx, $state, $flow) = @_;
    my $unit = $self->agent_unit($state, $ctx->agent_id) or return undef;
    my $id = $unit->{id};
    if ($ctx->stop_hook_active) {
        $self->set_unit($state, $id, status => 'todo', agent => undef, assigned_at => undef);    # tdd 기록은 남깁니다.
        return undef;
    }
    my $stage = $self->is_code($unit) ? $self->tdd($state, $id)->stage : '진행 중';
    return $self->result->block("[dev-flow] 작업 단위 ${id}을 끝내지 않았습니다. 지금 단계 $stage. "
        . "끝냈으면 Bash로 `: dev-flow done $id`을 실행하고, 끝내지 못하면 이유를 보고합니다.");
}

# ---- 답을 받은 뒤: 에이전트 상한 올리기 ----
sub after_question {
    my ($self, $ctx, $state, $flow) = @_;
    my ($q) = grep { $_->{header} eq AGENT_HEADER } $ctx->answered_questions;
    return undef unless $q;
    my $answer = $q->{answer} // '';
    my $slots = $self->slots($state, $flow) or return undef;
    my $r = $self->result;
    if ($answer =~ /(\d+)\s*개/) {
        my $n = $1;
        if ($slots->set_limit($n)) {
            $self->flow($flow)->save_slots($state);
            return $r->add_context("[dev-flow] 동시 실행 서브에이전트 상한을 ${n}개로 올렸습니다. 이 요구사항이 끝날 때까지 유지됩니다.");
        }
        return $r->add_context("[dev-flow] 답한 ${n}개가 지금 상한 " . $slots->limit . '개보다 크지 않아 상한을 그대로 둡니다. '
            . '하나가 끝나기를 기다리거나, 더 큰 수로 다시 승인받습니다.');
    }
    return $r->add_context("[dev-flow] 사용자가 에이전트를 더 띄우지 않기로 했습니다(답: $answer). "
        . '실행 중인 서브에이전트 하나가 끝나기를 기다립니다. 끝나면 다음 단위를 맡깁니다.');
}

1;
