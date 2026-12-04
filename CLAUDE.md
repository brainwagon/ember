Ember is a header library (`include/ember/`): a Scene is one `.cu`
file built with `bin/ember-build SCENE.cu -o BINARY`.  The Scene
interface is documented at the top of `include/ember/run.h` (host)
and `include/ember/kernel.cuh` (device hooks).

## Skills

`skills/ember-scene`, `ember-render`, `ember-diagnose` and
`ember-zones` teach an agent to write, render, debug and light a
Scene; `skills/install.sh` links
them into `~/.claude/skills/` (run it after a fresh clone).  When
Ember's interface, options, limits or measured speeds change, update
the skills and run `skills/check.sh`: a skill that says something
false is worse than none.

## Agent skills

### Issue tracker

Issues live in GitHub Issues on `brainwagon/ember`, worked with
the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The five default labels: `needs-triage`, `needs-info`,
`ready-for-agent`, `ready-for-human`, `wontfix`. See
`docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root.
See `docs/agents/domain.md`.
