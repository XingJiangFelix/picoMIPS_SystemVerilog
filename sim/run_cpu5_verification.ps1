#-----------------------------------------------------------------------------
# run_cpu5_verification.ps1 -- reproduce verification logs for the 5-stage
# general-purpose pipelined picoMIPS CPU (rtl/picoMIPS5.sv, rtl/picoMIPS5_4test.sv).
#
# Requirements: Icarus Verilog (iverilog/vvp), Verilator, Yosys and Python 3
# on PATH -- or the workspace-local copies under ../tools (see docs/CPU5.md).
#
# Usage (from anywhere):
#   powershell -ExecutionPolicy Bypass -File sim/run_cpu5_verification.ps1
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
$verilator = 'verilator_bin'
if (-not (Get-Command $verilator -ErrorAction SilentlyContinue)) {
    if (Get-Command verilator -ErrorAction SilentlyContinue) { $verilator = 'verilator' }
}

Write-Host "== tools =="
& $py --version            | Tee-Object -FilePath (Join-Path $logDir 'cpu5_tool_versions.txt')
& iverilog -V 2>&1 | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'cpu5_tool_versions.txt')
& $verilator --version 2>&1 | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'cpu5_tool_versions.txt')
if (Get-Command yosys -ErrorAction SilentlyContinue) {
    & yosys -V | Tee-Object -Append -FilePath (Join-Path $logDir 'cpu5_tool_versions.txt')
    $yosys = 'yosys'
} else {
    $yw = Join-Path $repo '..\tools\yowasp-yosys.py'
    & $py $yw -V | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'cpu5_tool_versions.txt')
    $yosys = $yw
}

$src = @('rtl/opcodes.sv','rtl/alu.sv','rtl/decoder.sv','rtl/picoMIPS5.sv','tb/tb_picoMIPS5.sv')

Write-Host "== assembler: self-test + generated prog1.sv / affine.hex up to date =="
& $py tools/asm.py --selftest 2>&1 | Out-File (Join-Path $logDir 'cpu5_asm_selftest.txt') -Encoding utf8
& $py tools/asm.py prog/affine.asm --sv rtl/prog1.sv --hex prog/affine.hex --check 2>&1 | Out-File (Join-Path $logDir 'cpu5_asm_check.txt') -Encoding utf8

Write-Host "== Icarus: human program trials + directed pipeline tests =="
& iverilog -g2012 -Wall -I rtl -o sim/tb_cpu5.vvp @src 2>&1 | Out-File (Join-Path $logDir 'cpu5_iverilog_compile.txt') -Encoding utf8
& vvp -n sim/tb_cpu5.vvp 2>&1 | Out-File (Join-Path $logDir 'cpu5_sim.log') -Encoding utf8

Write-Host "== golden arithmetic model (exhaustive 65,536 pairs) =="
& $py tb/golden_model.py 2>&1 | Out-File (Join-Path $logDir 'cpu5_golden_model.txt') -Encoding utf8

Write-Host "== Verilator lint (core + DE0 wrapper) =="
& $verilator --lint-only -Wall --top-module picoMIPS5 -Irtl rtl/opcodes.sv rtl/alu.sv rtl/decoder.sv rtl/picoMIPS5.sv 2>&1 | Out-File (Join-Path $logDir 'cpu5_verilator_lint_core.txt') -Encoding utf8
& $verilator --lint-only -Wall --top-module picoMIPS5_4test -Irtl rtl/opcodes.sv rtl/alu.sv rtl/decoder.sv rtl/prog1.sv rtl/reset_sync.sv rtl/sync_inputs.sv rtl/picoMIPS5.sv rtl/picoMIPS5_4test.sv 2>&1 | Out-File (Join-Path $logDir 'cpu5_verilator_lint_top.txt') -Encoding utf8

Write-Host "== Yosys synthesis (core) =="
if ($yosys -eq 'yosys') { & $yosys -s sim/yosys_cpu5_core.ys 2>&1 | Out-File (Join-Path $logDir 'cpu5_yosys_core.log') -Encoding utf8 }
else { & $py $yosys -s sim/yosys_cpu5_core.ys 2>&1 | Out-File (Join-Path $logDir 'cpu5_yosys_core.log') -Encoding utf8 }

Write-Host "== Yosys synthesis (DE0 wrapper) =="
if ($yosys -eq 'yosys') { & $yosys -s sim/yosys_cpu5_top.ys 2>&1 | Out-File (Join-Path $logDir 'cpu5_yosys_top.log') -Encoding utf8 }
else { & $py $yosys -s sim/yosys_cpu5_top.ys 2>&1 | Out-File (Join-Path $logDir 'cpu5_yosys_top.log') -Encoding utf8 }

Write-Host "`n== summary =="
Get-Content (Join-Path $logDir 'cpu5_asm_selftest.txt') | Select-String 'ASM SELFTEST'
Get-Content (Join-Path $logDir 'cpu5_asm_check.txt')    | Select-String 'ASM CHECK'
Get-Content (Join-Path $logDir 'cpu5_sim.log') | Select-String 'HUMAN TRIAL PASS|BENCH:|HAZARD:|MULCHAIN:|WB-BYPASS:|HOLD-BRANCH:|PICO-MIPS5 SIMULATION'
Get-Content (Join-Path $logDir 'cpu5_golden_model.txt') | Select-String 'new RTL max|new RTL mean|old RTL max|pairs where'
foreach ($lf in 'cpu5_verilator_lint_core.txt','cpu5_verilator_lint_top.txt') {
    $lint = Get-Content (Join-Path $logDir $lf)
    if (($lint | Select-String 'Warning|Error').Count -eq 0) { Write-Host "$lf : 0 warnings / 0 errors" } else { Write-Host "$lf : see docs/logs/$lf" }
}
foreach ($yf in 'cpu5_yosys_core.log','cpu5_yosys_top.log') {
    $y = Get-Content (Join-Path $logDir $yf)
    $cells = ($y | Select-String -Pattern '^\s+\d+\s+cells$' | Select-Object -Last 1).Line.Trim()
    $errs = ($y | Select-String -Pattern '^ERROR').Count
    Write-Host "$yf : $cells, errors=$errs, latches=$((($y | Select-String -Pattern '\$_DLATCH').Count)), `$mul=$((($y | Select-String -Pattern '\$mul\b').Count))"
}
Remove-Item -Force sim/tb_cpu5.vvp -ErrorAction SilentlyContinue
