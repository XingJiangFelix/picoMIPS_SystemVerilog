#-----------------------------------------------------------------------------
# run_verification.ps1 -- reproduce the verification logs in docs/logs/
#
# Requirements: Icarus Verilog (iverilog/vvp), Verilator (verilator_bin or
# verilator), Yosys, and Python 3 on PATH -- or the workspace-local copies
# installed for this session under ../tools (see docs/VERIFICATION.md).
#
# Usage (from anywhere):
#   powershell -ExecutionPolicy Bypass -File sim/run_verification.ps1
#-----------------------------------------------------------------------------
$ErrorActionPreference = 'Continue'
$repo = Split-Path -Parent $PSScriptRoot
Set-Location $repo
$logDir = Join-Path $repo 'docs\logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null

$py = 'python'
if (Test-Path (Join-Path $repo '..\tools\msys\mingw64\bin\iverilog.exe')) {
    $env:PATH = (Join-Path $repo '..\tools\msys\mingw64\bin') + ';' + $env:PATH
    $env:VERILATOR_ROOT = Join-Path $repo '..\tools\msys\mingw64\share\verilator'
    $py = 'C:\Users\14015\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe'
}
$iverilog = 'iverilog'
$vvp      = 'vvp'
$verilator = 'verilator_bin'
if (Get-Command $iverilog -ErrorAction SilentlyContinue) { } else { $iverilog = 'iverilog.exe'; $vvp = 'vvp.exe' }
if (-not (Get-Command $verilator -ErrorAction SilentlyContinue)) {
    if (Get-Command verilator -ErrorAction SilentlyContinue) { $verilator = 'verilator' }
}
$src = @(Get-ChildItem rtl -Filter *.sv | ForEach-Object { $_.FullName })

Write-Host "== tools =="
& $py --version            | Tee-Object -FilePath (Join-Path $logDir 'tool_versions.txt')
& $iverilog -V 2>&1 | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'tool_versions.txt')
& $verilator --version 2>&1 | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'tool_versions.txt')
if (Get-Command yosys -ErrorAction SilentlyContinue) {
    & yosys -V | Tee-Object -Append -FilePath (Join-Path $logDir 'tool_versions.txt')
    $yosys = 'yosys'
} else {
    $yw = Join-Path $repo '..\tools\yowasp-yosys.py'
    & $py $yw -V | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'tool_versions.txt')
    $yosys = $yw
}

Write-Host "== assembler: self-test + generated artifacts up to date =="
& $py tools/asm.py --selftest 2>&1 | Out-File (Join-Path $logDir 'asm_selftest.txt') -Encoding utf8
& $py tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex --check 2>&1 | Out-File (Join-Path $logDir 'asm_check.txt') -Encoding utf8

Write-Host "== core simulation =="
& $iverilog -g2012 -Wall -I rtl -o sim/tb_core.vvp $src tb/tb_picoMIPS.sv 2>&1 | Out-File (Join-Path $logDir 'iverilog_core_compile.txt') -Encoding utf8
& $vvp -n sim/tb_core.vvp 2>&1 | Out-File (Join-Path $logDir 'sim_core.log') -Encoding utf8

Write-Host "== ISS: per-instruction trace check against rtl/prog1.sv =="
& $py tb/iss.py rtl/prog1.sv docs/logs/sim_core.log --hex prog/affine.hex --quiet 2>&1 | Out-File (Join-Path $logDir 'iss_check.txt') -Encoding utf8
$issOk = ($LASTEXITCODE -eq 0)

Write-Host "== ISS negative test: corrupted ROM must be rejected =="
$negLog = Join-Path $logDir 'iss_negative_test.txt'
$badDir = Join-Path $repo 'sim\_neg'
New-Item -ItemType Directory -Force -Path $badDir | Out-Null
$svText = Get-Content (Join-Path $repo 'rtl\prog1.sv') -Raw
# Change OUTPUT_X immediate from 20 (0x14) to 21 (0x15): one-bit ROM corruption.
$badText = $svText -replace "(I_OUTPUT_X\s*=\s*15'b010_10_10_)00010100", '${1}00010101'
if ($badText -eq $svText) {
    'ISS NEGATIVE TEST SETUP FAILED: could not locate I_OUTPUT_X word' | Out-File $negLog -Encoding utf8
} else {
    $badSv = Join-Path $badDir 'prog1_bad.sv'
    Set-Content -Path $badSv -Value $badText -Encoding ascii
    # Run via cmd so the expected stderr diagnostics go straight into the log
    # (clean text, no PowerShell NativeCommandError wrapper).
    cmd /c "`"$py`" tb\iss.py `"$badSv`" docs\logs\sim_core.log --quiet > `"$negLog`" 2>&1"
    $negExit = $LASTEXITCODE
    "negative-test exit code: $negExit (expected 1)" | Add-Content $negLog -Encoding utf8
}
Remove-Item -Recurse -Force $badDir -ErrorAction SilentlyContinue

Write-Host "== top-level simulation =="
& $iverilog -g2012 -Wall -I rtl -o sim/tb_top.vvp $src tb/tb_picoMIPS4test.sv 2>&1 | Out-File (Join-Path $logDir 'iverilog_top_compile.txt') -Encoding utf8
& $vvp -n sim/tb_top.vvp 2>&1 | Out-File (Join-Path $logDir 'sim_top.log') -Encoding utf8

Write-Host "== verilator lint =="
& $verilator --lint-only -Wall --top-module picoMIPS4test -Irtl $src 2>&1 | Out-File (Join-Path $logDir 'verilator_lint.txt') -Encoding utf8

Write-Host "== yosys (core) =="
if ($yosys -eq 'yosys') { & $yosys -s sim/yosys_core.ys 2>&1 | Out-File (Join-Path $logDir 'yosys_core.log') -Encoding utf8 }
else { & $py $yosys -s sim/yosys_core.ys 2>&1 | Out-File (Join-Path $logDir 'yosys_core.log') -Encoding utf8 }

Write-Host "== yosys (top) =="
if ($yosys -eq 'yosys') { & $yosys -s sim/yosys_top.ys 2>&1 | Out-File (Join-Path $logDir 'yosys_top.log') -Encoding utf8 }
else { & $py $yosys -s sim/yosys_top.ys 2>&1 | Out-File (Join-Path $logDir 'yosys_top.log') -Encoding utf8 }

Write-Host "== golden model =="
& $py tb/golden_model.py 2>&1 | Out-File (Join-Path $logDir 'golden_model.txt') -Encoding utf8

Write-Host "`n== summary =="
Get-Content (Join-Path $logDir 'asm_selftest.txt') | Select-String 'ASM SELFTEST'
Get-Content (Join-Path $logDir 'asm_check.txt')    | Select-String 'ASM CHECK'
Get-Content (Join-Path $logDir 'sim_core.log') | Select-String 'SIMULATION (PASS|FAIL)'
Get-Content (Join-Path $logDir 'sim_top.log')  | Select-String 'SIMULATION (PASS|FAIL)'
if ($issOk) { Get-Content (Join-Path $logDir 'iss_check.txt') | Select-String 'ISS PASS' } else { Write-Host 'ISS: FAILED - see docs/logs/iss_check.txt' }
Get-Content $negLog | Select-String 'ISS ERROR|ISS FAIL|negative-test exit|SETUP FAILED' | Select-Object -First 3
$lint = Get-Content (Join-Path $logDir 'verilator_lint.txt')
if (($lint | Select-String 'Warning|Error').Count -eq 0) { Write-Host 'verilator: 0 warnings / 0 errors' } else { Write-Host 'verilator: see docs/logs/verilator_lint.txt' }
Get-Content (Join-Path $logDir 'golden_model.txt') | Select-String 'new RTL max|new RTL mean|old RTL max|pairs where'
Remove-Item -Force sim/tb_core.vvp, sim/tb_top.vvp -ErrorAction SilentlyContinue
