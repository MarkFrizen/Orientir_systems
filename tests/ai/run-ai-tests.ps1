#Requires -Version 5.1
<#
.SYNOPSIS
    Набор автотестов интеграции с удалённым ИИ-сервисом через драйвер ТестИИ.epf.

.DESCRIPTION
    Прогоняет упорядоченный список сценариев драйвера через обёртку
    tests\ai\run-driver.ps1 (один сценарий - один запуск 1cv8.exe) и
    сверяет результат: сценарий пройден, если обёртка вернула код 0, а файл
    отчёта содержит строку «ВЕРДИКТ: PASS».

    Список сценариев: ai-selftest (проверка самой инфраструктуры: обработка
    запускается, настройки сервиса читаются), ai-request-ok (классификация
    заявки при уверенном ответе мока), ai-incident-ok (классификация
    инцидента), ai-lowconf (ответ мока с уверенностью ниже порога 0.7 -
    тип не предлагается), ai-unknown (тип вне допустимого списка),
    ai-timeout (сервис не ответил за тайм-аут вызова), ai-http500 (ответ
    HTTP 500), ai-badjson (неразбираемый ответ), ai-anonym (обезличивание
    текста обращения перед отправкой), ai-fence (ответ в разметке-ограде
    ```), ai-batch (пакетная классификация нескольких обращений),
    ai-journal (запись вызовов в журнал, выполняется после вызовных
    сценариев и до финальной уборки). Новые сценарии добавляются
    в таблицу $DefaultScenarios ниже.

    Вне основного набора:
      - ai-purge — сервисный сценарий уборки следов прогонов; вызывается
        дважды (до и после) и в «ИТОГО: N/M» не входит;
      - ai-badaddr — проверка неверного адреса сервиса. В набор по умолчанию
        НЕ входит: если сценарий не завершился, адрес «not-a-url» остаётся
        в настройках базы. Запускать только осознанно через -Scenario и после
        прогона восстановить настройку обработкой НастройкаИИ (сборка
        build\НастройкаИИ.epf).

    Мок ИИ-сервиса (build\llm-mock\server.py, порт 8765) раннер поднимает
    сам перед прогоном и останавливает в finally, в том числе при падении
    или таймауте. Если порт 8765 уже слушается посторонним процессом,
    раннер берёт его как есть и свой мок не поднимает.

    При провале печатается «FAIL <сценарий>» и содержимое отчёта, прогон
    продолжается - так видны все поломки сразу. В конце печатается
    «ИТОГО: N/M»; код возврата 0 - все сценарии прошли, 1 - были провалы.

    Перед каждым запуском и после него обёртка прибивает процессы 1cv8*:
    файловая ИБ однопользовательская, лицензия одна.

    Запуск:
      powershell -ExecutionPolicy Bypass -File tests\ai\run-ai-tests.ps1
      powershell -ExecutionPolicy Bypass -File tests\ai\run-ai-tests.ps1 -Scenario ai-selftest,ai-lowconf

.PARAMETER Scenario
    Сценарии драйвера через запятую. По умолчанию - весь список
    $DefaultScenarios.

.PARAMETER TimeoutSeconds
    Таймаут одного запуска 1cv8.exe, передаётся обёртке. По умолчанию 60
    секунд: старт 1С плюс десятисекундный тайм-аут вызова ИИ-сервиса.
#>

[CmdletBinding()]
param(
    [string]$Scenario = '',
    [int]$TimeoutSeconds = 60
)

$ErrorActionPreference = 'Stop'

# Кириллица из отчётов должна доезжать до консоли без перекодировки.
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }
try { $OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$ProjectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$DriverPath = Join-Path $PSScriptRoot 'run-driver.ps1'
$MockScript = Join-Path $ProjectRoot 'build\llm-mock\server.py'
$MockHost = '127.0.0.1'
$MockPort = 8765
$WorkDir = Join-Path ([System.IO.Path]::GetTempPath()) 'ai-tests'

# Лог прогона: артефакт с итогом каждого запуска (build\ai-tests-<timestamp>.log).
$LogDir = Join-Path $ProjectRoot 'build'
if (-not (Test-Path -LiteralPath $LogDir)) { [void](New-Item -ItemType Directory -Path $LogDir -Force) }
$script:LogFile = Join-Path $LogDir ('ai-tests-{0}.log' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))

function Write-Log {
    param([string]$Message)
    Write-Host $Message
    if (-not [string]::IsNullOrEmpty($script:LogFile)) {
        Add-Content -LiteralPath $script:LogFile -Value $Message -Encoding UTF8
    }
}

# Упорядоченный список сценариев прогона: порядок задан здесь, а не в
# параметре, чтобы полный набор запускался одной командой без аргументов.
# ai-journal идёт последним из проверок: он читает журнал, накопленный
# вызовными сценариями, и до финальной уборки ai-purge.
$DefaultScenarios = @(
    'ai-selftest'
    'ai-request-ok'
    'ai-incident-ok'
    'ai-lowconf'
    'ai-unknown'
    'ai-timeout'
    'ai-http500'
    'ai-badjson'
    'ai-anonym'
    'ai-fence'
    'ai-batch'
    'ai-journal'
)

# Сервисный сценарий драйвера: уборка следов, оставленных прогонами. Он не
# входит в список проверок и не считается в «ИТОГО: N/M».
$ServiceScenario = 'ai-purge'

# Проверка неверного адреса: при обрыве оставляет «not-a-url» в настройках
# базы, поэтому в набор по умолчанию не входит (см. справку выше).
$ExcludedScenarios = @('ai-badaddr')

$ScenarioList = @($Scenario -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
if ($ScenarioList.Count -eq 0) {
    $ScenarioList = $DefaultScenarios
}

function Invoke-DriverScenario {
    param(
        [string]$Name,
        [string]$DataFile,
        [string]$ReportFile
    )

    # Отдельный процесс: run-driver.ps1 завершается через exit, а в общем
    # пространстве имён это оборвало бы весь набор тестов.
    $arguments = @(
        '-NoProfile'
        '-ExecutionPolicy', 'Bypass'
        '-File', ('"' + $DriverPath + '"')
        '-Scenario', $Name
        '-DataFile', ('"' + $DataFile + '"')
        '-ReportFile', ('"' + $ReportFile + '"')
        '-TimeoutSeconds', [string]$TimeoutSeconds
    )

    $output = & powershell.exe @arguments 2>&1
    $exitCode = $LASTEXITCODE

    $report = ''
    if (Test-Path -LiteralPath $ReportFile) {
        $report = Get-Content -LiteralPath $ReportFile -Raw -Encoding UTF8
        if ($null -eq $report) { $report = '' }
        $report = $report.TrimEnd("`r", "`n")
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Report   = $report
        Output   = ($output | Out-String)
    }
}

function Test-MockListening {
    $client = $null
    try {
        $client = New-Object System.Net.Sockets.TcpClient
        $async = $client.BeginConnect($MockHost, $MockPort, $null, $null)
        $connected = $async.AsyncWaitHandle.WaitOne(500)
        if ($connected) { $client.EndConnect($async) }
        return $connected
    }
    catch {
        return $false
    }
    finally {
        if ($null -ne $client) { try { $client.Close() } catch { } }
    }
}

function Start-MockServer {
    if (Test-MockListening) {
        Write-Log ("[ai-tests] порт {0} уже слушается - использую запущенный мок" -f $MockPort)
        return $null
    }

    if (-not (Test-Path -LiteralPath $MockScript)) {
        throw "Не найден мок ИИ-сервиса: $MockScript"
    }

    $python = $null
    $command = Get-Command python -ErrorAction SilentlyContinue
    if ($null -ne $command) { $python = $command.Source }
    if ([string]::IsNullOrWhiteSpace($python)) {
        throw 'Не найден python в PATH - мок ИИ-сервиса поднять нечем.'
    }

    Write-Log ("[ai-tests] запускаю мок: {0} {1}" -f $python, $MockScript)
    $process = Start-Process -FilePath $python -ArgumentList @('"' + $MockScript + '"') `
        -WorkingDirectory $ProjectRoot -PassThru -WindowStyle Hidden

    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline) {
        if (Test-MockListening) {
            Write-Log ("[ai-tests] мок отвечает на http://{0}:{1} (pid {2})" -f $MockHost, $MockPort, $process.Id)
            return $process
        }
        if ($process.HasExited) {
            throw ("Мок завершился, не открыв порт {0} (код {1}) - проверьте python и {2}" -f $MockPort, $process.ExitCode, $MockScript)
        }
        Start-Sleep -Milliseconds 300
    }

    try { $process.Kill() } catch { }
    throw ("Мок не открыл порт {0} за 15 секунд" -f $MockPort)
}

function Stop-MockServer {
    param($Process)

    if ($null -eq $Process) { return }
    try {
        if (-not $Process.HasExited) {
            Write-Log ("[ai-tests] останавливаю мок (pid {0})" -f $Process.Id)
            $Process.Kill()
            [void]$Process.WaitForExit(5000)
        }
    }
    catch {
        Write-Warning ("не удалось остановить мок (pid {0}): {1}" -f $Process.Id, $_.Exception.Message)
    }
}

# --- подготовка -------------------------------------------------------------

if (-not (Test-Path -LiteralPath $DriverPath)) {
    throw "Не найдена обёртка драйвера: $DriverPath"
}

if ($ScenarioList -contains 'ai-badaddr') {
    Write-Warning 'ai-badaddr в наборе по умолчанию не участвует и может оставить адрес «not-a-url» в настройках; после прогона восстановите настройку обработкой НастройкаИИ (build\НастройкаИИ.epf).'
}

if (-not (Test-Path -LiteralPath $WorkDir)) {
    [void](New-Item -ItemType Directory -Path $WorkDir -Force)
}

Write-Log ("[ai-tests] корень проекта: {0}" -f $ProjectRoot)
Write-Log ("[ai-tests] рабочий каталог отчётов: {0}" -f $WorkDir)
Write-Log ("[ai-tests] сценарии: {0}" -f ($ScenarioList -join ', '))
Write-Log ("[ai-tests] лог прогона: {0}" -f $script:LogFile)
Write-Log ''

function Show-FailureDetails {
    param($Result)

    if (-not [string]::IsNullOrWhiteSpace($Result.Report)) {
        Write-Log '--- отчёт ---'
        foreach ($line in ($Result.Report -split "`r?`n")) {
            Write-Log ("    " + $line)
        }
        Write-Log '-------------'
    }
    else {
        Write-Log '--- вывод обёртки ---'
        foreach ($line in ($Result.Output -split "`r?`n")) {
            if (-not [string]::IsNullOrWhiteSpace($line)) { Write-Log ("    " + $line) }
        }
        Write-Log '---------------------'
    }
}

function Invoke-TestScenario {
    param([string]$Name)

    # Файл данных обязателен для обёртки, даже если сценарий его не читает:
    # контракт командной строки драйвера - «<сценарий>|<данные>|<отчёт>».
    $dataFile = Join-Path $WorkDir ($Name + '.csv')
    $reportFile = Join-Path $WorkDir ($Name + '.txt')

    $result = Invoke-DriverScenario -Name $Name -DataFile $dataFile -ReportFile $reportFile
    $verdictPass = $result.Report -match '(?m)^\s*ВЕРДИКТ:\s*PASS\s*$'

    return [pscustomobject]@{
        Name        = $Name
        ExitCode    = $result.ExitCode
        Report      = $result.Report
        Output      = $result.Output
        VerdictPass = $verdictPass
        Passed      = ($result.ExitCode -eq 0 -and $verdictPass)
    }
}

function Invoke-ServicePhase {
    param([string]$Phase)

    # Сервисная фаза не входит в «ИТОГО: N/M»: это уборка, а не проверка
    # поведения конфигурации. Её падение видно отдельной строкой и делает
    # код возврата ненулевым.
    Write-Log ("[ai-tests] {0}: {1} (уборка следов прогонов)" -f $Phase, $ServiceScenario)

    $result = Invoke-TestScenario -Name $ServiceScenario

    if ($result.Passed) {
        Write-Log ("PASS {0} ({1}, код {2})" -f $ServiceScenario, $Phase, $result.ExitCode)
        foreach ($line in ($result.Report -split "`r?`n")) {
            if ($line -match '^(ОЧИСТКА|ВЕРДИКТ):') { Write-Log ("    " + $line) }
        }
    }
    else {
        $script:serviceFailed = $true
        Write-Log ("FAIL {0} ({1}), код обёртки {2}" -f $ServiceScenario, $Phase, $result.ExitCode)
        Show-FailureDetails -Result $result
    }

    Write-Log ''
}

$passed = 0
$failed = New-Object System.Collections.Generic.List[string]
$serviceFailed = $false

# Мок поднимается до первой 1С: без него любой вызовный сценарий получит
# «СервисНедоступен», а не проверяемое поведение.
$mockProcess = $null
$mockProcess = Start-MockServer

Write-Log ''

try {
    # Перед прогоном база очищается от следов прошлых запусков: иначе проверки
    # журнала и количества записей видят накопленный мусор.
    Invoke-ServicePhase -Phase 'до прогона'

    foreach ($name in $ScenarioList) {
        $result = Invoke-TestScenario -Name $name

        if ($result.Passed) {
            $passed++
            Write-Log ("PASS {0} (код {1})" -f $name, $result.ExitCode)
        }
        else {
            $failed.Add($name)
            Write-Log ("FAIL {0}: код обёртки {1}, вердикт PASS в отчёте: {2}" -f `
                $name, $result.ExitCode, $(if ($result.VerdictPass) { 'да' } else { 'нет' }))
            Show-FailureDetails -Result $result
        }

        Write-Log ''
    }
}
finally {
    # Уборка выполняется при любом исходе прогона - после падения, таймаута
    # и прерывания, - чтобы база не осталась засорённой.
    try {
        Invoke-ServicePhase -Phase 'после прогона'
    }
    finally {
        Stop-MockServer -Process $mockProcess
    }
}

$total = $ScenarioList.Count

Write-Log ("ИТОГО: {0}/{1}" -f $passed, $total)

if ($failed.Count -gt 0) {
    Write-Log ("провалились: {0}" -f ($failed -join ', '))
    exit 1
}

if ($serviceFailed) {
    Write-Log ("{0} не прошёл ни в одной из фаз - в базе могли остаться следы прогонов" -f $ServiceScenario)
    exit 1
}

exit 0
