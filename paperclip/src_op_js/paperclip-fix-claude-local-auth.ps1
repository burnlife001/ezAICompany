# paperclip-fix-claude-local-auth.ps1
#
# 一键修复 v2026.916.0 "agent 不能使用 claude code(本地 settings.json 认证)":
#   1. 检查 daemon 启动脚本含 ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1(acpx 隔离 user settings 的解药)
#   2. 确保公司存在(没有则建)—— 绕开强制绑定托管连接的 onboarding 向导
#   3. 确保首个 agent 存在且 runtimeConfig 不含 aiConnection(绑了就会被绕开本地 settings.json)
#   4. (可选 -Unbind) 移除已有 agent 上的 aiConnection 绑定
#   5. (可选 -Verify) 派测试 issue,等 agent 真实回复,证明中继认证回合成功
#
# 依据: paperclip登录问题.md(2026-08-15 / 2026-09-18~19 调查与方案A实测)
# 幂等: 已存在的公司/agent 直接复用,可反复运行。
#
# 用法:
#   pwsh -NoProfile -File .\paperclip-fix-claude-local-auth.ps1                # 修复(幂等)
#   pwsh -NoProfile -File .\paperclip-fix-claude-local-auth.ps1 -Verify        # 修复 + 端到端验证
#   pwsh -NoProfile -File .\paperclip-fix-claude-local-auth.ps1 -Unbind        # 同时解除已有 agent 的绑定

#requires -Version 7
param(
    [string]$BaseUrl      = "http://127.0.0.1:3100",
    [string]$CompanyName  = "yg",
    [string]$AgentName    = "CEO",
    [string]$AgentRole    = "ceo",
    [string]$AdapterType  = "claude_local",
    [switch]$Unbind,
    [switch]$Verify,
    [int]$VerifyTimeoutSec = 300
)

$ErrorActionPreference = "Stop"
$script:Failed = $false

function Write-Step([string]$msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Write-Ok([string]$msg)   { Write-Host "[OK]   $msg" -ForegroundColor Green }
function Write-Skip([string]$msg) { Write-Host "[SKIP] $msg (已存在,复用)" -ForegroundColor DarkGray }
function Write-Warn2([string]$msg){ Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Fail([string]$msg) { Write-Host "[FAIL] $msg" -ForegroundColor Red; $script:Failed = $true }

# PS7 对 -Body 字符串默认按 UTF-8 发送,但显式转字节最稳(中文名必需要)
function Invoke-Api {
    param([string]$Method, [string]$Path, [object]$Body = $null)
    $uri = "$BaseUrl/api$Path"
    $params = @{ Method = $Method; Uri = $uri; ContentType = "application/json; charset=utf-8" }
    if ($null -ne $Body) {
        $json = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 20 -Compress }
        $params.Body = [System.Text.Encoding]::UTF8.GetBytes($json)
    }
    try {
        $result = Invoke-RestMethod @params
    } catch {
        $detail = $_.ErrorDetails.Message
        throw "API $Method $Path 失败: $($_.Exception.Message) $detail"
    }
    # 注意: 不要 `return Invoke-RestMethod ...` 直接返回 — PS7 下会把 JSON 数组
    # 作为单个嵌套数组交给调用方(@() 收扁平数组反而得到 1 个 Object[] 元素)。
    # 先落变量再 return,数组才正常枚举。
    return $result
}

# ---------------------------------------------------------------- 0. 健康检查
Write-Step "0/5 服务器健康检查 ($BaseUrl)"
try {
    $health = Invoke-RestMethod -Uri "$BaseUrl/api/health" -TimeoutSec 10
    Write-Ok "server 在线, version=$($health.version), authReady=$($health.authReady)"
} catch {
    Write-Fail "连不上 $BaseUrl — 先用 paperclip-src-win.ps1 start 启动 server"
    exit 1
}

# ------------------------------------------------- 1. daemon 环境变量(ACPX 解药)
Write-Step "1/5 daemon 脚本 ACPX_CLAUDE_INCLUDE_USER_SETTINGS"
$daemonScript = Join-Path $PSScriptRoot "paperclip-daemon-src.ps1"
if ((Test-Path $daemonScript) -and
    (Select-String -Path $daemonScript -Pattern 'ACPX_CLAUDE_INCLUDE_USER_SETTINGS\s*=\s*"1"' -Quiet)) {
    Write-Ok "$daemonScript 已含 ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1"
} else {
    Write-Fail "$daemonScript 缺少 ACPX_CLAUDE_INCLUDE_USER_SETTINGS=1 — ACP 引擎会隔离 user settings 导致 Authentication required;补上后用 daemon 脚本重启 server"
}

# ---------------------------------------------------------------- 2. 确保公司
Write-Step "2/5 公司 '$CompanyName'"
$companies = @(Invoke-Api -Method GET -Path "/companies")
$company = $companies | Where-Object { $_.name -eq $CompanyName } | Select-Object -First 1
if ($company) {
    Write-Skip "公司 $($company.name) ($($company.id), 前缀 $($company.issuePrefix))"
} elseif ($companies.Count -gt 0) {
    $company = $companies[0]
    Write-Skip "未找到 '$CompanyName',复用现有公司 $($company.name) ($($company.id))"
} else {
    $company = Invoke-Api -Method POST -Path "/companies" -Body @{ name = $CompanyName }
    Write-Ok "已建公司 $($company.name) ($($company.id), 前缀 $($company.issuePrefix))"
}
$companyId = $company.id

# ------------------------------------------------------------- 3. agent 绑定
Write-Step "3/5 检查现有 agent 的 aiConnection 绑定"
$agents = @(Invoke-Api -Method GET -Path "/companies/$companyId/agents")
$bound = @($agents | Where-Object { $_.runtimeConfig.aiConnection })
if ($bound.Count -eq 0) {
    Write-Ok "无 agent 绑定 aiConnection($($agents.Count) 个 agent)"
} else {
    foreach ($a in $bound) {
        if ($Unbind) {
            $rc = $a.runtimeConfig.PSObject.Copy()
            $rc.PSObject.Properties.Remove("aiConnection")
            Invoke-Api -Method PATCH -Path "/companies/$companyId/agents/$($a.id)" -Body @{ runtimeConfig = $rc } | Out-Null
            Write-Ok "已解除 $($a.name) ($($a.id)) 的 aiConnection 绑定"
        } else {
            Write-Warn2 "$($a.name) ($($a.id)) 绑定了 aiConnection — 会绕开本地 settings.json;加 -Unbind 重跑以解除"
        }
    }
    if (-not $Unbind) { $script:Failed = $true }
}

# ---------------------------------------------------------------- 4. 确保 agent
Write-Step "4/5 首个 agent '$AgentName' ($AdapterType)"
$agents = @(Invoke-Api -Method GET -Path "/companies/$companyId/agents")  # 重新拉(可能刚解绑)
$agent = $agents | Where-Object { $_.name -eq $AgentName -and $_.adapterType -eq $AdapterType } | Select-Object -First 1
if ($agent) {
    Write-Skip "agent $($agent.name) ($($agent.id), $($agent.status))"
} else {
    $hire = Invoke-Api -Method POST -Path "/companies/$companyId/agent-hires" -Body @{
        name                 = $AgentName
        role                 = $AgentRole
        adapterType          = $AdapterType
        adapterConfig        = @{}      # 空 = 默认 engine auto(本机 ACP 可用)
        runtimeConfig        = @{}      # 关键: 不含 aiConnection → 回退读本地 ~/.claude/settings.json
        onboardingFirstAgent = $true    # server 种 chief-of-staff 人设
    }
    if ($hire.approval) {
        Write-Warn2 "hire 需要审批(approval $($hire.approval.id)) — 请在 UI 批准后重跑本脚本"
        exit 1
    }
    $agent = $hire.agent
    Write-Ok "已雇佣 $($agent.name) ($($agent.id), role=$($agent.role))"
}
if ($agent.runtimeConfig.aiConnection) {
    Write-Fail "agent runtimeConfig 仍含 aiConnection — 用 -Unbind 重跑"
} else {
    Write-Ok "agent 无 aiConnection 绑定"
}

# ---------------------------------------------------------------- 5. 端到端验证
if ($Verify) {
    Write-Step "5/5 端到端验证(派测试 issue,等 agent 回复)"
    $issue = Invoke-Api -Method POST -Path "/companies/$companyId/issues" -Body @{
        title           = "认证验证:回复 OK 两个字即可"
        description     = "这是一次安装验证。请直接回复:OK。不要做任何其他操作。"
        assigneeAgentId = $agent.id
        status          = "todo"
    }
    Write-Host "[INFO] issue $($issue.identifier) 已指派,等待 agent run(最长 ${VerifyTimeoutSec}s)..." -ForegroundColor DarkGray
    $deadline = (Get-Date).AddSeconds($VerifyTimeoutSec)
    $reply = $null
    while ((Get-Date) -lt $deadline -and -not $reply) {
        Start-Sleep -Seconds 10
        $comments = @(Invoke-Api -Method GET -Path "/issues/$($issue.id)/comments")
        $reply = $comments | Where-Object { $_.authorType -eq "agent" } | Select-Object -First 1
    }
    if ($reply) {
        Write-Ok "agent 已真实回复: '$($reply.body)' — 中继认证回合成功,修复生效"
        Invoke-Api -Method PATCH -Path "/issues/$($issue.id)" -Body @{ status = "done" } | Out-Null
        Write-Ok "测试 issue $($issue.identifier) 已关闭(done)"
    } else {
        Write-Fail "超时 ${VerifyTimeoutSec}s 未收到 agent 回复 — 查 UI 里该 issue 的 run 日志"
    }
} else {
    Write-Host "`n[INFO] 未加 -Verify,跳过端到端验证" -ForegroundColor DarkGray
}

# ------------------------------------------------------------------ 总结
Write-Host ""
if ($script:Failed) { Write-Host "结果: 存在问题,见上方 [FAIL]/[WARN]" -ForegroundColor Red; exit 1 }
Write-Host "结果: 全部就绪 — UI: $BaseUrl ,公司=$($company.name),agent=$($agent.name)" -ForegroundColor Green
exit 0
