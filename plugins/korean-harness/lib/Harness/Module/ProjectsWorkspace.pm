package Harness::Module::ProjectsWorkspace;
# 작업 폴더의 파일 작업을 Projects/<kebab-case-name>/ 안으로 모으는 모듈입니다.
# 기존 projects-workspace 플러그인의 두 훅을 옮겼습니다.
#   UserPromptSubmit: 프로젝트 규칙과 현재 프로젝트 목록을 넣습니다 (기존 project-context.sh).
#   PreToolUse: Write/Edit/MultiEdit/NotebookEdit/Bash가 Projects/<이름>/ 바깥에 쓰려 하면 막습니다 (기존 project-guard.pl).
# 아래 두 경우 중 하나일 때만 동작합니다.
#   1. 작업 폴더에 .claude/projects-workspace 표시 파일이 있으면, 그 작업 폴더를 워크스페이스로 씁니다 (기존과 같음).
#   2. 플러그인 설정 workspace_root(환경 변수 CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT)에 고른 폴더가 있고,
#      작업 폴더가 그 폴더이거나 그 하위 폴더이면, 고른 폴더를 워크스페이스로 씁니다.
#      그래서 Projects/<이름>/에서 바로 연 세션도 같은 규칙을 따릅니다.
# 작업 폴더는 CLAUDE_PROJECT_DIR이고, 없으면 UserPromptSubmit은 현재 폴더, PreToolUse는 입력의 cwd입니다 (기존과 같음).
# 경로 판정은 PathPolicy, Bash 명령 해석은 BashGuard, 목록 만들기는 ProjectList가 맡습니다.
use strict;
use warnings;
use utf8;
use parent 'Harness::Module';
use Cwd qw(abs_path getcwd);
use Encode ();
use Harness::ProjectsWorkspace::PathPolicy;
use Harness::ProjectsWorkspace::BashGuard;
use Harness::ProjectsWorkspace::ProjectList;

use constant MARKER => '.claude/projects-workspace';
use constant ALLOWED_NOTE => '.claude/, CLAUDE.md, CLAUDE.local.md, .mcp.json, .gitignore';

sub events { qw(UserPromptSubmit PreToolUse) }

# ---- UserPromptSubmit: 규칙과 프로젝트 목록 ----
sub on_user_prompt_submit {
    my ($self, $ctx) = @_;
    my $root = $self->workspace_for($self->prompt_root);
    if (!defined $root) {
        my $warn = $self->broken_config_text // return undef;
        return $self->result->add_context($warn);
    }
    my $proj = "$root/Projects";
    my $list = Harness::ProjectsWorkspace::ProjectList->new(dir => $proj)->render;
    return $self->result->add_context($self->rules_text(Encode::decode('UTF-8', $proj), $list));
}

# 셸의 ${CLAUDE_PROJECT_DIR:-$PWD}와 같습니다.
# 셸은 물려받은 PWD가 절대 경로이고 실제 현재 폴더와 같은 곳을 가리킬 때만 그 값을 쓰고, 아니면 실제 경로를 씁니다.
sub prompt_root {
    my ($self) = @_;
    my $env = $ENV{CLAUDE_PROJECT_DIR};
    return $env if defined $env && length $env;
    my $pwd = $ENV{PWD};
    if (defined $pwd && $pwd =~ m{^/}) {
        my @a = stat $pwd;
        my @b = stat '.';
        return $pwd if @a && @b && $a[0] == $b[0] && $a[1] == $b[1];
    }
    return getcwd() // '';
}

# 작업 폴더 $base에 적용할 워크스페이스 폴더를 돌려줍니다. 규칙이 꺼져 있으면 undef입니다.
# 표시 파일이 있으면 $base를 그대로 돌려줘서 기존 동작과 출력이 바뀌지 않게 합니다.
sub workspace_for {
    my ($self, $base) = @_;
    return undef unless defined $base && length $base;
    return $base if -e "$base/" . MARKER;
    my $ws = $self->configured_workspace // return undef;
    my $abs = abs_path($base) // return undef;
    return ($abs eq $ws || index($abs, "$ws/") == 0) ? $ws : undef;
}

# 플러그인 설정에서 고른 워크스페이스 폴더입니다. ~를 펼치고 심볼릭 링크를 풉니다.
# 값이 비었거나 폴더가 없으면 undef라서 규칙이 꺼집니다.
sub configured_workspace {
    my ($self) = @_;
    my $v = $self->configured_raw // return undef;
    return undef unless $v =~ m{^/} && -d $v;
    my $abs = abs_path($v) // return undef;
    return $abs eq '/' ? undef : $abs;    # 최상위 폴더 전체를 막는 설정은 받지 않습니다.
}

# 설정값을 적힌 그대로 정리한 값입니다. 앞뒤 공백과 끝의 /를 떼고 ~를 펼칩니다. 값이 없으면 undef입니다.
sub configured_raw {
    my ($self) = @_;
    my $v = $ENV{CLAUDE_PLUGIN_OPTION_WORKSPACE_ROOT};
    return undef unless defined $v;
    $v =~ s/^\s+|\s+$//g;
    return undef unless length $v;
    $v =~ s/^~(?=\/|$)/$ENV{HOME}/ if defined $ENV{HOME};
    $v =~ s{(?<=.)/+$}{};
    return $v;
}

# 링크를 거쳐 워크스페이스를 가리키는 다른 표기들입니다.
# 설정값을 적힌 그대로 쓴 표기와, 세션 폴더나 cwd를 링크 경로로 적은 표기에서 워크스페이스 부분을 찾습니다.
sub root_aliases {
    my ($self, $root, @raws) = @_;
    my %seen;
    my @out = grep { defined && !$seen{$_}++ } $self->configured_raw;
    for my $raw (@raws) {
        next unless defined $raw && $raw =~ m{^/};
        (my $r = $raw) =~ s{(?<=.)/+$}{};
        my $abs = abs_path($r) // next;
        next unless $abs eq $root || index($abs, "$root/") == 0;
        my $suffix = substr($abs, length $root);
        next unless length($r) >= length($suffix) && substr($r, length($r) - length($suffix)) eq $suffix;
        my $alias = substr($r, 0, length($r) - length($suffix));
        push @out, $alias if length $alias && !$seen{$alias}++;
    }
    return @out;
}

# 설정값이 있는데 쓸 수 없을 때 넣는 경고입니다. 규칙이 조용히 꺼지지 않게 알립니다.
sub broken_config_text {
    my ($self) = @_;
    my $raw = $self->configured_raw // return undef;
    return undef if defined $self->configured_workspace;
    return "[projects-workspace] 플러그인 설정의 워크스페이스 폴더 '"
        . Encode::decode('UTF-8', $raw)
        . "'를 쓸 수 없어 프로젝트 폴더 규칙이 꺼져 있습니다. 절대 경로로 된, 실제로 있는 폴더여야 합니다. "
        . "사용자에게 이 사실을 알리고, /plugin configure korean-harness\@claude-korean-harness 로 고칠 수 있다고 안내한다.";
}

sub rules_text {
    my ($self, $proj, $list) = @_;
    my $allowed = ALLOWED_NOTE;
    return <<"EOF" . $list;
[projects-workspace — 이 규칙은 매 요청마다 하네스가 자동으로 넣음]
1. 먼저 이 요청이 "프로젝트가 필요한 작업"인지 판단한다.
   - 필요함: 코드, 앱, 스크립트, 사이트, 문서 묶음, 실험, 데이터 작업처럼 파일 산출물이 생기는 작업.
   - 불필요: 단순 질문, 설명, 검색, 하네스(.claude/) 설정 변경처럼 파일 산출물이 없는 작업.
2. 기존 프로젝트와 이어지는 요청이면 해당 Projects/<name>/ 에서 계속 작업한다.
3. 새 프로젝트면 ${proj}/<kebab-case-name>/ 을 만들고, 모든 파일 작업을 그 안에서만 한다.
   - 폴더명은 kebab-case 영문으로 짓는다 (예: todo-app, market-research).
   - 새로 만들 때 README.md 첫 줄에 한 줄 설명을 적는다 (프로젝트 목록에 표시됨).
   - 어떤 프로젝트 폴더를 만들었는지, 어디서 작업하는지 사용자에게 알린다.
4. Projects/<name>/ 바깥 쓰기는 PreToolUse 훅이 차단한다 (예외: ${allowed}).
현재 프로젝트 목록:
EOF
}

# ---- PreToolUse: Projects/<이름>/ 바깥 쓰기 차단 ----
sub on_pre_tool_use {
    my ($self, $ctx) = @_;
    my $raw = $ENV{CLAUDE_PROJECT_DIR} || $ctx->cwd || '';
    return undef unless length $raw;
    my $base = abs_path($raw) // $raw;
    my $root = $self->workspace_for($base) // return undef;    # 켜진 작업 폴더에서만 동작

    # 표시 파일로 켠 경우는 기존 동작 그대로 둡니다.
    # 설정으로 켠 경우는 세션 폴더와 워크스페이스가 다를 수 있고, 링크 표기도 함께 판정해야 합니다.
    my %opt = (root => $root);
    if (!-e "$base/" . MARKER) {
        $opt{project_dir} = $base;
        $opt{aliases} = [ $self->root_aliases($root, $raw, $ctx->cwd) ];
    }
    my $policy = Harness::ProjectsWorkspace::PathPolicy->new(%opt);
    my $tool = $ctx->tool_name;
    my $ti   = $ctx->tool_input;
    my $cwd  = $ctx->cwd || $root;

    if ($tool =~ /^(Write|Edit|MultiEdit)$/) {
        $policy->check_path($ti->{file_path}, $cwd, 'file', $tool);
    }
    elsif ($tool eq 'NotebookEdit') {
        $policy->check_path($ti->{notebook_path}, $cwd, 'file', $tool);
    }
    elsif ($tool eq 'Bash') {
        Harness::ProjectsWorkspace::BashGuard->new(policy => $policy)->check($ti->{command} // '', $cwd);
    }

    my @v = $policy->violations or return undef;
    return $self->result->block($self->block_text($policy->proj, @v));
}

sub block_text {
    my ($self, $proj, @violations) = @_;
    my $msg = "⛔ [projects-workspace] Projects/ 바깥에는 파일을 만들거나 수정할 수 없어 차단했습니다.\n";
    $msg .= "  - $_\n" for @violations;
    $msg .= "프로젝트가 필요한 작업이면 $proj/<kebab-case-name>/ 폴더를 만들고 그 안에서 작업하세요 "
          . "(Bash는 먼저 cd 하거나 절대경로 사용).\n"
          . "허용 예외: " . ALLOWED_NOTE;    # 마지막 줄바꿈은 Result가 붙입니다.
    return $msg;
}

1;
