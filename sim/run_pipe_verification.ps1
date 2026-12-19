#-----------------------------------------------------------------------------
# run_pipe_verification.ps1 -- reproduce verification logs for the pipelined
# streaming affine engine (rtl/pipe/).
#
# Requirements: Icarus Verilog (iverilog/vvp), Verilator, Yosys and Python 3
# on PATH -- or the workspace-local copies under ../tools (see docs/PIPELINE.md).
#
# Usage (from anywhere):
#   powershell -ExecutionPolicy Bypass -File sim/run_pipe_verification.ps1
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
& $py --version            | Tee-Object -FilePath (Join-Path $logDir 'pipe_tool_versions.txt')
& iverilog -V 2>&1 | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'pipe_tool_versions.txt')
& $verilator --version 2>&1 | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'pipe_tool_versions.txt')
if (Get-Command yosys -ErrorAction SilentlyContinue) {
    & yosys -V | Tee-Object -Append -FilePath (Join-Path $logDir 'pipe_tool_versions.txt')
    $yosys = 'yosys'
} else {
    $yw = Join-Path $repo '..\tools\yowasp-yosys.py'
    & $py $yw -V | Select-Object -First 1 | Tee-Object -Append -FilePath (Join-Path $logDir 'pipe_tool_versions.txt')
    $yosys = $yw
}

Write-Host "== exhaustive streaming simulation (all 65,536 pairs -> 131,072 results) =="
& iverilog -g2012 -Wall -I rtl/pipe -o sim/tb_pipe.vvp rtl/pipe/picoMIPS_pipe.sv tb/tb_picoMIPS_pipe.sv 2>&1 | Out-File (Join-Path $logDir 'pipe_iverilog_compile.txt') -Encoding utf8
& vvp -n sim/tb_pipe.vvp 2>&1 | Out-File (Join-Path $logDir 'pipe_sim.log') -Encoding utf8

Write-Host "== verilator lint (core + DE0 wrapper) =="
& $verilator --lint-only -Wall --top-module picoMIPS_pipe -Irtl/pipe rtl/pipe/picoMIPS_pipe.sv 2>&1 | Out-File (Join-Path $logDir 'pipe_verilator_lint_core.txt') -Encoding utf8
& $verilator --lint-only -Wall --top-module picoMIPS_pipe4test -Irtl -Irtl/pipe rtl/pipe/picoMIPS_pipe.sv rtl/pipe/picoMIPS_pipe4test.sv rtl/reset_sync.sv rtl/tick_gen.sv 2>&1 | Out-File (Join-Path $logDir 'pipe_verilator_lint_top.txt') -Encoding utf8

Write-Host "== yosys synthesis (core) =="
if ($yosys -eq 'yosys') { & $yosys -s sim/yosys_pipe_core.ys 2>&1 | Out-File (Join-Path $logDir 'pipe_yosys_core.log') -Encoding utf8 }
else { & $py $yosys -s sim/yosys_pipe_core.ys 2>&1 | Out-File (Join-Path $logDir 'pipe_yosys_core.log') -Encoding utf8 }

Write-Host "== yosys synthesis (DE0 wrapper) =="
if ($yosys -eq 'yosys') { & $yosys -s sim/yosys_pipe_top.ys 2>&1 | Out-File (Join-Path $logDir 'pipe_yosys_top.log') -Encoding utf8 }
else { & $py $yosys -s sim/yosys_pipe_top.ys 2>&1 | Out-File (Join-Path $logDir 'pipe_yosys_top.log') -Encoding utf8 }

Write-Host "`n== summary =="
Get-Content (Join-Path $logDir 'pipe_sim.log') | Select-String 'First result|Output span|PIPE SIMULATION (PASS|FAIL)'
foreach ($lf in 'pipe_verilator_lint_core.txt','pipe_verilator_lint_top.txt') {
    $lint = Get-Content (Join-Path $logDir $lf)
    if (($lint | Select-String 'Warning|Error').Count -eq 0) { Write-Host "$lf : 0 warnings / 0 errors" } else { Write-Host "$lf : see docs/logs/$lf" }
}
foreach ($yf in 'pipe_yosys_core.log','pipe_yosys_top.log') {
    $y = Get-Content (Join-Path $logDir $yf)
    $cells = ($y | Select-String -Pattern '^\s+\d+\s+cells$' | Select-Object -Last 1).Line.Trim()
    $errs = ($y | Select-String -Pattern '^ERROR').Count
    Write-Host "$yf : $cells, errors=$errs, latches=$((($y | Select-String -Pattern '\$_DLATCH').Count)), `$mul=$((($y | Select-String -Pattern '\$mul\b').Count))"
}
Remove-Item -Force sim/tb_pipe.vvp -ErrorAction SilentlyContinue
