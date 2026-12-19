# Baseline verification records — original RTL (upstream `main` @ `262493c`)

This folder is a historical archive of the evidence collected while reviewing the **original** coursework RTL. The original root-level `*.sv` files were replaced by `rtl/` in the optimization commit; check them out from git history to rerun these artifacts:

```powershell
git checkout 262493c -- alu.sv decoder.sv pc.sv prog1.sv regs.sv picoMIPS.sv counter.sv opcodes.sv alucodes.sv
```

| File | What it is |
|---|---|
| `verification_notes.md` | Full notes from the baseline verification run (tools, commands, results, limitations) |
| `tb_picoMIPS_original.sv` | Self-checking testbench used against the original core (11 trials, 0 errors vs the floor-truncation model) |
| `sim_log.txt` | Original 4-state Icarus simulation transcript: LED/latch X behaviour, floor errors, wrap-around |
| `verilator_lint_log.txt` | Original `verilator --lint-only -Wall` output: 8 warnings including `LATCH LED` and `SYNCASYNCNET SW` |
| `iverilog_compile_log.txt` | Original Icarus compile log (missing timescale + `sorry: constant selects` notes) |
| `yosys_latch_error.log` | Yosys run on the original `picoMIPS.sv`: `ERROR: Latch inferred for signal \picoMIPS.\LED …` |
| `rtl_model.py` | Python cycle model of the original RTL + exhaustive statistics. It expects the original layout (`review/` + `picoMIPS_SystemVerilog/`); paths need adjusting if run from here. |

This folder is a **historical archive** of the baseline verification against upstream commit `262493c`; it is not part of the current build. Current implementation and verification results are in [`../../CPU5.md`](../../CPU5.md) (5-stage pipelined CPU now in `rtl/`) and the current logs in [`../../logs/`](../../logs/). Earlier review findings and their historical resolutions are in [`../../REVIEW.md`](../../REVIEW.md); earlier scalar/streaming implementations exist only in git history.
