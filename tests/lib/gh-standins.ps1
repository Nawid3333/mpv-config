# The workflow scripts that talk to GitHub, run against a stand-in for gh: auto-release.ps1 when another run took its
# tag, upstream-watch.ps1's rolling pull request, and regression-tests.yml's docs-only rule. One line per case
# ("PASS name" or "FAIL name :: detail"). Not dot-sourced: gh stays replaced in this process only.
#   pwsh tests/lib/gh-standins.ps1 -Root <repository> -Work <empty folder> -Bash <Git's bash.exe>
param([Parameter(Mandatory)][string]$Root, [Parameter(Mandatory)][string]$Work, [Parameter(Mandatory)][string]$Bash)

$ErrorActionPreference = 'Stop'
$calls = [System.Collections.Generic.List[string]]::new()
function Write-Case([string]$Name, [bool]$Ok, [string]$Detail) {
    Write-Output ($Ok ? "PASS $Name" : "FAIL $Name :: $Detail")
}

# -- auto-release.ps1: another run made v<day>.1 on another commit after this one had read the tags ---
$sha = 'a' * 40
# One moment for this and for auto-release.ps1: at midnight UTC the day could change between the two.
function Get-Date { [datetime]::new(2026, 1, 2, 12, 0, 0, [DateTimeKind]::Utc) }
$first = 'v2026.01.02.1'
$second = $first -replace '\.1$', '.2'
$made = [System.Collections.Generic.List[string]]::new()
$made.Add($first)
function gh {
    $line = "$args"
    $calls.Add($line)
    $global:LASTEXITCODE = 0
    switch -Wildcard ($line) {
        '*commits/main*' { $sha; break }
        '*mpv-build.json*' { '{"tag":"20260101"}'; break }
        '*releases/latest*' { $global:LASTEXITCODE = 1; break }
        '*git/ref/tags/*' { if ($line -replace '^.*/tags/' -notin $made) { $global:LASTEXITCODE = 1 }; break }
        '*git/refs -f ref=*' {
            $name = [regex]::Match($line, 'refs/tags/(\S+)').Groups[1].Value
            if ($name -in $made) { $global:LASTEXITCODE = 1 } else { $made.Add($name) }
            break
        }
    }
}
$failed = ''
try { $null = & (Join-Path $Root '.github/scripts/auto-release.ps1') -Sha $sha -Repo 'x/y' 6>&1 } catch { $failed = "$_" }
$release = "$($calls | Where-Object { $_ -like 'release create*' })"
Write-Case 'auto-release.ps1: a tag another run took meanwhile is left alone, the next one is released' (
    -not $failed -and $release -like "release create $second *" -and $second -in $made) "$failed released: $release"
Remove-Item function:Get-Date

# -- upstream-watch.ps1: when is a version offered? --------------------------------------------------
. (Join-Path $Root '.github/scripts/upstream-watch.ps1') -Repo 'x/y' -Owner 'someone'
$bare = Join-Path $Work 'origin.git'
$clone = Join-Path $Work 'clone'
$null = & git init -q --bare $bare
$null = & git init -q -b main $clone
[IO.File]::WriteAllText((Join-Path $clone 'THIRD-PARTY-NOTICES.md'), "version 1`n")
foreach ($a in @('config', 'user.name', 't'), @('config', 'user.email', 't@users.noreply.github.com'), @('config', 'core.hooksPath', 'none'), @('config', 'core.autocrlf', 'false'),
    @('add', '-A'), @('commit', '-q', '-m', 'one'), @('remote', 'add', 'origin', $bare)) { $null = & git -C $clone @a }
$base = & git -C $clone rev-parse HEAD
$offer = @{
    Branch = 'rolling'; Version = '2'; Offered = 'version 2'; File = 'file.txt'; Lfs = $false; Workflows = @()
    Message = 'file 2'; Title = 'file: 2'; Body = { 'text' }
    Write = {
        param($O, $Folder)
        [IO.File]::WriteAllText((Join-Path $Folder 'file.txt'), "$($O.Version)`n")
        [IO.File]::WriteAllText((Join-Path $Folder 'THIRD-PARTY-NOTICES.md'), "version $($O.Version)`n")
    }
}
$prs = '[]'
function gh {
    $calls.Add("$args")
    $global:LASTEXITCODE = 0
    # the first two words say what is asked; an answer may filter by state
    if ("$args" -like 'pr list*') {
        $list = @($prs | ConvertFrom-Json)
        if ("$args" -like '*--state open*') { $list = @($list | Where-Object state -EQ 'OPEN') }
        return (ConvertTo-Json -InputObject $list -Compress)
    }
    if ("$args" -like 'workflow run broken*') { $global:LASTEXITCODE = 1; return }
    if ("$args" -like 'pr create*') { return 'https://example.invalid/new' }
}
$offerNow = {
    param([string]$Answer)
    $script:prs = $Answer
    $calls.Clear()
    try { $null = Submit-Rolling $offer $clone $base 6>&1 } catch { return "threw: $_" }
    @($calls | Where-Object { $_ -match '^pr (create|edit)' } | ForEach-Object { ($_ -split ' ')[1] }) -join ','
}
$got = & $offerNow '[]'
Write-Case 'upstream-watch.ps1: a new version comes on a pull request' ($got -eq 'create') $got
$got = & $offerNow '[]'
Write-Case '... and again when a run left the branch but no pull request' ($got -eq 'create') $got
$got = & $offerNow '[{"number":1,"url":"u","state":"OPEN","title":"file: 2"}]'
Write-Case '... not when an open one offers it' ($got -eq '') $got
$got = & $offerNow '[{"number":1,"url":"u","state":"OPEN","title":"file: 1"}]'
Write-Case '... but one whose title still names the older version is brought up to date' ($got -eq 'edit') $got
$offer.Workflows = @('broken.yml')
$got = & $offerNow '[{"number":1,"url":"u","state":"OPEN","title":"file: 1"}]'
$offer.Workflows = @()
Write-Case '... a run that breaks off after its push has the title brought up to date already' (
    $got -like 'threw*' -and @($calls | Where-Object { $_ -like 'pr edit*--title file: 2*' }).Count -eq 1) "$got; $($calls -join ' | ')"
$null = & git -C $clone remote set-url --push origin (Join-Path $Work 'gone.git')
$got = & $offerNow '[{"number":1,"url":"u","state":"OPEN","title":"file: 1"}]'
$null = & git -C $clone remote set-url --push origin $bare
Write-Case '... one that cannot push leaves the title at the version the branch holds' ($got -like 'threw*push*' -and
    -not ($calls | Where-Object { $_ -like 'pr edit*' })) "$got; $($calls -join ' | ')"
$null = & git -C $clone push -q origin --delete rolling 2>&1
$got = & $offerNow '[{"number":1,"url":"u","state":"CLOSED","title":"file: 2"}]'
Write-Case '... nor when it was closed unmerged, its branch deleted' ($got -eq '') $got
$got = & $offerNow '[{"number":1,"url":"u","state":"CLOSED","title":"file: 1"}]'
Write-Case '... but one closed for an older version does not stop it' ($got -eq 'create') $got

# -- regression-tests.yml: which changes are docs only -------------------------------------------------
$rule = [regex]::Match((Get-Content -Raw (Join-Path $Root '.github/workflows/regression-tests.yml')), "others=\`$\(printf '%s\\n' `"\`$files`" \| (.+?) \|\| true\)").Groups[1].Value
$probe = Join-Path $Work 'rule.sh'
[IO.File]::WriteAllText($probe, "printf '%s\n' THIRD-PARTY-NOTICES.md README.md doc/x.pdf mpv.conf tests/README.md | $rule || true`n")
$code = @(& $Bash $probe.Replace('\', '/')) -join ' '
Write-Case "CI's docs-only rule: the notices the static tier checks are no mere text" ($rule -and $code -eq 'THIRD-PARTY-NOTICES.md mpv.conf') "counts as code: $code"
