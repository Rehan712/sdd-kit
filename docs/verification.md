# Versioned verification workflow

New specs run in `fast` mode. For `strict`, create the spec with `new-spec.sh
--verification strict`, or replace the `verification_mode:` line of an existing
one with `verification_contract: 1` (see
[the modes](#configurable-verification-modes)). The
[verification contract](https://github.com/Rehan712/sdd-kit/blob/main/templates/verification-contract.md) defines typed tests,
shared FM/INV rows, command configuration, structured returns and report grammar.
Legacy captures remain readable; current gates still require proof freshness.
Required `gate_checks` cover the full suite and mandatory static checks. Optional
`checkpoints` add commands for exact task-stage names; completed-task coverage is
checked even when a stage has no commands. Integrity verifies stored artifacts;
freshness verifies that their inputs still describe the current source.

From the existing spec worktree, use the local scripts when developing the kit:

```bash
# Returns and reports are spec bookkeeping, never worktree files: a stray
# return.txt beside the code changes the input manifest, and acceptance then
# rejects the fresh capture as stale.
VERIFY="$SPEC/notes/verification"; mkdir -p "$VERIFY/returns" "$VERIFY/reports"
# --return prints the Verification-Return block; save it as printed.
bash scripts/spec-run.sh "$SPEC" "$TASK" --from-task --no-tick --summary --return > "$VERIFY/returns/$TASK.txt"
bash scripts/spec-gate.sh accept "$SPEC" "$TASK" "$VERIFY/returns/$TASK.txt"
bash scripts/spec-gate.sh checkpoint "$SPEC" "$STAGE"
bash scripts/spec-gate.sh floor "$SPEC"
bash scripts/spec-gate.sh round "$SPEC" opponent
# Delegate the independent review with the granted identities, then:
bash scripts/spec-gate.sh round "$SPEC" opponent --complete "$VERIFY/reports/opponent.md"
# Check what the NEXT round needs, and check a round-4+ authorization the
# moment you write it: same grammar and the same diagnostics as the
# reservation, reserving nothing and changing no state. A waiver validated only
# by attempting a reservation costs a floor to discover it never parsed.
bash scripts/spec-gate.sh waiver "$SPEC" opponent 2
bash scripts/spec-gate.sh tally "$SPEC"
```

Five public entrypoints expose `--help`: spec-run.sh, spec-task.sh,
spec-evidence.sh, spec-ac-coverage.sh and spec-gate.sh.

Full capture retention is **off by default**. Each versioned run still verifies
the real command and records a sealed receipt under `notes/captures/`: exact
arguments, exit status, before/after input hashes, test-binding and output
hashes, output byte count, and a bounded summary. A failure includes up to 20
diagnostic lines. Full output and input manifests are temporary during the run.
Acceptance, freshness checks, and review gates use the receipt. Replaying or
inspecting the original full output later requires opting in before the run.

```bash
git config --local sdd.fullCaptures true    # keep full captures for this repository
git config --local sdd.fullCaptures false   # use receipts for subsequent runs
```

Use `--global` to set your user default. A repository setting takes precedence.
Full mode retains `output.log`, the test bindings, and each distinct input
manifest once in `notes/captures/manifests/`. Switching modes affects new runs.
Legacy tasks keep their existing Markdown evidence format and also honor this setting.
The updated kit verifies both earlier full formats and compact receipts. Update
all verifiers before sharing receipts, and archive the entire spec including
any logs excluded by Git. Retro retains the evidence.

The input manifest lists the repository's source. No spec's run ledgers are
source: `notes/captures/` and `notes/verification/` (apart from its `reports/`)
are left out for every spec, so a spec's evidence does not grow with the runs of
the specs before it. Other specs' reports and documents remain inputs. A check
that does read another spec's ledgers declares them under `verification_inputs`.
Proof recorded by an earlier kit named those ledgers as inputs, so it reads as
stale once: refresh the floor.

A new spec's `notes/.gitignore` keeps `captures/`, `verification/captures/`,
`verification/floors/` and `verification/checkpoints/` out of Git: they are
thousands of files that name local paths. The ignored records exist only in the
checkout that produced them, so run the tally and the retro before removing it.
An earlier spec gets the same file by hand; records it already committed stay
tracked until removed with `git rm -r --cached`.

Finish batch edits before capture/acceptance. Workers never tick; the invoker
rejects incomplete or forged returns without changing tasks. Checkpoint failure
stops the next stage even when only retained-coverage checks apply. A fresh floor
executes analyzer, coverage, evidence integrity and every required gate_checks
command. Only exact local checks explicitly opted into reuse may reuse complete
unchanged inputs; unknown/external/time-dependent checks execute again. Stale
proof refreshes verification while preserving historical completion.

A floor runs the branch's own copies of the checks, so a loosened one still
passes. `fast` and `strict` floors therefore first compare the branch with the
commit where it left its base: the one given to `spec-worktree.sh --base`, else
`base_branch:`, else the default. `changed-checks.txt` in the floor's folder lists
what the opponent should judge: the existing tests and gate scripts the branch
changed, and the check settings it changed or added. A `gate_checks` command that
the branch dropped or reworded and the base still has stops the floor (exit 3),
unless a planned task for that repository or a review follow-up (`T###r<n>`) lists
`.specify/stack.yml` under *Files:*.

The list goes by the usual file names, so a test kept elsewhere shows up only in
the diff. When there is nothing to compare with, as in a shallow clone, the floor
says so and carries on.

A branch cannot switch its own checks off. `off` counts when `spec.md` or
`.specify/stack.yml` already said so where the branch left its base (for a spec
first committed on its own branch: in that first version), or when it comes from
`git config` or the environment. If the branch's own edit did it, `spec-gate.sh
floor` and `round` stop (exit 3) and `spec-pr.sh` refuses (exit 4). To switch the
checks off while a branch is in progress, change the file on the base branch and
merge it, or run `git config sdd.verificationFloor off`: that covers the whole
repository, except where `spec.md` or `stack.yml` sets a floor.

With no earlier version to compare with, `off` counts and a notice says so. That
includes an umbrella spec's `spec.md`: it is in the hub, where only `floor` and
`round` compare it, and only while the hub is on a branch of its own.

The opponent retains every established blocker, stable Class, all known sites
and searched/unexamined scope. Root cause remains a separate process label.
Reality-check includes every AC and carries only validated unchanged prior PASS
rows; an executed suite does not decide semantic coverage. A reservation refusal
stops dispatch. Use --reconcile for interrupted reports; never reset history.
Models, separate gates and security-review authority retain their existing roles.
Measure actual usage or record unknown; compare cost alongside 14-day defects.

## Configurable verification modes

Deterministic verification is optional and configurable at four layers
(**precedence:** `SDD_VERIFICATION_*` env > `spec.md` frontmatter >
`.specify/stack.yml` > `git config` > mode default). Inspect the resolved
policy for any spec with:

```bash
bash scripts/spec-gate.sh mode "$SPEC"
```

| Mode | Default for | What runs |
|---|---|---|
| `fast` | **New specs** (`new-spec.sh`) | Git-native tree fingerprint (`ls-files --stage` + `diff-files` + untracked + O(N+D) awk filter + single batched `git hash-object --stdin-paths` + active spec semantic docs + declared `verification_inputs` / `verification_environment`, ~50ms). `spec-gate.sh round "$SPEC" "$GATE" --ensure-floor` (or `spec-gate.sh floor "$SPEC" --gate "$GATE"` + `round`) runs `sdd-analyze` (including FM/INV planning validation when tables exist), `spec-ac-coverage`, lightweight `spec-evidence`, and `gate_checks` once per unique tree state — **never** re-running every historical task's `*Verify:*`. Cache reuse is on by default (Reality-Check after an Opponent `CLEARED` reuses the floor in <0.1s) and each floor publishes a compact `FLOOR-*/summary.txt` receipt so gates cite passing output without re-running tests. Under `verification_floor: first-and-rc` (default in `fast`), Opponent round 2+ defers full `gate_checks` to Reality-Check. Stage checkpoints default to `off`. Workers use `spec-run.sh --from-task --no-tick --summary --return` (emits a verified `Verification-Return: fast` receipt, zero snapshots) + `spec-gate.sh accept` (~20ms, mutex-locked for parallel `[P]` safety); single-task CLI runs can also tick directly via `spec-run.sh --from-task --summary`. Reality-Check `READY` checks every `AC-###` in `spec.md`, and `spec-pr.sh` verifies sealed `CLEARED` + `READY` rounds and a current full-suite floor against `HEAD`. |
| `off` | Opt-out (`--verification off`), chosen outside the spec's branch | Lightweight classic workflow: `spec-run.sh --from-task --summary` ticks directly; `spec-gate.sh floor` and `spec-gate.sh checkpoint` skip immediately; `spec-gate.sh round` enforces `round_cap` without requiring a floor; `spec-pr.sh` checks `CLEARED` + `READY` in `STATUS.md`. |
| `strict` | Existing `verification_contract: 1` specs | Full cryptographic `vf_snapshot`, per-task `Verification-Return` + `spec-gate.sh accept`, strict stage checkpoints, canonical report grammar, and `vf_release_check`. |

Configure per-project in `.specify/stack.yml` (all keys optional):

```yaml
verification_mode: fast           # off | fast | strict
verification_floor: first-and-rc  # off | first-and-rc | before-gates
verification_rerun_tasks: false   # false | true  (re-run all [x] task Verify in floor/checkpoint)
verification_checkpoints: off     # off | configured | strict
verification_round_cap: 3         # 0 (unlimited) or positive integer
```

Or set machine/repository defaults with `git config` (use `--local` for one
repo, `--global` for all repos):

```bash
git config --global sdd.verificationMode fast          # off | fast | strict
git config --global sdd.verificationFloor first-and-rc # off | first-and-rc | before-gates
git config --global sdd.verificationRerunTasks false   # true | false
git config --global sdd.verificationCheckpoints off    # off | configured | strict
git config --global sdd.verificationRoundCap 3         # 0 or positive integer
```

Override for a single new spec with
`scripts/new-spec.sh --verification off|fast|strict "<title>"`, or for a single
command via `SDD_VERIFICATION_MODE`, `SDD_VERIFICATION_FLOOR`,
`SDD_VERIFICATION_RERUN_TASKS`, `SDD_VERIFICATION_CHECKPOINTS`, or
`SDD_VERIFICATION_ROUND_CAP`. Pass `--ensure-floor` to `spec-gate.sh round` to
run/reuse the floor and reserve the round in one command, and `--force-suite`
to `spec-gate.sh floor` (or `round --ensure-floor --force-suite`) to run
`gate_checks` even when `first-and-rc` would defer them.

## Protect the checks

The floor runs the tests and `gate_checks` of the spec's own branch, so an
agent that can edit them can make them pass. Implementers are told not
to delete, skip or relax existing tests and check configuration unless the task
asks for it, and the opponent looks for loosened ones. Only your repository host can
enforce it: list the test folders, `.specify/stack.yml`, the CI configuration and
`CODEOWNERS` itself in `CODEOWNERS`, and require a code-owner review before merge.

GitHub doesn't let authors approve their own pull requests. If you work alone,
put the rule in a ruleset with the repository admin role on its bypass list, set
to "For pull requests only", and merge on the pull request page yourself. An
agent signed in as you has the same bypass; `/sdd:review` tells it never to use
`--admin`.
