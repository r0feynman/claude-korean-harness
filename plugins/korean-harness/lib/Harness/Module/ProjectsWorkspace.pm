package Harness::Module::ProjectsWorkspace;
# 작업 폴더의 파일 작업을 Projects/<kebab-case-name>/ 안으로 모으는 모듈입니다.
# 기존 projects-workspace 플러그인의 두 훅을 옮겼습니다.
#   UserPromptSubmit: 프로젝트 규칙과 현재 프로젝트 목록을 넣습니다 (기존 project-context.sh).
#   PreToolUse: Write/Edit/MultiEdit/NotebookEdit/Bash가 Projects/<이름>/ 바깥에 쓰려 하면 막습니다 (기존 project-guard.pl).
# 작업 폴더에 .claude/projects-workspace 표시 파일이 있을 때만 동작합니다.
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
    my $root = $self->prompt_root;
    return undef unless -e "$root/" . MARKER;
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
    my $root = $ENV{CLAUDE_PROJECT_DIR} || $ctx->cwd || '';
    return undef unless length $root;
    $root = abs_path($root) // $root;
    return undef unless -e "$root/" . MARKER;    # 켜진 작업 폴더에서만 동작

    my $policy = Harness::ProjectsWorkspace::PathPolicy->new(root => $root);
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
