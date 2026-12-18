package Harness::DevFlow::Phase::Implement;
# 구현 단계: 승인된 계획(상태의 plan 칸)에 따라 작업 단위를 서브에이전트에게 맡깁니다.
#   메인 세션은 오케스트레이터입니다. 코드와 테스트는 직접 고치지 않고, MainPolicy가 허용한 경로(계획서와 문서)와
#   Bash(읽기 전용, git, gh, 그리고 계획의 단위 테스트와 전체 테스트 명령)만 씁니다.
#   단위별 진행 상태는 상태의 work 칸에 둡니다: work => { <단위> => { status => 'todo'|'active'|'done', ... } }
#   work에 없는 단위는 todo입니다. work를 읽고 쓰는 일은 work, unit_status, set_unit 메서드로만 합니다.
#   에이전트 배정: 메인 세션이 부르는 에이전트는 읽기 전용까지 모두 개수에 들어가고, 상한을 넘으면 DevFlow의 check_room이 막습니다.
#   쓰기 에이전트는 프롬프트에 `: dev-flow unit <단위>`로 단위 하나를 알려야 하고, 통과하면 그 단위를 active로 표시합니다.
#   상한은 "에이전트 추가" 질문에 사용자가 "N개까지 허용"으로 답하면 올립니다.
#   TDD 관문: 서브에이전트가 `: dev-flow unit <단위>`를 보내면 그 단위에 묶습니다(work.<단위>.agent).
#   묶인 서브에이전트는 그 단위의 파일만 고칠 수 있고, 코드 단위는 TddUnit(work.<단위>.tdd)이 red → green → refactor를 지킵니다.
#   경로 판정의 기준은 저장소 루트(plan.root, 없으면 계획 단계의 root_for, flow도 없으면 cwd)입니다. 도구의 상대 경로는 cwd로 풉니다.
#   파일은 정규화한 절대 경로가 <루트>/<단위의 paths 항목>과 정확히 같아야 합니다(paths가 없는 오래된 계획은 <루트>/<기준 폴더>/<계획 파일>).
#   그래서 기준 폴더 바깥 파일(예: ../../README.md)도 루트 안이면 고칠 수 있습니다.
#   Bash는 읽기 전용, 그 단위의 테스트 실행 명령, 설정 subagent_bash_allow의 앞부분과 맞는 조각(준비와 검사 명령),
#   설정 subagent_heredoc_allow의 앞부분을 heredoc으로 실행하는 명령(예: ego-browser nodejs <<'JS' … JS)만 실행할 수 있습니다.
#   계획의 프로젝트 명령(plan.commands)은 그 명령을 선언한 단위를 맡은 서브에이전트에게만 같은 규칙의 앞부분으로 더합니다.
#   메인 세션은 선언한 명령도 실행할 수 없습니다(MainPolicy가 판정).
#   테스트는 `[cd <폴더> && ]<단위 테스트 명령>; echo "dev-flow-exit=$?"` 형식으로 실행하고(기준 폴더가 있으면 cd가 있거나 cwd가
#   기준 폴더여야 하고, cd 대상은 <루트>/<기준 폴더>와 같아야 함), stdout의 마지막 줄 `dev-flow-exit=숫자`를 읽어 단계를 옮깁니다.
#   안내하는 폴더는 루트를 알면 늘 <루트>/<기준 폴더>의 절대 경로입니다.
#   비교 전에 2>&1, >/dev/null 같은 리다이렉션은 지웁니다.
#   release 신호(메인 세션): 진행 중 단위를 todo로 되돌리고 묶여 있던 에이전트를 실행 중 목록에서 뺍니다(TDD 기록은 남김).
#   reset 신호(메인 세션): 끝나지 않은 코드 단위의 TDD 단계를 red로 되돌립니다(묶인 에이전트와 상태는 그대로).
#   테스트 실행 결과는 종료 코드와 함께 stdout을 TddUnit record_run에 넘깁니다(red에서 돌지 않은 실패를 알아봄).
#   plan 신호(메인 세션): 계획 단계로 돌아가 다시 검사와 승인을 받습니다. work는 남겨 이름이 같은 단위는 상태를 이어 가고,
#   다시 구현 단계에 들어올 때(enter) 계획에서 사라진 단위의 work를 지웁니다.
#   완료: `: dev-flow done <단위>`로 단위를 끝내고(코드 단위는 TddUnit can_finish를 통과해야 함), 모두 끝나면 메인 세션이
#   `: dev-flow complete`로 요구사항을 마칩니다. 단위를 끝내지 않은 서브에이전트의 SubagentStop은 한 번 막습니다.
#   배정만 되고 설정 assign_ttl(초)이 지나도록 에이전트가 묶이지 않은 단위는 todo로 봅니다(다시 배정할 수 있음).
#   그래도 그 배정(assigned_at)이 남아 있으면 늦게 알린 서브에이전트를 묶어 줍니다. 다시 배정하면 assigned_at이 새로 바뀝니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::DevFlow::Phase';
use Harness::DevFlow::Protocol qw(:all);
use Harness::DevFlow::MainPolicy;
use Harness::DevFlow::TddUnit;

use constant STATUS_LABEL => { todo => '대기', active => '진행 중', done => '완료' };

sub name    { 'implement' }
my %SIGNAL = (unit => 'signal_unit', done => 'signal_done', complete => 'signal_complete',
              release => 'signal_release', reset => 'signal_reset', plan => 'signal_plan');
sub signals { sort keys %SIGNAL }

my %PATH_TOOL = map { $_ => 1 } qw(Write Edit MultiEdit NotebookEdit);
# 테스트 실행 명령 앞의 `cd <폴더> && `의 폴더. 폴더 이름에 명령을 끼울 수 있는 글자는 받지 않습니다.
my $CD_DIR = qr{"[^"\$`]*"|'[^']*'|[^\s;&|`\$()<>"']+};
# 지워도 되는 리다이렉션입니다: 2>&1, 1>&2, >/dev/null, 2>/dev/null, &>/dev/null 류.
# 낱말 앞(공백 뒤나 맨 앞)에서 시작하고 낱말 끝에서 끝나야 합니다. `t/a.t2>&1`의 2는 파일 이름의 일부라 지우지 않습니다.
my $SAFE_REDIR = qr{(?:^|(?<=\s))(?:&>>?\s*/dev/null|\d*>&\d+|\d*>>?\s*/dev/null)(?=[\s;&|]|$)};
# 준비 명령(설치, 폴더 만들기)과 검사 명령(문법 검사, 타입 검사, 린트, 테스트)입니다. etc/dev-flow.conf의 기본값과 같습니다.
use constant SUBAGENT_BASH_ALLOW => 'mkdir|npm install|npm ci|pnpm install|pnpm add|yarn add|yarn install|pip install|pip3 install'
    . '|python -m pip install|python3 -m pip install|.venv/bin/pip install|python -m venv|python3 -m venv|uv venv|uv add|uv sync|cargo add|go mod|go get|bundle install|composer install'
    . '|perl -c|node --check|npx tsc|tsc|cargo check|cargo clippy|go vet|go build|npx eslint|eslint|ruff|mypy'
    . '|pytest|python -m pytest|python3 -m pytest|npm test|npm run test|npm run lint|prove|ego-browser skill';
# heredoc으로 본문을 넘겨 실행해도 되는 명령의 앞부분입니다(ego lite 브라우저). etc/dev-flow.conf의 기본값과 같습니다.
use constant SUBAGENT_HEREDOC_ALLOW => 'ego-browser nodejs';

sub init {
    my ($self) = @_;
    $self->{policy} = Harness::DevFlow::MainPolicy->new(config => $self->config, bash => $self->{bash});
    my $ttl = $self->config->get('assign_ttl', 120);
    $self->{assign_ttl} = (defined $ttl && $ttl =~ /^\d+$/) ? 0 + $ttl : 120;
    $self->{sub_allow} = _prefixes($self->config->get('subagent_bash_allow', SUBAGENT_BASH_ALLOW));
    $self->{here_allow} = _prefixes($self->config->get('subagent_heredoc_allow', SUBAGENT_HEREDOC_ALLOW));
}

# "|"로 나눈 앞부분 목록입니다. 앞뒤 공백을 지우고 빈 항목은 뺍니다.
sub _prefixes { [ grep { length } map { s/^\s+|\s+$//gr } split /\|/, ($_[0] // '') ] }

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

# 계획의 기준 폴더(계획 파일과 테스트 명령의 기준). 없으면 빈 문자열입니다.
sub base {
    my ($self, $state) = @_;
    my $b = $self->plan($state)->{base} // '';
    $b =~ s{^(?:\./+)+}{};
    $b =~ s{/+$}{};
    return $b;
}

# 경로 판정의 기준인 저장소 루트(정규화한 절대 경로): plan.root, 없으면(예: 오래된 상태) 계획 단계의 root_for,
# flow도 없으면 cwd입니다. 절대 경로로 정할 수 없으면 undef입니다.
sub root {
    my ($self, $ctx, $state, $flow) = @_;
    my $r = $self->plan($state)->{root};
    unless (defined $r && length $r) {
        my $f = $self->flow($flow);
        $r = $f ? $f->phase('plan')->root_for($ctx, $state) : $ctx->cwd;
    }
    return (defined $r && $r =~ m{^/}) ? _abs(undef, $r) : undef;
}

# 테스트를 실행할 폴더의 절대 경로: <루트>/<기준 폴더>, 기준 폴더가 없으면 루트입니다.
sub test_dir {
    my ($self, $state, $root) = @_;
    return undef unless defined $root;
    my $base = $self->base($state);
    return _abs($root, length $base ? $base : '.');
}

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
7. 계획을 고치려면 계획서를 고친 뒤 `: dev-flow plan <경로>`를 실행합니다. 계획 단계로 돌아가 다시 검사와 승인을 받고, 이름이 같은 단위는 상태를 이어 갑니다.
8. 서브에이전트가 멈췄거나 응답이 없어 단위가 묶여 있으면 `: dev-flow release <단위>`로 대기로 되돌린 뒤 다시 맡깁니다.
9. 돌지 않은 테스트(문법 오류, 수집 실패)로 red를 넘긴 코드 단위는 `: dev-flow reset <단위>`로 red로 되돌립니다(묶인 에이전트는 그대로).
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
    my ($ok, $why) = $self->policy->check_at($ctx, $self->root($ctx, $state, $flow) // $ctx->cwd, $self->test_commands($state));
    return undef if $ok;
    return $self->result->block("[dev-flow] $why 구현 단계에서 메인 세션은 코드를 직접 고치지 않습니다. "
        . "이 일은 작업 단위를 맡은 서브에이전트에게 맡깁니다.");
}

# ---- 에이전트 배정 ----
# 자리(상한)는 DevFlow의 check_room이 이 메서드보다 먼저 봅니다. 단위를 검사한 뒤에만 단위 상태를 바꿉니다.
sub before_agent {
    my ($self, $ctx, $state, $flow) = @_;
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
    return $r->add_context($self->unit_brief($state, $unit, $ctx));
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
        unless $status eq 'active' || $self->late_assignment($state, $id);
    my $owner = $self->work($state)->{$id}{agent};
    return (undef, "`$id`은 다른 에이전트가 이미 맡고 있습니다.") if defined $owner && $owner ne $agent;
    return ($unit);
}

# 배정 시간(assign_ttl)이 지났지만 아직 아무에게도 묶이지 않은 배정입니다. 늦게 알린 서브에이전트는 묶어 줍니다.
# 한 번도 배정되지 않았거나 되돌린 단위(assigned_at 없음)는 아닙니다.
sub late_assignment {
    my ($self, $state, $id) = @_;
    my $u = $self->work($state)->{$id};
    return ref $u eq 'HASH' && ($u->{status} // '') eq 'active' && $self->assignment_expired($u);
}

# 테스트 실행 명령: `[cd <폴더> && ]<단위 테스트 명령>; echo "dev-flow-exit=$?"`
# $ctx로 루트를 알면 cwd와 상관없이 늘 <루트>/<기준 폴더>(기준 폴더가 없으면 루트)의 절대 경로로 cd 합니다.
# 상대 경로로 쓰면 서브에이전트가 다른 폴더로 옮긴 뒤 cd가 실패하기 때문입니다.
# 루트를 모르면(ctx 없음) 기준 폴더 상대 경로를 쓰고, 기준 폴더도 없으면 cd를 붙이지 않습니다.
sub run_command {
    my ($self, $state, $unit, $ctx) = @_;
    return $self->cd_prefix($state, $ctx) . "$unit->{test}; echo \"dev-flow-exit=\$?\"";
}

sub cd_prefix {
    my ($self, $state, $ctx) = @_;
    my $root = $ctx ? $self->root($ctx, $state) : undef;
    my $dir  = $self->test_dir($state, $root);
    return 'cd ' . ($dir =~ m{^[\w./+@%,:=-]+$} ? $dir : $dir =~ /'/ ? qq{"$dir"} : "'$dir'") . ' && ' if defined $dir;
    my $base = $self->base($state);
    return length $base ? "cd $base && " : '';
}

# 이 단위가 쓸 수 있는 프로젝트 명령(plan.commands 중 units에 이 단위가 든 항목의 cmd, 계획 순서)입니다.
# commands가 없거나 꼴이 틀린 항목(오래된 상태)은 건너뜁니다. 연속 공백은 하나로 줄입니다.
sub unit_commands {
    my ($self, $state, $unit) = @_;
    my $cmds = $self->plan($state)->{commands};
    return () unless ref $cmds eq 'ARRAY';
    my $id = $unit->{id} // '';
    my %seen;
    return grep { length && !$seen{$_}++ }
        map  { join ' ', split ' ', $_->{cmd} }
        grep { ref $_ eq 'HASH' && defined $_->{cmd} && !ref $_->{cmd} && ref $_->{units} eq 'ARRAY'
               && grep { defined && $_ eq $id } @{ $_->{units} } } @$cmds;
}

# 실행할 수 있는 것 목록에 붙이는 문구: ", 이 단위의 프로젝트 명령(a, b)". 없으면 빈 문자열입니다.
sub unit_commands_text {
    my ($self, $state, $unit) = @_;
    my @c = $self->unit_commands($state, $unit);
    return @c ? ', 이 단위의 프로젝트 명령(' . join(', ', @c) . ')' : '';
}

# 지워도 되는 리다이렉션(2>&1, >/dev/null 류)을 지웁니다.
sub _strip_redir { my ($s) = @_; $s =~ s/\s*$SAFE_REDIR//g; $s }

# 이 단위의 테스트 실행 명령인지 봅니다. 비교 전에 지워도 되는 리다이렉션을 지웁니다.
# cd 대상(상대 경로는 cwd로 풂)은 <루트>/<기준 폴더>(기준 폴더가 없으면 루트)와 같아야 하고,
# 기준 폴더가 있으면 cd가 있거나, cwd가 <루트>/<기준 폴더>와 같아야 합니다(테스트 명령은 기준 폴더에서 실행합니다).
# Claude Code는 `cd <지금 cwd> && …`의 cd 부분을 떼고 훅에 넘기므로 cd 없는 꼴도 받아야 합니다.
sub is_test_run {
    my ($self, $state, $root, $cwd, $unit, $cmd) = @_;
    my $test = $unit->{test};
    return 0 unless defined $test && length $test && defined $cmd;
    $test = _strip_redir($test);
    $test =~ s/^\s+|\s+$//g;
    return 0 unless _strip_redir($cmd) =~ /^\s*(?:cd\s+($CD_DIR)\s*&&\s*)?\Q$test\E\s*;\s*echo\s+"?dev-flow-exit=\$\?"?\s*$/;
    my $dir = $1;
    unless (defined $dir) {
        return 1 unless length $self->base($state);
        my $want = $self->test_dir($state, $root);
        my $here = _abs(undef, $cwd // '');
        return (defined $want && defined $here && $want eq $here) ? 1 : 0;
    }
    $dir =~ s/^(['"])(.*)\1$/$2/;
    my $want = $self->test_dir($state, $root);
    my $got  = _abs($cwd, $dir);
    return (defined $want && defined $got && $want eq $got) ? 1 : 0;
}

sub unit_brief {
    my ($self, $state, $unit, $ctx) = @_;
    my $id = $unit->{id};
    my $text = "[dev-flow] 작업 단위 $id($unit->{kind})을 맡았습니다.\n"
        . '고칠 수 있는 파일: ' . $self->files_text($unit) . "\n"
        . "목록에 없는 파일이 필요하면 고치지 말고 메인 세션에 계획 수정을 요청합니다.\n";
    my $base = $self->base($state);
    $text .= "파일 목록과 테스트 명령은 기준 폴더(`$base`) 기준입니다.\n" if length $base;
    $text .= "Bash는 읽기 전용 명령, " . ($self->is_code($unit) ? '이 단위의 테스트 실행 명령, ' : '')
        . '준비와 검사 명령(' . join(', ', @{ $self->{sub_allow} }) . ')' . $self->unit_commands_text($state, $unit)
        . "만 실행할 수 있습니다. 파일은 Write/Edit로 고칩니다.\n";
    if ($self->is_code($unit)) {
        my $run = $self->run_command($state, $unit, $ctx);
        $text .= <<"EOF";
TDD 순서를 지킵니다. 훅이 단계마다 고칠 수 있는 파일을 정합니다.
1. red: 테스트 파일만 고치고, 테스트를 실행해 실패를 확인합니다.
2. green: 구현 파일만 고쳐 테스트를 통과시킵니다. 테스트 파일은 잠깁니다.
3. refactor: 정리한 뒤 테스트를 다시 실행해 통과시킵니다.
테스트는 정확히 이 명령으로 실행합니다. 훅이 출력의 마지막 줄에서 종료 코드를 읽어 단계를 옮깁니다.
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
    return $self->check_subagent_edit($ctx, $state, $unit, $flow) if $PATH_TOOL{$tool};
    return $self->check_subagent_bash($ctx, $state, $unit, $flow) if $tool eq 'Bash';
    return undef;
}

sub check_subagent_edit {
    my ($self, $ctx, $state, $unit, $flow) = @_;
    my $path = $ctx->tool_file_path;
    my $file = $self->plan_file($state, $self->root($ctx, $state, $flow), $ctx->cwd, $path, $unit);
    return $self->result->block('[dev-flow] `' . ($path // '(경로 없음)') . "`은 $unit->{id}의 파일 목록("
        . $self->files_text($unit) . ')에 없습니다. 계획에 없는 파일입니다. 메인 세션에 계획 수정을 요청합니다.')
        unless defined $file;
    return undef unless $self->is_code($unit);
    my $tdd = $self->tdd($state, $unit->{id});
    my ($ok, $why) = $tdd->can_edit($file);    # 테스트 파일 판정은 계획에 적힌 경로로 합니다.
    return $self->result->block("[dev-flow] $unit->{id}: $why") unless $ok;
    $tdd->edited($file);    # red에서 테스트 파일을 고쳤는지 TddUnit이 기록합니다.
    $self->save_work($state);
    return undef;
}

sub check_subagent_bash {
    my ($self, $ctx, $state, $unit, $flow) = @_;
    my $cmd = $ctx->bash_command;
    return undef if $self->is_test_run($state, $self->root($ctx, $state, $flow), $ctx->cwd, $unit, $cmd);
    return undef if $self->subagent_bash_ok($cmd, [ $self->unit_commands($state, $unit) ]);
    my $code = $self->is_code($unit);
    my $red  = $code && $self->tdd($state, $unit->{id})->stage eq 'red';
    # 문서와 설정 단위의 확인 방법(예: 읽어서 확인)은 명령이 아니므로 테스트 실행 명령 예를 보여 주지 않습니다.
    my $run = $code ? '이 단위의 테스트 실행 명령(`' . ($unit->{test} ? $self->run_command($state, $unit, $ctx) : '없음') . '`), ' : '';
    return $self->result->block("[dev-flow] $unit->{id}: `$cmd`은 서브에이전트가 실행할 수 없는 명령입니다. "
        . "실행할 수 있는 것: 읽기 전용 명령, ${run}준비와 검사 명령(" . join(', ', @{ $self->{sub_allow} }) . ')'
        . $self->unit_commands_text($state, $unit) . '. '
        . '파일은 Write/Edit로 고칩니다. 꼭 필요한 명령이면 메인 세션에 요청합니다.'
        . ($red ? ' red 단계에서는 테스트를 쓰고 실행하는 일만 합니다.' : ''));
}

# 서브에이전트가 실행해도 되는 명령인지 봅니다: 읽기 전용이거나, 모든 조각(&&, ||, ;, |, & 로 나눔)이
# 읽기 전용이거나 subagent_bash_allow의 앞부분과 낱말 단위로 맞아야 합니다. 리다이렉션과 명령 치환은 막습니다.
# $extra(선택, 배열 참조)는 같은 규칙으로 더 허용할 앞부분입니다(맡은 단위의 프로젝트 명령).
sub subagent_bash_ok {
    my ($self, $cmd, $extra) = @_;
    my @allow = (@{ $self->{sub_allow} }, ref $extra eq 'ARRAY' ? grep { defined && length } @$extra : ());
    return 0 unless defined $cmd && $cmd =~ /\S/;
    return 1 if $self->subagent_heredoc_ok($cmd);
    return 1 if $self->{bash}->is_read_only($cmd);
    return 0 if $cmd =~ /\$\(|`|[<>]\(/;
    my $plain = _strip_redir($cmd);
    return 0 if $plain =~ /[<>]/;
    for my $seg (split /&&|\|\||[;|&\n]/, $plain) {
        (my $s = $seg) =~ s/^\s+|\s+$//g;
        next unless length $s;
        next if $self->{bash}->is_read_only($s);
        $s = _ego_cli_normalize($s);
        return 0 unless grep { $s eq $_ || index($s, "$_ ") == 0 } @allow;
    }
    return 1;
}

# 명령 전체가 subagent_heredoc_allow 앞부분 하나를 heredoc으로 실행하는 것인지 봅니다.
# 첫 줄: <앞부분> <<'TAG' (<<"TAG", <<-'TAG', <<-"TAG"도 됨), 그 뒤에는 공백만 옵니다.
# TAG는 따옴표를 쳐야 합니다. 따옴표 없는 TAG는 셸이 본문을 풀어서, 줄 끝 \ 로 다음 줄을 이어 붙여
# 끝 TAG를 만들고 heredoc을 일찍 끝낼 수 있습니다(명령 치환도 실행합니다). 따옴표 친 TAG의 본문은 보지 않습니다.
# 경로는 ego-browser에만 붙일 수 있습니다(_ego_cli_word가 허용하는 꼴). 다른 명령 이름 앞의 경로는 막습니다.
# 마지막 줄(끝의 빈 줄 제외): TAG만 있어야 합니다(<<-는 앞의 탭 허용). 셸은 TAG만 있는 첫 줄에서 heredoc을 끝내고
# 나머지 줄을 명령으로 실행하므로, 본문에 끝 줄과 같은 줄이 있으면 막습니다.
sub subagent_heredoc_ok {
    my ($self, $cmd) = @_;
    my @lines = split /\n/, $cmd, -1;
    pop @lines while @lines && $lines[-1] !~ /\S/;
    return 0 unless @lines >= 2;
    my ($words, $dash, undef, $tag) = shift(@lines) =~ m{^\s*(\S.*?)[ \t]+<<(-?)(['"])([A-Za-z_]\w*)\3[ \t]*$}
        or return 0;
    $words = _ego_cli_normalize(join ' ', split /[ \t]+/, $words);
    return 0 unless grep { $words eq join(' ', split /\s+/) } @{ $self->{here_allow} };
    my $end = $dash ? qr/^\t*\Q$tag\E$/ : qr/^\Q$tag\E$/;
    return 0 unless pop(@lines) =~ $end;
    return 0 if grep { $_ =~ $end } @lines;
    return 1;
}

# ego-browser를 가리키는 명령 이름인지 봅니다: ego-browser, ~/.local/bin/ego-browser, $HOME/…, ${HOME}/…,
# 그리고 HOME(절대 경로일 때만)으로 푼 <HOME>/.local/bin/ego-browser만 허용합니다.
sub _ego_cli_word {
    my ($w) = @_;
    return 1 if $w =~ m{^(?:(?:~|\$HOME|\$\{HOME\})/\.local/bin/)?ego-browser$};
    my $home = $ENV{HOME};
    return 0 unless defined $home && $home =~ m{^/};
    $home =~ s{/+$}{};
    return $w eq "$home/.local/bin/ego-browser" ? 1 : 0;
}

# 첫 낱말이 ego-browser를 가리키면 ego-browser로 바꿔 허용 목록과 비교할 수 있게 합니다. 아니면 그대로 둡니다.
sub _ego_cli_normalize {
    my ($s) = @_;
    my ($first, $rest) = $s =~ /^(\S+)(.*)\z/s or return $s;
    return _ego_cli_word($first) ? "ego-browser$rest" : $s;
}

# 고치려는 경로가 단위의 어느 파일인지 찾습니다. 정규화한 절대 경로가 <루트>/<paths 항목>과 정확히 같아야 합니다.
# paths(PlanFile이 기준 폴더와 합쳐 정규화한 루트 기준 경로, files와 같은 순서)가 없는 오래된 계획은
# <루트>/<기준 폴더>/<계획 파일>과 비교합니다. 상대 경로는 cwd로 풉니다. 루트 바깥은 막습니다.
# 돌려주는 값: 계획에 적은 파일(files 항목) 또는 undef
sub plan_file {
    my ($self, $state, $root, $cwd, $path, $unit) = @_;
    $root = _abs(undef, $root // '') // return undef;
    my $p = _abs($cwd, $path) // return undef;
    return undef unless index($p, $root eq '/' ? '/' : "$root/") == 0 && $p ne $root;    # 루트 바깥
    my @files = @{ $unit->{files} // [] };
    my $paths = $unit->{paths};
    my @rel = (ref $paths eq 'ARRAY' && @$paths == @files) ? @$paths
            : do { my $base = $self->base($state); map { length $base ? "$base/$_" : $_ } @files };
    for my $i (0 .. $#files) {
        my $want = _abs($root, $rel[$i]);
        return $files[$i] if defined $want && $p eq $want;
    }
    return undef;
}

# cwd 기준으로 푼 정규화한 절대 경로입니다(절대 경로는 cwd 없이도 풂). "./", 겹친 "/", 끝의 "/"를 정리합니다.
# ".."이 들어 있거나 cwd를 몰라 풀 수 없으면 undef입니다.
sub _abs {
    my ($cwd, $p) = @_;
    return undef unless defined $p && length $p;
    $p =~ s/^\s+|\s+$//g;
    if ($p !~ m{^/}) {
        return undef unless defined $cwd && $cwd =~ m{^/};
        $p = "$cwd/$p";
    }
    return undef if grep { $_ eq '..' } split m{/+}, $p;
    $p =~ s{/+}{/}g;
    1 while $p =~ s{/\.(?=/|$)}{};
    $p =~ s{(?<=.)/$}{};
    return length $p ? $p : '/';
}

# ---- 서브에이전트: 테스트 실행 뒤 ----
sub after_bash {
    my ($self, $ctx, $state, $flow) = @_;
    return undef unless $ctx->is_subagent;
    my $unit = $self->agent_unit($state, $ctx->agent_id) or return undef;
    return undef unless $self->is_code($unit)
        && $self->is_test_run($state, $self->root($ctx, $state, $flow), $ctx->cwd, $unit, $ctx->bash_command);
    my $r = $self->result;
    my $code = $self->exit_code($ctx);
    return $r->add_context('[dev-flow] 테스트 결과에서 `dev-flow-exit=숫자`를 찾지 못해 기록하지 않았습니다. '
        . '출력(stdout)의 마지막 줄이 이 줄이어야 합니다. 테스트는 `' . $self->run_command($state, $unit, $ctx) . '`로 다시 실행합니다.')
        unless defined $code;
    my $tdd = $self->tdd($state, $unit->{id});
    my $msg = $tdd->record_run($code, $self->stdout_of($ctx));
    $self->save_work($state);
    return $r->add_context("[dev-flow] $unit->{id} 테스트 결과(종료 코드 $code): $msg 지금 단계: " . $tdd->stage);
}

# 종료 코드: tool_response의 stdout(stderr 제외)에서 비어 있지 않은 마지막 줄이 정확히 `dev-flow-exit=숫자`일 때만 읽습니다.
sub exit_code {
    my ($self, $ctx) = @_;
    my $out = $self->stdout_of($ctx);
    return undef unless defined $out;
    my ($last) = grep { /\S/ } reverse split /\n/, $out;
    return (defined $last && $last =~ /^\s*dev-flow-exit=(\d+)\s*$/) ? $1 : undef;
}

# tool_response의 stdout 문자열(stderr 제외)입니다. 문자열이 아니면 undef입니다.
sub stdout_of {
    my ($self, $ctx) = @_;
    my $resp = $ctx->get('tool_response');
    my $out = ref $resp eq 'HASH' ? $resp->{stdout} : $resp;
    return (defined $out && !ref $out) ? $out : undef;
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

# ---- 진행 중 단위 되돌리기 (release 신호, 메인 세션) ----
sub signal_release {
    my ($self, $ctx, $state, $flow, $id) = @_;
    my $r = $self->result;
    return $r->add_context('[dev-flow] `: dev-flow release`는 메인 세션만 보냅니다. 서브에이전트는 끝내지 못한 이유를 보고합니다.')
        if $ctx->is_subagent;
    return $r->add_context('[dev-flow] 단위 이름이 없습니다. `: dev-flow release <단위>`로 보냅니다.') unless defined $id && length $id;
    my $unit = $self->unit($state, $id) or return $r->add_context('[dev-flow] ' . $self->not_in_plan($state, $id));
    my $u = $self->work($state)->{$id};
    my $raw = ref $u eq 'HASH' ? ($u->{status} // 'todo') : 'todo';
    return $r->add_context("[dev-flow] `$id`은 이미 끝났습니다. 끝난 단위는 되돌리지 않습니다.") if $raw eq 'done';
    return $r->add_context("[dev-flow] `$id`은 진행 중인 단위가 아닙니다. 맡겼거나 서브에이전트가 맡은 단위만 되돌립니다.")
        unless $raw eq 'active';
    my $agent = $u->{agent};
    $self->set_unit($state, $id, status => 'todo', agent => undef, assigned_at => undef);    # tdd 기록은 남깁니다.
    if (defined $agent && (my $f = $self->flow($flow))) {
        $f->slots($state)->stopped($agent);
        $f->save_slots($state);
    }
    return $r->add_context("[dev-flow] 작업 단위 ${id}을 대기로 되돌렸습니다."
        . (defined $agent ? " 묶여 있던 서브에이전트($agent)는 실행 중 목록에서 뺐습니다." : '')
        . ($self->is_code($unit) ? ' TDD 기록(지금 단계 ' . $self->tdd($state, $id)->stage . ')은 남아 다음 에이전트가 이어 받습니다.' : '')
        . "\n" . $self->ready_text($state));
}

# ---- 코드 단위의 TDD 단계를 red로 되돌리기 (reset 신호, 메인 세션) ----
# 사용자 승인 없이 처리합니다(규칙이 더 엄격해지는 쪽). 묶인 에이전트와 상태(active/todo)는 그대로 둡니다.
sub signal_reset {
    my ($self, $ctx, $state, $flow, $id) = @_;
    my $r = $self->result;
    return $r->add_context('[dev-flow] `: dev-flow reset`은 메인 세션만 보냅니다. 서브에이전트는 테스트가 돌지 않은 사정을 보고합니다.')
        if $ctx->is_subagent;
    return $r->add_context('[dev-flow] 단위 이름이 없습니다. `: dev-flow reset <단위>`로 보냅니다.') unless defined $id && length $id;
    my $unit = $self->unit($state, $id) or return $r->add_context('[dev-flow] ' . $self->not_in_plan($state, $id));
    return $r->add_context("[dev-flow] `$id`은 코드 단위가 아닙니다. TDD 단계가 없는 단위라 되돌리지 않습니다.")
        unless $self->is_code($unit);
    my $done = "[dev-flow] `$id`은 이미 끝났습니다. 끝난 단위는 되돌리지 않습니다.";
    return $r->add_context($done) if $self->unit_status($state, $id) eq 'done';
    my $tdd = $self->tdd($state, $id);
    return $r->add_context($done) unless $tdd->reset;
    $self->save_work($state);
    return $r->add_context("[dev-flow] 작업 단위 ${id}의 TDD 단계를 red로 되돌렸습니다. "
        . '테스트 파일 잠금이 풀리고 구현 파일은 다시 잠깁니다. '
        . '구현이 이미 테스트를 통과시키면 새 실패 테스트를 더해야 red를 확인할 수 있습니다.');
}

# ---- 계획 수정 (plan 신호, 메인 세션) ----
# 계획 단계로 돌아가 Plan 단계의 plan 신호 처리(검사, 승인 안내)를 그대로 거칩니다. work는 남겨 둡니다.
sub signal_plan {
    my ($self, $ctx, $state, $flow, $arg) = @_;
    return $self->result->add_context('[dev-flow] 계획 수정(`: dev-flow plan`)은 메인 세션만 보냅니다. '
        . '계획에 없는 파일이 필요하면 메인 세션에 계획 수정을 요청합니다.') if $ctx->is_subagent;
    $flow = $self->flow($flow);
    $flow->go($state, 'plan');
    my $r = $self->result->add_context('[dev-flow] 계획을 다시 검사합니다. 구현 계획 단계로 돌아갑니다. '
        . '진행 기록은 남겨 두고, 다시 승인받으면 이름이 같은 단위는 상태를 이어 갑니다. 그동안 서브에이전트의 쓰기는 계획 단계 규칙으로 막힙니다.');
    my $checked = $flow->phase('plan')->signal($ctx, $state, $flow, 'plan', $arg);
    $r->merge($checked) if ref $checked;
    return $r;
}

# 구현 단계에 들어올 때(계획 승인 뒤) 계획에서 사라진 단위의 진행 기록을 지웁니다.
sub enter {
    my ($self, $ctx, $state, $flow) = @_;
    my $w = $state->get('work');
    return unless ref $w eq 'HASH';
    my %keep = map { ($_->{id} => 1) } $self->units($state);
    my @gone = grep { !$keep{$_} } keys %$w;
    return unless @gone;
    delete @{$w}{@gone};
    $state->set(work => $w);
}

# ---- 서브에이전트 시작과 끝 ----
sub on_subagent_start {
    my ($self, $ctx, $state, $flow) = @_;
    my $run = $self->cd_prefix($state, $ctx) . '<단위 테스트 명령>; echo "dev-flow-exit=$?"';
    return $self->result->add_context(<<"EOF");
[dev-flow] 지금은 구현 단계입니다. 작업 단위를 맡았으면 가장 먼저 Bash로 `: dev-flow unit <단위>`를 실행합니다. 훅이 고칠 수 있는 파일과 지금 단계를 알려 줍니다.
코드 단위는 TDD 순서를 지킵니다: red(테스트 파일만 고치고 실행해 실패 확인) → green(구현 파일만 고쳐 통과) → refactor(정리 뒤 다시 통과).
테스트는 `$run` 형식으로 실행합니다. 파일은 Write/Edit로 고치고, 그 밖의 바꾸는 명령은 거의 막힙니다.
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
