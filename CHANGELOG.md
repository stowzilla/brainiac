# Changelog

## Unreleased

- Session lookups run as the agent ran. `session_list_command` now runs under the dispatch's env (agent env plus profile) and in its working directory, both when a finished run's session id is captured and when `resume_viable?` checks a stored id. Before, it ran in the server's own directory under the server's env, so a card on a non-default profile stored some unrelated session from the default account and every follow-up crashed on resume (`Session ... not found`). A list that names directories no longer falls back to another directory's session. `resume_viable?` takes an optional `profile:`; without it the work item's stored profile is used.
- Plain-worded prompts. PROMPT_CORE, the persona header and the cron notification prompt no longer mark rules as CRITICAL / MANDATORY / MUST / NEVER; each rule is stated once with its reason. The brain search before unfamiliar CLI tools and the "check your last message" step are now guidance instead of required steps. The filesystem-search rule is two lines on every host, with the macOS explanation added only when the server runs on macOS.
- Multi-machine support through a `brainiac-hub`. With a `hub` block in `brainiac.json`, the server checks in with the hub, runs a tunnel (or reports a fixed public URL), acknowledges hub deliveries before running them, and only the leader machine runs cron and the Discord gateways. New `brainiac hub` and `brainiac machines` commands, new `:hub_leader_acquired` / `:hub_leader_lost` hooks. Off unless configured. See `docs/multi-machine.md`.
- `brainiac report "<what is broken>"`: a one-way channel for unattended agents to flag a broken environment (expired token, missing binary, tool that fails on launch). Reports are appended to `~/.brainiac/environment-reports.jsonl`; the first report of a problem goes to the `report` notification target (falling back to `default`), repeats within a day are logged only. PROMPT_CORE and the cron prompts tell agents when to use it. Sessions now get `BRAINIAC_AGENT` and `BRAINIAC_SESSION` in their environment. `brainiac report --list` shows recent reports.

## 0.9.2 — 2026-11-02

- Add filesystem-search guardrail to PROMPT_CORE — forbids `find /`, `find ~`, `grep -r /`, and `locate`, which hang indefinitely on macOS (autofs, iCloud, sealed sim volumes). Teaches agents to use `gem which` / `Gem.loaded_specs` and scope `find` to known gem/repo roots with a depth limit.

## 0.9.1 — 2026-04-21

- Add subagent delegation section to PROMPT_CORE — teaches agents when/how to use `use_subagent` tool, with `brainiac list` for on-demand project discovery

## 0.9.0

- Add Pre-Post Comment Check and improve brain search topic extraction
- Include branch name in agent card completion comments
- Add branch name to fizzy PR merge comment
- Scope brain search mandate to non-standard CLI tools
