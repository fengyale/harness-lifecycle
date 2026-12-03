<#
  probe-stack.ps1 -- detect the project's capability stack (machine readable)

  WHY
    Template skills describe patterns in one technology. Compiling them for a
    project needs facts, not guesses: which ORM, which cache API, is there an MQ,
    is there a frontend. Output feeds .harness/stack.json, which verify-grounding
    uses to reject skills that mention technologies the project does not have.

  USAGE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\probe-stack.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\probe-stack.ps1 -Root D:\proj

  OUTPUT
    .harness\stack.json  (UTF-8, no BOM)

  NOTE  Pure ASCII. Values are lowercase identifiers, never display names.
#>
[CmdletBinding()]
param(
    [string]$Root = (Get-Location).Path,
    [string]$Out = '.harness\stack.json'
)

$ErrorActionPreference = 'Stop'

$rootPath = (Resolve-Path -LiteralPath $Root).Path
$outPath  = if ([System.IO.Path]::IsPathRooted($Out)) { $Out } else { Join-Path $rootPath $Out }

function Test-AnyFile {
    param([string[]]$Names)
    foreach ($n in $Names) {
        if (Test-Path -LiteralPath (Join-Path $rootPath $n)) { return $true }
    }
    return $false
}

# -LiteralPath does not expand wildcards, so '*.sln' passed to Test-AnyFile
# would never match. Expand globs through -Filter instead.
function Test-AnyGlob {
    param([string[]]$Patterns)
    foreach ($p in $Patterns) {
        $hit = Get-ChildItem -LiteralPath $rootPath -File -Filter $p -Force -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($hit) { return $true }
    }
    return $false
}

# Stack detection must only see project source. A project-level skill install
# lives under .trae/skills, and .harness/upgrade holds old copies; scanning them
# can make a template/backup look like the project's real build or stack.
function Get-ScanFiles {
    param([string]$Pattern = '*')
    Get-ChildItem -LiteralPath $rootPath -Recurse -File -Filter $Pattern -Force -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '[\\/]([.]harness|[.]trae|[.]git|node_modules|target|build|dist|out|bin|obj|coverage|vendor|[.]idea)[\\/]' }
}

function Find-Marker {
    param([string[]]$Patterns, [string[]]$Includes)
    foreach ($pat in $Patterns) {
        $hit = Get-ScanFiles |
            Where-Object { $ext = $_.Extension.ToLower(); $Includes -contains $ext } |
            Select-String -Pattern $pat -SimpleMatch -List -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($hit) { return $hit.Path }
    }
    return $null
}

# ---------------------------------------------------------------- build tool
$buildTool = 'unknown'
$modules = 0
if (Test-Path -LiteralPath (Join-Path $rootPath 'pom.xml')) {
    $buildTool = 'maven'
    $pom = Get-Content -LiteralPath (Join-Path $rootPath 'pom.xml') -Raw -ErrorAction SilentlyContinue
    if ($pom) { $modules = ([regex]::Matches($pom, '<module>')).Count }
} elseif ((Test-Path -LiteralPath (Join-Path $rootPath 'build.gradle')) -or (Test-Path -LiteralPath (Join-Path $rootPath 'build.gradle.kts'))) {
    $buildTool = 'gradle'
} elseif (Test-AnyGlob @('*.sln', '*.csproj')) {
    $buildTool = 'dotnet'
} elseif (Test-Path -LiteralPath (Join-Path $rootPath 'package.json')) {
    $buildTool = 'npm'
}

# ----------------------------------------------------------------- language
$language = 'unknown'
$codeExts = @()
if (Test-AnyFile @('pom.xml', 'build.gradle')) { $language = 'java'; $codeExts = @('.java', '.kt') }
elseif (Test-Path -LiteralPath (Join-Path $rootPath 'go.mod')) { $language = 'go'; $codeExts = @('.go') }
elseif (Test-AnyGlob @('*.sln', '*.csproj')) { $language = 'csharp'; $codeExts = @('.cs') }
elseif (Test-Path -LiteralPath (Join-Path $rootPath 'package.json')) { $language = 'javascript'; $codeExts = @('.ts', '.tsx', '.js', '.vue') }
elseif (Test-AnyFile @('pyproject.toml', 'requirements.txt')) { $language = 'python'; $codeExts = @('.py') }

# ---------------------------------------------------------------------- ORM
$orm = $null
$ormHit = $null
if ($codeExts.Count -gt 0) {
    $ormHit = Find-Marker @('com.jfinal', 'Db.use(', 'extends Model') $codeExts
    if ($ormHit) { $orm = 'jfinal' }
    if (-not $orm) {
        $ormHit = Find-Marker @('org.apache.ibatis', '@Mapper') $codeExts
        if ($ormHit) { $orm = 'mybatis' }
    }
    if (-not $orm) {
        $ormHit = Find-Marker @('javax.persistence', 'jakarta.persistence', '@Entity') $codeExts
        if ($ormHit) { $orm = 'jpa' }
    }
}
# .NET: EF Core exposes DbContext / DbSet<T>, Dapper marks itself by using Dapper.
if (-not $orm -and $language -eq 'csharp') {
    $ormHit = Find-Marker @('Microsoft.EntityFrameworkCore', 'DbContext', 'DbSet<') $codeExts
    if ($ormHit) { $orm = 'efcore' }
}
if (-not $orm -and $language -eq 'csharp') {
    $ormHit = Find-Marker @('using Dapper', 'Dapper.SqlMapper', 'SqlSugar', 'FreeSql') $codeExts
    if ($ormHit) { $orm = 'dapper' }
}

# -------------------------------------------------------------------- cache
$cache = $null
$cacheApi = $null
$cacheHit = $null
if ($codeExts.Count -gt 0) {
    $cacheHit = Find-Marker @('RedisUtils', 'redisTemplate', 'StringRedisTemplate', 'Jedis') $codeExts
    if ($cacheHit) { $cache = 'redis' }
    if ($cacheHit) {
        $apiHit = Find-Marker @('RedisUtils') $codeExts
        if ($apiHit) { $cacheApi = 'RedisUtils' }
    }
}
if (-not $cache -and $language -eq 'csharp') {
    $cacheHit = Find-Marker @('StackExchange.Redis', 'IDistributedCache', 'IConnectionMultiplexer') $codeExts
    if ($cacheHit) { $cache = 'redis' }
}

# ----------------------------------------------------------------------- mq
$mq = $null
$mqHit = $null
if ($codeExts.Count -gt 0) {
    $mqHit = Find-Marker @('rocketmq', 'RocketMQ', 'KafkaTemplate', 'rabbitmq', 'RabbitTemplate', '@RabbitListener', 'amqp') $codeExts
    if ($mqHit) { $mq = 'present' }
}
if (-not $mq -and $language -eq 'csharp') {
    $mqHit = Find-Marker @('MassTransit', 'RabbitMQ.Client', 'Confluent.Kafka', 'Azure.Messaging', 'IBusControl') $codeExts
    if ($mqHit) { $mq = 'present' }
}

# --------------------------------------------------------------------- test
# xUnit / NUnit name suites *Tests.cs; MSTest may use *Test.cs, so both globs
# are collected for C# and deduplicated.
$testFiles = @(Get-ScanFiles -Pattern '*Test.*' |
    Where-Object { $_.Extension -in @('.java', '.kt', '.ts', '.js', '.py', '.go', '.cs') })
if ($language -eq 'csharp') {
    $testFiles += @(Get-ScanFiles -Pattern '*Tests.*' | Where-Object { $_.Extension -eq '.cs' })
    $testFiles = @($testFiles | Sort-Object FullName -Unique)
}

# ----------------------------------------------------------------- frontend
$frontend = $null
if (Test-Path -LiteralPath (Join-Path $rootPath 'package.json')) {
    $pkg = Get-Content -LiteralPath (Join-Path $rootPath 'package.json') -Raw -ErrorAction SilentlyContinue
    if ($pkg -match '"vue"') { $frontend = 'vue' }
    elseif ($pkg -match '"react"') { $frontend = 'react' }
    else { $frontend = 'node' }
}

$stack = [pscustomobject]@{
    generatedAt = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
    root        = $rootPath
    language    = $language
    buildTool   = $buildTool
    modules     = $modules
    orm         = $orm
    ormEvidence = $ormHit
    cache       = $cache
    cacheApi    = $cacheApi
    cacheEvidence = $cacheHit
    mq          = $mq
    mqEvidence  = $mqHit
    testFiles   = $testFiles.Count
    frontend    = $frontend
}

$dir = Split-Path -Parent $outPath
if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
$json = $stack | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($outPath, $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "stack detected -- $outPath" -ForegroundColor Cyan
Write-Host ("  language={0} build={1} modules={2}" -f $stack.language, $stack.buildTool, $stack.modules)
Write-Host ("  orm={0} cache={1} mq={2} tests={3} frontend={4}" -f `
    $(if ($stack.orm) { $stack.orm } else { 'none' }), `
    $(if ($stack.cache) { $stack.cache } else { 'none' }), `
    $(if ($stack.mq) { $stack.mq } else { 'none' }), `
    $stack.testFiles, `
    $(if ($stack.frontend) { $stack.frontend } else { 'none' }))
Write-Host ""
exit 0
