# Brainiac

Brainiac is a multi-agent orchestration layer for developer workflows. It manages agent identity, long-term memory, and prompt construction — then delegates communication channels to plugins. By managing personas, shared knowledge, and collaborative workflows via @mentions, Brainiac allows you to deploy and manage a unified fleet of AI experts directly from your CLI.

## How It Works

Brainiac is a core engine plus plugins. The core handles agent identity, brain (long-term memory), prompt construction, and dispatch. Plugins provide the communication channels — each one connects a different tool (Fizzy, GitHub, Discord, Zoho) to your agent fleet.

Install only the plugins you need:

```bash
brainiac install fizzy       # Card management
brainiac install discord     # Conversational bots
brainiac install github      # PR reviews, CI notifications
brainiac install zoho        # Email notifications and triage
brainiac install featureparity  # Agents take work from FeatureParity
```

Because each agent maintains its own unique persona and configuration, you can deploy a specialized team—all managed through `~/.brainiac/agents.json`. Project tracking is handled via `~/.brainiac/projects.json`, and because the system reloads configurations dynamically, you can iterate on your agent workflows in real-time without ever needing a restart.

### Events (via plugins)

Each plugin adds its own webhook routes and event handling. Here's what's available when plugins are installed:

| Source    | Event               | Plugin Required | What Happens                                                              |
| --------- | ------------------- | --------------- | ------------------------------------------------------------------------- |
| Fizzy     | Card assigned       | `brainiac-fizzy` | Creates worktree, maps card to branch, spawns assigned agent             |
| Fizzy     | Card published      | `brainiac-fizzy` | Duplicate detection via trigram similarity + semantic search              |
| Fizzy     | @mention in comment | `brainiac-fizzy` | Routes to the mentioned agent (even on another agent's card)             |
| Fizzy     | Follow-up comment   | `brainiac-fizzy` | Runs card's assigned agent in existing worktree                          |
| GitHub    | PR review submitted | `brainiac-github` | Agent addresses review feedback                                         |
| GitHub    | PR comment          | `brainiac-github` | Agent responds to PR feedback                                           |
| GitHub    | PR merged to main   | `brainiac-github` | Cleans up worktree, emits hooks for card plugins                        |
| GitHub    | Issue opened        | `brainiac-github` | Logged for tracking (no agent dispatch)                                 |
| GitHub    | Workflow run        | `brainiac-github` | Notifies on CI failures and deploys                                     |
| Discord   | @bot mention        | `brainiac-discord` | Each agent has its own bot — @mention routes directly, conversational   |
| Zoho Mail | Incoming email      | `brainiac-zoho` | Rule-based matching, notifies via Discord or triages to card             |
| FeatureParity | Start work / agent tagged | `brainiac-featureparity` | Picked agent implements the requirement, or answers the comment, in an `fp-<slug>` worktree |

### Inline Tags

All four channels support inline tags in message/comment text. Tags are stripped before reaching the agent prompt.

| Tag                                                                           | Fizzy | Discord | GitHub | Description                                                                                           |
| ----------------------------------------------------------------------------- | ----- | ------- | ------ | ----------------------------------------------------------------------------------------------------- |
| `[project:XYZ]`                                                               | —     | ✓       | —      | Override which project the agent works in (Discord only — Fizzy uses card tags, GitHub uses the repo) |
| `[opus]` `[sonnet]` `[haiku]` `[deepseek]` `[minimax]` `[minimax21]` `[qwen]` | ✓     | ✓       | ✓      | Override the model for this dispatch                                                                  |
| `[worktree:branch-name]`                                                      | ✓     | ✓       | —      | Direct the agent to a specific worktree/branch (legacy syntax)                                        |
| `[branch:branch-name]`                                                        | ✓     | ✓       | ✓      | Target an existing branch — reuses its worktree if a work item exists                                 |
| `[workitem:wi-abc123]`                                                        | ✓     | ✓       | ✓      | Target a specific work item by ID — agent works in its worktree                                       |
| `[plan]`                                                                      | ✓     | ✓       | —      | Activate planning mode — agent gathers requirements before coding                                     |
| `[fork]` `[fork:topic]`                                                       | —     | ✓       | —      | Fork conversation to a new thread — starts unbound (no worktree until implementation)                 |

Model keys come from the project's `allowed_models` config. Fizzy also supports model selection via card tags (e.g. adding an `opus` tag to the card).

### Conversation Branching (Discord)

Sometimes you want to spin off a tangent without polluting the current conversation's context. Brainiac supports two ways to branch:

**🌿 Reaction** — React with 🌿 on any message to fork from that point. The message becomes the root of a new thread.

**`[fork]` Tag** — Include `[fork]` or `[fork:topic]` in your message to immediately branch:

```
@Galen [fork:belt-bug] Hey, unrelated to what we're working on, but I think belt deploy has a bug...
```

Both methods create a new thread that starts **unbound** — no worktree, no project lock-in. The agent can discuss, search brain, and read files across any registered project. When you ask for actual implementation work, the worktree is created at that point, scoped to the right repo.

This solves the "orphaned worktree" problem: if you notice a belt bug while working on brainiac, the branch doesn't create a useless brainiac worktree. The project is resolved when implementation starts.

The original conversation continues undisturbed. The branched thread gets its own memory file and context.

### Planning Mode

Add a `[plan]` tag to a Discord message or a `plan` tag to a Fizzy card to activate planning mode. Instead of jumping straight into implementation, the agent:

1. Asks clarifying questions to understand the problem, constraints, and desired outcome
2. Logs Q&A to its memory file for continuity across sessions
3. Generates a plan markdown file at `~/.brainiac/plans/card-<id>-plan.md`
4. Automatically creates Fizzy steps from the task breakdown

The agent stays read-only during planning — no code changes, no commits. Once the plan is finalized, the system creates Fizzy steps from each `### Task N: Title` heading in the plan file.

### Cross-Agent Mentions

Any agent can be tagged on any card. If Merlin is working card #42 and someone comments "@Sherlock what do you think?", Sherlock reviews the card and PR without touching Merlin's worktree. This enables patterns like:

- Engineer agent does the work, security agent reviews it
- One agent asks another for a second opinion
- A read-only agent (e.g. Robin) that reviews and comments but doesn't take over the card

#### Display Name Accuracy

Agents need to spell @mentions exactly (e.g. `@Robin` not `@robin`). The agent registry's `display_name` field handles this — every prompt includes an agent roster with the correct spelling:

```
## Agent Roster
When @mentioning other agents in Fizzy comments, use the EXACT spelling below.
  - @Sherlock
  - @Robin
  - @Merlin
```

Detection is case-insensitive (inbound `@robin` still matches Robin), but outbound mentions use the exact `display_name` from the registry.

#### Agent-to-Agent Loop Prevention

When agents can tag each other, infinite loops become possible (Sherlock tags Robin, Robin tags Sherlock back, forever). Brainiac prevents this with layered defenses:

1. **Dispatch depth limit** — a per-card counter tracks agent-to-agent hops since the last human comment. Default max depth is 10: Human → Agent A → Agent B → ... is allowed up to the limit. The counter resets when a human comments on the card, and expires after 1 hour of no human activity.

2. **Prompt instruction** — cross-agent review prompts explicitly tell the dispatched agent not to @mention other agents. It can suggest involving someone in plain text, but not with `@Agent` syntax.

3. **Existing defenses** — `session_active?` prevents concurrent runs on the same card, `COMMENT_COOLDOWN` (60s) suppresses rapid-fire triggers, and self-comment filtering prevents an agent from triggering itself.

Tuning knobs in `lib/brainiac/sessions.rb`:

- `AGENT_DISPATCH_MAX_DEPTH` — max agent-to-agent hops (default: 10)
- `AGENT_DISPATCH_WINDOW` — seconds before depth resets without human activity (default: 3600)
- `GET /api/dispatch-depth` — debug endpoint showing current depth state per card

### Card Context Pre-Fetching

Before dispatching an agent, Brainiac pre-fetches the Fizzy card body and last 5 comments, injecting them directly into the prompt. This means agents don't need to make separate API calls to read the card — the context is already there. Results are cached for 60 seconds to avoid redundant fetches on rapid-fire triggers.

### Card Duplicate Detection

When a card is published or triaged, Brainiac checks for potential duplicates using two methods:

1. **Trigram similarity** — compares the new card's title against all indexed card titles using character trigram overlap
2. **Semantic search** — uses qmd to find cards with similar meaning, even if the wording differs

If matches are found above the similarity threshold, Brainiac posts a comment on the card listing the potential duplicates. The card index is stored at `~/.brainiac/card_index.json` and reindexed periodically via qmd.

### Pre-Post Comment Check

Before posting a response, agents re-fetch the source (Fizzy card comments or GitHub PR comments) to catch any new messages that arrived while they were working. If a human added context, changed requirements, or asked for adjustments mid-session, the agent incorporates that before posting — avoiding stale or outdated responses.

This applies to Fizzy and GitHub channels. Discord uses a different mechanism (session supersede) where follow-up messages within 60 seconds kill the previous run and restart with updated context.

### Pre-Comment Reflection

Before writing any comment, agents go through a mandatory reflection ritual:

1. React with 🧠 to signal reflection
2. Query their persona collection for communication style and the triggering user
3. Decide whether persona or knowledge needs updating
4. Update brain files (or consciously skip) and run `qmd update`
5. React with a situational emoji (🎉, 💪, 🤔, 😅, 🔥, etc.)
6. Write the comment in their unique voice

This compounds over dozens of sessions into a rich understanding of each person and codebase.

## Setup

### Installation

```bash
gem install brainiac
```

This installs the `brainiac` binary to your gem bin path (just like `rails`, `rspec`, etc.). Ensure your gem bin directory is on your `PATH` — it typically is if you're using a Ruby version manager.

### Quick Start (New Machine)

From zero to an agent you can @mention in Discord:

```bash
gem install brainiac
brainiac setup                    # ~/.brainiac/ dirs, example configs, CLI providers
brainiac install discord          # plus any of: fizzy, github, zoho, basecamp
cd ~/Code/my-app && brainiac register
brainiac server --daemon

brainiac agent create Quill --local --avatar ~/quill.png --icon 🪶
```

`agent create` walks you through the rest: it opens `$EDITOR` for the agent's persona, asks for a role, then lets each installed plugin set up its part (for Discord that's one pasted bot token). The bot comes online without a restart. See [Adding an Agent](#adding-an-agent) for what each step does. (If you gave `brainiac setup` a first agent name, finish that agent with `brainiac agent setup <key>` instead.)

Make sure the [prerequisites](#prerequisites) are installed first, at least Ruby, an agent CLI, and qmd.

Each plugin also has its own setup/config commands (e.g. `brainiac discord default <project>`, `brainiac github setup`) and README.

### Adding an Agent

One command creates everything an agent needs:

```bash
brainiac agent create "Judge Dredd" --local \
  --avatar ~/dredd.png --icon ⚖️ \
  --description-file ~/dredd-style.md \
  --role-file ~/law-specialist.md
```

**Names.** Type the name the way people should see it, quoted if it has spaces. `Judge Dredd` is the display name (Discord username, Fizzy/Basecamp name, @mentions). `judge-dredd` is the key (agents.json, `persona/judge-dredd/`, `memory/judge-dredd/`, `brainiac agent setup judge-dredd`).

**What core writes**

| Input | Flag | Ends up in | If you leave it out |
|-------|------|------------|---------------------|
| Persona (how they talk) | `--description-file f`, `--description "text"`, `--description @f`, `--description -` | `brain/persona/<key>/style.md` | `$EDITOR` opens |
| Role (what they do) | `--role-file f.md` or `--role <existing>` (repeatable) | `roles/<name>.md`, `role` in agents.json | Pick existing roles by number, `n` for a new one in `$EDITOR`, blank to skip |
| Avatar | `--avatar pic.png` | `brain/persona/<key>/avatar.png` | Plugins skip the picture |
| Status bar icon | `--icon 🪶` | `waybar.json` (Omarchy bar, waybar, xbar) | Asked for an emoji |
| Email | `--email a@b.com` | agents.json `email` | `agent_email_template` in `brainiac.json`, e.g. `"agent+{key}@example.com"` |
| Local dispatch | `--local` | agents.json `local: true` | Agent is known but won't pick up work on this machine |

A `--role-file` keeps its file name: `law-specialist.md` becomes the `law-specialist` role, so the same file can be passed for several agents. Pass `--role <new-name>` to name it something else. If your persona or role file already has YAML frontmatter it's kept as-is.

**What the plugins do** (each installed plugin implements `on_agent_created`)

| Plugin | Automated | You do |
|--------|-----------|--------|
| discord | Bot username, avatar, app icon and description, Message Content intent, token saved to agents.json, `user_mappings`, invite link opened | Create the application in the developer portal (opened for you) and paste the bot token |
| fizzy | Name, avatar, `authorized_users`, `FIZZY_TOKEN` | Open the printed join link in a **private window**, sign up as the agent's email, create an access token and paste it |
| basecamp | Finds the person by name, or invites them by email after a confirm prompt; adds them to every mapped project, `bot_accounts` entry | Nothing |

Before each plugin runs you're asked `Set up basecamp for Judge Dredd? [Y/n]`. Answer up front with `--skip basecamp` or `--only discord,fizzy`; skips are saved on the agent. `--no-browser` (or `BRAINIAC_NO_BROWSER=1`) prints links instead of opening them.

**Finishing or changing an agent later**

```bash
brainiac agent setup judge-dredd                      # re-run every plugin; finished steps are skipped
brainiac agent setup judge-dredd --only fizzy         # just one plugin (also un-skips it)
brainiac agent setup judge-dredd --icon ⚖️ --only none # change the icon, no plugin steps
brainiac agent setup judge-dredd --role-file ~/r.md    # add a role
brainiac agent remove judge-dredd                     # remove from the registry and bars
```

`agent setup` also asks for a role or icon if the agent doesn't have one yet. With the server running, a new or changed token is picked up without a restart.

Writing a plugin that should take part in this? See "Agent Onboarding (`on_agent_created`)" in [skills/brainiac-plugins/SKILL.md](skills/brainiac-plugins/SKILL.md). `brainiac plugin new` scaffolds the hook for you.

### Prerequisites

| Dependency | Required | Install |
|------------|----------|---------|
| Ruby 3.4+ | Yes | [mise](https://mise.jdx.dev), rbenv, or system |
| An AI agent CLI | Yes | [Kiro CLI](https://kiro.dev), [Grok CLI](https://x.ai), or any CLI that accepts prompts on stdin |
| [ngrok](https://ngrok.com) or [cloudflared](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/) | Yes | Webhook tunneling (cloudflared for [multi-machine](docs/multi-machine.md)) |
| [qmd](https://github.com/tobi/qmd) | For brain | `npm install -g @tobilu/qmd` (Node.js >= 22) |
| [Fizzy CLI](https://github.com/robzolkos/fizzy-cli) | For `brainiac-fizzy` | Card management |
| [GitHub CLI](https://cli.github.com) (`gh`) | For `brainiac-github` | PR/issue operations |
| [gum](https://github.com/charmbracelet/gum) | Optional | Manual worktree cleanup |

Brainiac is CLI-agnostic — configure your preferred agent CLI in `~/.brainiac/cli-providers/`. The project config determines which CLI provider to use per-project.

### Directory Structure

After setup, `~/.brainiac/` looks like:

```
~/.brainiac/
├── brainiac.json        # Core config (default_agent, default_cli_provider)
├── agents.json          # Agent registry (display names, tokens, role, local flag)
├── projects.json        # Registered projects
├── users.json           # Cross-platform user identity registry
├── plugins.json         # Installed plugins
├── waybar.json          # Status bar icons/colors per agent (Omarchy bar, waybar, xbar)
├── roles/               # Role definitions (<name>.md), assigned via agents.json "role"
├── cli-providers/       # One JSON per agent CLI (kiro, claude, codex, ...)
├── brain/
│   ├── knowledge/       # Shared technical knowledge (all agents)
│   ├── persona/         # Per-agent personality files (style.md, avatar)
│   └── memory/          # Per-agent session memory
├── handlers/            # Legacy custom webhook handlers
├── plans/               # Planning mode output
└── tmp/                 # Temp files, drafts, posted responses
```

Plugins add their own config files when installed (e.g. `discord.json`, `fizzy.json`, `github.json`, `zoho.json`).

### Step-by-Step Configuration

#### 1. Agent Registry (`~/.brainiac/agents.json`)

Maps agents to their identity and environment. Every agent that should dispatch on this machine needs an entry here with `"local": true`. `brainiac agent create` writes these entries for you (see [Adding an Agent](#adding-an-agent)); this is what one looks like:

```json
{
  "sherlock": {
    "display_name": "Sherlock",
    "local": true,
    "env": {
      "FIZZY_TOKEN": "fizzy_abc...",
      "DISCORD_BOT_TOKEN": "Bot_abc..."
    }
  }
}
```

See [Multi-Agent Setup](#multi-agent-setup) for full details.

#### 2. CLI Providers (`~/.brainiac/cli-providers/`)

Configure which AI CLI to use for dispatching agents. Each provider is a JSON file. A minimal provider needs only a `binary`; everything else has sensible defaults:

```json
{
  "binary": "kiro-cli",
  "default_args": "chat --trust-all-tools --no-interactive",
  "agent_flag": "--agent",
  "model_flag": "--model",
  "prompt_mode": "stdin",
  "resume_flag": "--resume",
  "models": { "sonnet": "claude-sonnet-4.6", "auto": "auto" }
}
```

All supported fields (see `templates/cli-providers/*.json.example` for complete, working examples):

| Field | Default | Purpose |
|-------|---------|---------|
| `binary` | — (required) | The CLI executable, e.g. `kiro-cli`, `codex`, `grok`, `claude` |
| `default_args` | `""` | Args that put the CLI in non-interactive/trust mode |
| `agent_flag` | `"--agent"` | Flag that passes the agent identity; set to `null` to suppress (see table below) |
| `model_flag` | — | Flag that selects the model, e.g. `--model`. Omit if the CLI has no model switch |
| `agent_model` | — | Default model alias when a message doesn't specify one |
| `models` | — | Map of friendly alias → real model id (e.g. `"opus" => "claude-opus-4.5"`). `auto` is conventional |
| `prompt_mode` | `"stdin"` | `"stdin"` pipes the prompt in; `"flag"` passes it via `prompt_flag` |
| `prompt_flag` | — | When `prompt_mode` is `"flag"`, the flag that takes the prompt file (e.g. `--prompt-file`) |
| `effort_flag` | — | Reasoning-effort flag (e.g. `--effort`); pair with `efforts` |
| `efforts` | — | Allowed effort levels, e.g. `["low","medium","high"]` |
| `resume_flag` | — | Flag to continue the last session (e.g. `--resume`, `-r`, `-c`) |
| `resume_args` | — | For subcommand-based resume (replaces `default_args`), e.g. codex `exec resume --last` |
| `session_dir` | — | Centralized session dir used to detect a prior session (e.g. `~/.claude/projects`) |
| `list_models_command` | — | Command that prints available models as JSON, used by `brainiac list-models` |
| `readonly_args` | — | Args used instead of `default_args` for read-only `ask_agent` calls (see below) |

The `agent_flag` field controls how agent identity is passed to the CLI. Different CLIs use different flags:

| CLI | `agent_flag` | Example command |
|-----|-------------|-----------------|
| Kiro CLI | `"--agent"` | `kiro-cli --agent sherlock chat --no-interactive` |
| Codex CLI | `"--profile"` | `codex --profile sherlock exec --sandbox workspace-write -` |
| Grok CLI | `null` | `grok --always-approve` (no agent identity passed) |
| Claude Code | `null` | `claude -p --allow-dangerously-skip-permissions` (identity rides in via stdin) |

Set `agent_flag` to `null` to suppress passing the agent name entirely (for CLIs that don't support persona switching).

`readonly_args` is optional. It replaces `default_args` when a plugin asks an agent something with `readonly: true` (see [Asking an agent from a plugin](#asking-an-agent-from-a-plugin)), so it must only allow tools that read:

| CLI | `readonly_args` |
|-----|-----------------|
| Kiro CLI | `chat --no-interactive --trust-tools=fs_read` |
| Claude Code | `-p --restricted --strict-mcp-config --no-session-persistence --tools Read,Grep,Glob` |

A provider without `readonly_args` can't be used read-only; the call fails instead of falling back to `default_args`.

`stream_args` and `stream_format` are optional and give you a live agent log for CLIs that otherwise print nothing until they exit. `claude -p` is one: by default it prints only the final answer. `stream_args` is added only to background dispatches that write to a log (never `ask_agent`, which needs plain text). `stream_format` sends the output through a formatter that turns the JSON events into readable lines: assistant text, `▸ Bash: git status` for each tool call, and a closing `--- done · 14 turns · 6m12s · $0.82` line.

```json
"stream_args": "--output-format stream-json --verbose",
"stream_format": "claude"
```

`claude` is the only `stream_format` so far. Lines that aren't JSON pass through unchanged.

`subagents` is optional and writes the "Subagents" section of the agent's prompt. `tool` is the CLI's subagent tool, `usage` lines become how-to bullets, and `models` maps each job to a cheaper model. The session's own model (the `[fable]`/`[opus]` tag) stays the orchestrator: it plans, decides and reviews, and hands research and well-specified labor down a tier. A provider without the block gets no Subagents section, so an agent is never told to call a tool its CLI doesn't have.

```json
"subagents": {
  "tool": "Agent",
  "models": { "research and file sweeps": "haiku", "well-specified implementation": "sonnet" },
  "usage": ["Pass `model` (`haiku`, `sonnet`, `opus`, `fable`) to pick the tier. Omit it and the subagent runs on your model."]
}
```

Which provider runs is decided in this order: a `[cli:X]` tag, the agent's `cli_provider` in `agents.json`, the project's `cli_provider`, then `default_cli_provider` in `brainiac.json`. With none of those set, brainiac uses the `AGENT_CLI` env var, or kiro-cli.

#### Asking an agent from a plugin

`run_agent` starts a session and returns straight away. When a plugin needs the agent's answer back (for example to decide whether an incoming report is a bug), it calls `ask_agent`, which waits and returns the reply text:

```ruby
reply = ask_agent(prompt, project_config: PROJECTS["my-app"], project_key: "my-app",
                          readonly: true, topic: "bug triage", timeout: 300)
```

- The agent and CLI resolve the same way as `run_agent`: `agent_name:`, else the project's `agent_name`, else the default agent.
- `brain: true` (the default) puts the agent's role, persona and brain knowledge ahead of the prompt. `topic:` seeds the knowledge search.
- `readonly: true` runs the provider's `readonly_args`. Use it whenever the prompt contains text from outside (webhooks, emails, public forms).
- It raises `AskAgentError` on a timeout, a CLI failure, or a read-only request to a provider without `readonly_args`.

Brainiac ships with example providers during setup. Your project config references which provider to use.

#### 3. Environment Variables

Most config lives in JSON files now. The default agent is set in `brainiac.json`:

```json
{ "default_agent": "Sherlock", "default_cli_provider": "kiro" }
```

`default_cli_provider` is the CLI used when neither the agent nor the project names one (see [CLI Providers](#2-cli-providers-brainiaccli-providers)).

The default agent can also be set via environment variable (takes precedence):

```bash
export AI_AGENT_NAME="Sherlock"
```

#### 4. Register Projects

```bash
cd ~/Code/marketplace && brainiac register
cd ~/Code/brainiac && brainiac register
brainiac list
```

The CLI prompts for project key, Fizzy tags, GitHub repo, and agent CLI settings.

Set a default project (used as fallback when no tags match):

```bash
brainiac projects default myproject
```

#### 5. Initialize Brain

```bash
brainiac brain init Sherlock
```

This creates the directory structure, sets up qmd collections, and indexes everything.

#### 6. Install Plugins

```bash
brainiac install discord     # Discord bots
brainiac install fizzy       # Fizzy card management
brainiac install github      # GitHub webhooks
brainiac install zoho        # Zoho Mail
brainiac install featureparity  # FeatureParity requirements
```

Each plugin has its own setup command (e.g. `brainiac github setup`) and documentation. See [Plugins](#plugins-gem-based-handlers) for details.

#### 7. Configure Webhooks

Each plugin provides its own webhook endpoint. Point your tools at your ngrok URL:

- **Fizzy:** `https://your-ngrok.ngrok-free.app/fizzy/<board-key>` (see `brainiac fizzy setup`)
- **GitHub:** `https://your-ngrok.ngrok-free.app/github` (see `brainiac github setup`)
- **Zoho:** `https://your-ngrok.ngrok-free.app/zoho` (see `brainiac zoho setup`)
- **FeatureParity:** `https://your-ngrok.ngrok-free.app/featureparity`, set as each agent's wake-up address in FeatureParity (see `brainiac featureparity setup`)

#### 8. Start

```bash
brainiac server    # Start and tail logs (Ctrl+C to detach, server keeps running)
ngrok http 4567     # Terminal 2
```

## Multi-Agent Setup

This is the core of Brainiac. Each machine runs one receiver that can dispatch multiple agents.

### Architecture

```
Andy's Linux box                    Adam's macOS
┌─────────────────────┐            ┌─────────────────────┐
│ brainiac server     │            │ brainiac server     │
│                      │            │                      │
│ ~/.brainiac/        │            │ ~/.brainiac/        │
│   agents.json        │            │   agents.json        │
│   (sherlock, robin)    │            │   (merlin, jane)     │
│   cli-providers/     │            │   cli-providers/     │
│     kiro.json        │            │     kiro.json        │
└─────────────────────┘            └─────────────────────┘
         │                                   │
         └──── same Fizzy board + GitHub ────┘
```

Both machines receive the same webhooks. The agent registry (`~/.brainiac/agents.json`) controls which agents are local — only agents marked `"local": true` will be dispatched on that machine.

### One fleet, several machines

The setup above gives each machine its own agents. To run the *same* agents on several machines (a desktop, a mini-PC, a GPU box) without two of them answering the same event, put a hub in front: webhooks go to the hub, and the hub pushes each one to a single machine. See [docs/multi-machine.md](docs/multi-machine.md).

```bash
brainiac hub setup --url <hub url> --token <node token> --machine mini --tunnel cloudflared
brainiac machines     # who is online, who holds Discord and cron
```

### Step 1: Agent Registry

`brainiac agent create` writes the entry, persona, role and plugin tokens for you (see [Adding an Agent](#adding-an-agent)). The rest of this section explains what it produces, in case you want to edit it by hand.

The agent registry at `~/.brainiac/agents.json` is the authority for agent identity. This serves four purposes:

1. **Per-agent environment variables** — any env var can be set per-agent via the `env` hash (e.g. `FIZZY_TOKEN`, `DISCORD_BOT_TOKEN`, custom vars)
2. **Display name mapping** — agents know the exact spelling for @mentions (e.g. `Robin` not `robin`)
3. **Discord bot tokens** — agents with `DISCORD_BOT_TOKEN` in their env get their own Discord bot
4. **Local flag** — agents marked `"local": true` pick up card assignments on this machine

```json
{
  "sherlock": {
    "display_name": "Sherlock",
    "local": true,
    "env": {
      "FIZZY_TOKEN": "fizzy_abc...",
      "DISCORD_BOT_TOKEN": "Bot_abc..."
    }
  },
  "robin": {
    "display_name": "Robin",
    "env": {
      "FIZZY_TOKEN": "fizzy_xyz...",
      "DISCORD_BOT_TOKEN": "Bot_xyz..."
    }
  },
  "merlin": {
    "display_name": "Merlin"
  }
}
```

Keys are lowercase lookup keys (normalized: non-alphanumeric chars become hyphens). `display_name` is the exact name used for @mentions and on every platform (Discord, Fizzy, Basecamp). The `env` hash is injected into the spawned agent process — every key/value pair becomes an environment variable.

The `local` flag controls which agents pick up card assignments on this machine. Agents without `"local": true` are still known for mention detection, display names, tokens, and cross-agent interactions — they just won't pick up card assignments. The default agent (from `AI_AGENT_NAME` or `brainiac.json`) is always considered local.

Agents without an `env` block (like Merlin above on a Linux box) still appear in the agent roster so local agents spell @mentions correctly.

The registry reloads on every webhook and via `POST /api/reload`.

### Step 2: Seed Agent Persona and Knowledge

Agents get their personality from persona files and their technical context from knowledge files. These live in the brain directory and are indexed by qmd for semantic search.

#### Persona

Each agent needs at least one persona file. `brainiac agent create` writes `style.md` from `--description-file` or `$EDITOR`. To create one by hand:

```bash
# Create persona file for your agent
mkdir -p ~/.brainiac/brain/persona/sherlock
cat > ~/.brainiac/brain/persona/sherlock/style.md << 'EOF'
---
name: sherlock-persona
description: Persona voice for Sherlock.
---
# Sherlock — Persona
Gruff, no-nonsense, direct, practical, a little cynical. Zero corporate fluff.
Keep responses tight and technical.
EOF

# Index it
qmd update
```

The persona only affects comments — agents do their actual work (coding, debugging, etc.) without any persona influence.

#### Knowledge

Shared knowledge goes in `~/.brainiac/brain/knowledge/`. This is where you put project conventions, tool docs, coding patterns — anything all agents should know:

```bash
mkdir -p ~/.brainiac/brain/knowledge/tools
cat > ~/.brainiac/brain/knowledge/tools/fizzy.md << 'EOF'
# Fizzy CLI Reference
fizzy card list — list cards
fizzy comment create --card 123 --body "<p>Hello</p>" — post a comment
EOF

qmd update
```

Agents also update knowledge themselves during sessions (when they learn something significant), but seeding it with your project's conventions and tool docs gives them a head start.

### Step 3: Initialize Each Agent's Brain

```bash
brainiac brain init              # Default agent (from brainiac.json or AI_AGENT_NAME)
brainiac brain init SecurityBot  # Additional agent
brainiac brain list              # Verify all agents
```

This creates the directory structure, sets up qmd collections, and indexes everything. Run this after you've placed your persona and knowledge files (`agent create --local` already does it for the new agent).

### How Dispatch Works

When a webhook arrives:

1. **Card assigned** — the receiver checks if any assignee matches a local agent name. Only agents marked `local` pick up assignments — this prevents multiple machines from dispatching the same card.
2. **@mention in comment** — the receiver detects which agent is mentioned (e.g. `@Sherlock`, `@SecurityBot`). If the mentioned agent differs from the card's assigned agent, it's a cross-agent review — the mentioned agent reviews without a worktree. Non-local agent mentions are ignored.
3. **Follow-up comment (no mention)** — the card's assigned agent handles it.

The command dispatched is determined by your project's `agent_cli` config (from `cli-providers/`). For example with kiro-cli:

```bash
kiro-cli --agent sherlock chat --trust-all-tools --no-interactive
```

The exact command structure depends on your CLI provider configuration.

## Brain (Long-Term Memory)

Agents have persistent memory powered by [qmd](https://github.com/tobi/qmd):

| Part      | Location                              | Scope                     | Purpose                                                     |
| --------- | ------------------------------------- | ------------------------- | ----------------------------------------------------------- |
| Knowledge | `~/.brainiac/brain/knowledge/`       | Shared across all agents  | Project conventions, patterns, architecture decisions       |
| Memory    | `~/.brainiac/brain/memory/<agent>/`  | Per-agent, per-card files | Session history — decisions, questions, work status         |
| Persona   | `~/.brainiac/brain/persona/<agent>/` | Per-agent                 | Communication style, tone — only used when writing comments |

Each part gets its own qmd collection:

- `brainiac-knowledge` — shared knowledge
- `sherlock-memory`, `merlin-memory` — per-agent card memory
- `sherlock-persona`, `merlin-persona` — per-agent persona

Knowledge is automatically queried and injected into every prompt. Memory is read/written at the start/end of each session. Persona stays out of work context — agents only query it during pre-comment reflection.

After every agent session completes, `qmd update` runs automatically as a safety net (agents are told to do this themselves, but don't always remember).

To seed the brain, create markdown files directly in the appropriate directories and run `qmd update`. See the [Multi-Agent Setup](#multi-agent-setup) section for examples.

### Git Sync

The brain directory (`~/.brainiac/brain/`) can be backed up as a git repo. If a `.git` directory is detected inside the brain, Brainiac automatically syncs:

- **Pull** at the start of every session (before building brain context), with a 30-second debounce to avoid hammering on rapid-fire triggers
- **Push** after every agent session completes (Fizzy, GitHub, and Discord)

This keeps brains in sync across machines. If your co-founder runs their own brainiac with different agents, both machines share the same knowledge and memory through the repo.

```bash
cd ~/.brainiac/brain
git init
git remote add origin git@github.com:yourorg/brainiac-brain.git
git add -A && git commit -m "initial brain" && git push -u origin main
```

Conflicts are handled with `git pull --rebase --autostash`. If a rebase fails (rare — the files are markdown), it aborts cleanly and logs a warning. The push retries up to 3 times with exponential backoff.

## Discord Bot

Each agent gets its own Discord bot. Users @mention @Sherlock or @Robin directly in Discord — no shared bot, no agent name detection needed. No Fizzy card or worktree is created; the agent runs in the project's repo for read-only exploration, brain queries, and knowledge/persona updates.

All Discord bots run inside `brainiac server` as background threads — no separate processes to manage.

### Session Supersede

When a human sends a follow-up message within 60 seconds of triggering an agent, Brainiac kills the previous agent run and starts a new one with the updated context. This lets you correct typos or add context without waiting for the first run to finish. Draft files from the superseded session are cleaned up so stale responses are never delivered.

### Cancelling Agent Sessions

React with ❌ to any message that triggered an agent to immediately terminate that session:

1. User @mentions an agent → agent reacts with 👀 and starts working
2. User reacts with ❌ on that same message
3. Agent process is killed (SIGKILL)
4. Session removed from active sessions
5. Reactions update: 👀 → 🛑

### Setup

**For a new agent, use `brainiac agent create` (or `brainiac agent setup <key> --only discord` for an existing one).** It covers steps 1-3 below: it opens the developer portal, takes the pasted token, sets the bot's name, avatar and Message Content intent, and opens the invite link. The manual steps are here for reference.

#### Step 1: Create Discord Applications

Create one Discord application per agent at https://discord.com/developers/applications:

1. Click "New Application", name it after the agent (e.g. "Sherlock", "Robin")
2. Go to the "Bot" tab in the left sidebar
3. Under "Privileged Gateway Intents", enable **Message Content Intent** — this is required for the bot to read message text. Without it, all message content arrives as empty strings.
4. Optionally uncheck "Public Bot" if you don't want others to invite your bots

Repeat for each agent that needs a Discord bot.

#### Step 2: Generate Bot Tokens

Still on the "Bot" tab for each application:

1. Click "Reset Token" (or "Copy" if the token is still visible)
2. Copy the token immediately — Discord only shows it once
3. Store it somewhere safe temporarily

Register each token with Brainiac:

```bash
brainiac discord token sherlock "BOT_TOKEN_FOR_SHERLOCK"
brainiac discord token robin "BOT_TOKEN_FOR_ROBIN"
```

This adds `DISCORD_BOT_TOKEN` to the agent's `env` hash in `~/.brainiac/agents.json`. You can verify with:

```bash
brainiac agent <name> show
```

#### Step 3: Invite Bots to Your Server

Go to the "OAuth2" tab for each application:

1. Under "OAuth2 URL Generator", check the **bot** scope
2. Under "Bot Permissions", select:
   - View Channels
   - Send Messages
   - Embed Links
   - Attach Files
   - Read Message History
   - Add Reactions
   - Create Public Threads
   - Send Messages in Threads
   - Manage Threads
3. Copy the generated URL and open it in your browser
4. Select your server and authorize

The permission integer for these permissions is `326417632320`. You can also construct the invite URL manually:

```
https://discord.com/oauth2/authorize?client_id=YOUR_APP_ID&scope=bot&permissions=326417632320
```

Replace `YOUR_APP_ID` with the Application ID from the "General Information" tab. Repeat for each agent bot.

#### Step 4: Configure Project Mapping

Set a default project so bots know which repo to work in:

```bash
brainiac discord default marketplace
```

Optionally map specific channels to different projects:

```bash
brainiac discord map 1234567890 brainiac
```

To get a channel ID, enable Developer Mode in Discord (User Settings → Advanced → Developer Mode), then right-click a channel and "Copy Channel ID".

#### Step 5: Start the Server

```bash
brainiac server
```

All bots connect automatically as background threads. Check they're online:

```bash
brainiac discord status
```

You should see each bot listed as `connected` with a `user_id`. If a bot shows `error` or `disconnected`, double-check the token and that the Message Content intent is enabled.

### How It Works

When someone @mentions an agent's bot in Discord:

1. The bot reacts with 👀 — the agent identity comes from the bot itself, no detection needed
2. Dispatches the agent with a conversational prompt — no card, no worktree
3. The agent can read project files, search the brain, and update knowledge/persona
4. The agent writes its response to a temp file
5. The bot creates a thread off your message (named after the agent and your question) and posts the response there
6. Follow-up @mentions inside the thread continue the conversation in-thread

Use `[project:XYZ]` to target a specific project and `[opus]`/`[sonnet]`/`[haiku]` to override the model:

```
@Sherlock [project:brainiac] [opus] how does the webhook signature verification work?
```

Tags are stripped from the prompt — the agent only sees the question.

### Response Delivery

Agents write responses to draft files in `~/.brainiac/tmp/discord/draft/`. A background poller thread checks for completed drafts every 10 seconds and delivers them to Discord. Each draft has a `.meta.json` sidecar with delivery metadata (channel ID, agent, thread info). After successful posting, both files move to `~/.brainiac/tmp/discord/posted/`. This file-based approach survives server restarts — orphaned drafts are recovered by the poller.

### Forum Channel Support

Cron jobs targeting a Discord forum channel automatically create new forum posts instead of regular messages. The forum post title defaults to `<Agent> — <Date>` but can be customized with the `-t` flag on `brainiac cron add`.

### Configuration

Channel mappings and authorization are stored in `~/.brainiac/discord.json`:

```json
{
  "default_project": "marketplace",
  "owner_discord_id": "YOUR_DISCORD_USER_ID",
  "dashboard_token": "optional-token-for-web-dashboard",
  "channel_mappings": {
    "0987654321": { "project": "brainiac" }
  },
  "user_mappings": {
    "Andy": "123456789012345678",
    "Adam": "234567890123456789",
    "Merlin": "345678901234567890"
  },
  "authorized_role_ids": ["role-id"],
  "authorized_user_ids": ["user-id"],
  "giphy_api_key": "your-giphy-api-key"
}
```

`default_project` applies to any channel without a specific mapping. Channel mappings are optional overrides for when you want a specific channel tied to a specific project.

`owner_discord_id` identifies the server owner for admin-level notifications.

`dashboard_token` protects the web dashboard at `/dashboard` and the admin API under `/api/`. Requests made on the machine itself (the CLI, waybar) never need it. Any other request, including one that arrives through an ngrok or Cloudflare tunnel, must send it as `?token=` or `Authorization: Bearer`. With no `dashboard_token` set, remote requests to those paths are refused.

Run `brainiac token` to generate one and save it to `brainiac.json` (`brainiac token --rotate` replaces it), then `brainiac restart`.

Agents can flag a broken environment themselves. Every session is told about `brainiac report "<what is broken>"`, for things like an expired token, a missing binary, or a tool that fails on launch. Each report is appended to `~/.brainiac/environment-reports.jsonl`, and the first report of a given problem is sent to the `"report"` entry under `notifications` (or `"default"` if there is none). The same problem reported again within a day is logged but not sent again. `brainiac report --list` shows the last 20.

Refused attempts are logged as `[Security]`. To also be told about them, set the `NOTIFICATION_COMMAND` env var (for example `notify-send`) or add a `"security"` entry under `notifications`. Alerts are limited to one per ten minutes per kind.

`user_mappings` maps display names to Discord user IDs. This serves two purposes: agents use it to format proper `<@ID>` mentions (plain text `@Name` doesn't work in Discord), and the bot recognition system uses it to identify remote agent bots running on other machines. Add humans, remote agents, and anyone else the agents might need to mention. Get IDs by enabling Developer Mode in Discord and right-clicking a user.

Leave `authorized_role_ids` and `authorized_user_ids` empty to allow everyone in the server. Add IDs to restrict who can trigger agents.

`giphy_api_key` enables GIF support — agents can optionally include GIFs in conversational Discord responses. Get a free API key from [GIPHY Developers](https://developers.giphy.com/). Agents search via `GET /api/gif?q=search+terms` and paste the returned URL into their response; Discord auto-embeds it.

### CLI Commands

```bash
brainiac discord token <agent> <token>        # Set Discord bot token for an agent
brainiac discord owner <user-id>              # Set the owner's Discord user ID
brainiac discord default <project>            # Set default project for all channels
brainiac discord map <channel-id> <project>   # Override for a specific channel
brainiac discord config                       # Show current Discord config
brainiac discord status                       # Check bot status via server API
```

## Profiles (Multi-Account)

Profiles let you inject a named set of environment variables into an agent dispatch without standing up a separate agent. The canonical use-case is running different CLI accounts (e.g. two AWS accounts) from the same brainiac instance.

### How it works

Add a `[profile:name]` or `[p:name]` inline tag to any Discord message, Fizzy comment, or GitHub message. The matching profile's env is merged into the dispatch — same CLI, same agent, different credentials.

### kiro-cli: two env vars, two concerns

kiro-cli splits state across two independent dirs:

| Env var | What it controls | File |
|---------|-----------------|------|
| `XDG_DATA_HOME` | Auth store — tokens + which account you're logged into | `kiro-cli/data.sqlite3` |
| `KIRO_HOME` | Settings — `chat.defaultModel`, agents, MCP, permissions, steering | `settings/cli.json` |

Give each profile its own `KIRO_HOME` and each account gets its own `chat.defaultModel`. That's the clean way to run different accounts on different models — set each account's model once and let it drive.

### Configuration (`~/.brainiac/profiles.json`)

```json
{
  "q": {
    "env": {
      "XDG_DATA_HOME": "/home/you/.local/share",
      "KIRO_HOME": "/home/you/.kiro"
    },
    "default": true
  },
  "k+": {
    "env": {
      "XDG_DATA_HOME": "/home/you/.local/share/brainiac/k+",
      "KIRO_HOME": "/home/you/.kiro-accounts/k+"
    }
  }
}
```

Exactly one profile should be marked `"default": true` — it applies when no `[profile:X]` tag is present.

### Model selection

Model selection is a **cli-provider concern**, not a profile concern. kiro-cli accepts `--model <id>` per run, so the kiro-cli provider uses `"model_flag": "--model"`. A model tag (`[opus]`, `[sol]`, etc.) only affects that dispatch (and the thread/work item it was sent in). It never changes the account's saved `chat.defaultModel`, so other threads are unaffected.

Each account's `chat.defaultModel` (in its own `KIRO_HOME`) only applies when no model is resolved at all. Keep it set to a model that account can actually use.

**`settings_model_cmd` (legacy, avoid for kiro-cli):** for CLIs with no runtime model flag, a provider can set `"model_flag": ""` plus `"settings_model_cmd": [...]`, and brainiac runs that command before each tagged dispatch. That write is *persistent*: it becomes the account's default for every later dispatch, including unrelated threads. If a tag writes a model the default account doesn't have (e.g. `[sol]` landing on `q`), every untagged dispatch on that account fails with `The model '...' is not available`.

### Seeding a new KIRO_HOME

A fresh `KIRO_HOME` starts empty. brainiac dispatches with `--agent <name>`, so each home needs agent definitions or dispatches will fail. Symlink the shared bits from your real `~/.kiro` and keep only `settings/cli.json` per-account:

```bash
mkdir -p ~/.kiro-accounts/k+/settings
ln -s ~/.kiro/agents                    ~/.kiro-accounts/k+/agents
ln -s ~/.kiro/mcp.json                  ~/.kiro-accounts/k+/mcp.json
ln -s ~/.kiro/settings/permissions.yaml ~/.kiro-accounts/k+/settings/permissions.yaml
KIRO_HOME=~/.kiro-accounts/k+ kiro-cli settings chat.defaultModel claude-opus-5
```

Everything stays in sync with `~/.kiro` via the symlinks — only the model differs.

## Cron (Scheduled Tasks)

Agents can be dispatched on a schedule — daily standups, weekly summaries, periodic code reviews, whatever you want. Jobs are stored in `~/.brainiac/cron.json` and run in a background thread inside `brainiac server`.

Supports both recurring schedules (standard cron) and one-time scheduled tasks (natural language or ISO8601 timestamps).

Cron jobs can run in two modes:

1. **Agent mode** (default) — dispatches an agent with a prompt
2. **Script mode** — runs a script directly without an agent, output goes to Discord

### Adding a Job

```bash
# Agent mode (recurring schedules)
brainiac cron add -s "0 9 * * 1-5" -p marketplace "Summarize open cards and post a standup update"
brainiac cron add -s "@daily" -p brainiac -a Sherlock "Review recent commits and flag anything that needs attention"
brainiac cron add -s "0 17 * * 5" -p marketplace -d 1234567890 "Post a weekly summary to Discord"

# Script mode (no agent, direct execution)
brainiac cron add -s "0 8 * * 1-5" -p brainiac --script ~/.brainiac/scripts/daily-report.sh -d 1234567890

# One-time schedules (natural language)
brainiac cron add -s "tomorrow at 9am" -p marketplace "Reminder about priorities"
brainiac cron add -s "in 2 hours" -p brainiac "Follow up on PR review"
brainiac cron add -s "next monday at 3pm" -p marketplace "Weekly planning session"

# One-time schedules (ISO8601)
brainiac cron add -s "2026-02-27T09:00:00-05:00" -p marketplace "Specific deadline reminder"

# Recurring with repeat limit
brainiac cron add -s "0 9 * * *" -r 7 -p marketplace "Daily reminder for 7 days"

# Discord forum channel posting
brainiac cron add -s "@daily" -p marketplace -d 1234567890 -t "Daily Standup" "Post standup"
```

Flags:

- `-s` / `--schedule` — cron expression, shorthand, natural language, or ISO8601 timestamp
- `-p` / `--project` — project key (required)
- `-a` / `--agent` — agent name (defaults to `$AI_AGENT_NAME`, ignored in script mode)
- `-m` / `--model` — model override (`opus`, `sonnet`, `haiku`, `auto`, ignored in script mode)
- `-d` / `--discord` — Discord channel ID to post the response to
- `-t` / `--title` — forum post title (for forum channels)
- `-r` / `--repeat` — number of times to repeat (auto-disables after limit)
- `--script` — path to script (enables script mode, mutually exclusive with prompt)

### Script Mode

Script mode runs a script directly without dispatching an agent. This is useful for:

- Token savings (no LLM calls)
- Simple data aggregation and reporting
- Running existing shell scripts on a schedule

Requirements:

- Script must be executable (`chmod +x script.sh`)
- Script output (stdout) is captured and posted to Discord if `-d` is set
- Script runs in the project's repo directory
- No agent prompt or model selection needed

Example script (`~/.brainiac/scripts/daily-report.sh`):

```bash
#!/bin/bash
echo "=== Daily Report ==="
fizzy card list --column done --all --pretty | jq -r '.data[] | "[#\(.number)] \(.title)"'
```

### Managing Jobs

```bash
brainiac cron list             # List all jobs with status and last run time
brainiac cron remove <id>      # Remove a job
brainiac cron enable <id>      # Enable a paused job
brainiac cron disable <id>     # Pause a job without removing it
brainiac cron update <id> -s "42 13 * * 1-5"           # Update schedule
brainiac cron update <id> -c "1234567890"               # Update Discord channel
brainiac cron update <id> -t "New Title"                # Update forum title
```

### Schedule Format

**Recurring (standard cron):**

```
0 9 * * 1-5    # 9am weekdays
0 */4 * * *    # Every 4 hours
0 0 1 * *      # First of every month
@daily         # Midnight every day
@weekly        # Midnight every Sunday
```

**One-time (natural language):**

```
tomorrow at 9am
in 30 minutes
in 2 hours
next monday at 3pm
```

**One-time (ISO8601):**

```
2026-02-27T09:00:00-05:00
```

One-time jobs are automatically disabled after execution. They remain in the job list with a `[COMPLETED]` marker and can be removed manually. Repeat-limited jobs auto-disable after reaching their execution count.

### Discord Output

If `-d <channel-id>` is set, the output is posted to that Discord channel:

- **Agent mode**: Agent writes response to temp file, posted using agent's bot identity
- **Script mode**: Script stdout is captured and posted directly

If the target channel is a forum channel, a new forum post is created with a customizable title.

## Web Dashboard

Brainiac includes a web dashboard at `http://localhost:4567/dashboard` that shows active agent sessions, project status, and system health. From any other machine it needs the `dashboard_token` from `~/.brainiac/brainiac.json`; without one, remote access is refused.

## Monitoring

Brainiac includes a monitoring system that shows active agent sessions in your desktop status bar. A background daemon polls the server API and exposes state via a Unix socket that status bar plugins read from.

### How It Works

```
brainiac server → /api/status → monitor/daemon.rb → /tmp/brainiac-monitor.sock → xbar/waybar plugin
```

The monitor daemon starts automatically with `brainiac server`. It polls `/api/status` every 2 seconds and serves the current state to any client connecting to the Unix socket.

### Agent Display Config

Configure how agents appear in the status bar via `~/.brainiac/waybar.json`:

```json
{
  "agents": [
    { "name": "Sherlock", "emoji": "🛠️", "color": "green" },
    { "name": "Robin", "emoji": "🤖", "color": "blue" },
    { "name": "Merlin", "emoji": "🔧", "color": "pink" }
  ],
  "default_emoji": "❓",
  "schema_version": "1.0"
}
```

`brainiac agent create` asks for each new agent's icon (or pass `--icon ⚖️`).
Change one later with `brainiac agent setup <name> --icon <emoji>`.

### macOS (xbar)

Requires [xbar](https://xbarapp.com) (free, formerly BitBar).

```bash
ruby monitor/setup-xbar-plugin.rb     # One-time setup (symlinks plugin)
# Restart xbar to activate
```

When agents are active, their emojis appear in the menu bar. Click to see details (agent name, card/Discord context, elapsed time) and open log files.

### Linux (Waybar)

```bash
ruby monitor/setup-waybar-module.rb   # One-time setup
omarchy restart waybar                 # Restart waybar
```

See `docs/waybar-config.md` for detailed configuration.

## User Identity Registry

Brainiac maintains a centralized user identity registry at `~/.brainiac/users.json` that resolves identities across platforms (Discord, GitHub, Fizzy). This ensures agents know who they're talking to regardless of where the interaction happens.

### Structure

```json
{
  "users": [
    {
      "canonical_name": "Adam Dalton",
      "identities": {
        "discord": { "username": "fladamd", "user_id": "832331260088287242" },
        "github": { "username": "dalton" },
        "fizzy": { "username": "adam-dalton" }
      },
      "aliases": ["Andy"],
      "notes": "Primary user"
    }
  ],
  "schema_version": "1.0"
}
```

### Usage

```ruby
# Find by any identifier
user = find_user('fladamd')
name = canonical_name_for('fladamd')  # => "Adam Dalton"

# Filter by type
humans = human_users
agents = ai_agents
```

**API:**

```bash
curl http://localhost:4567/api/users                    # All users
curl http://localhost:4567/api/users?filter=humans      # Humans only
curl http://localhost:4567/api/users?filter=agents      # AI agents only
curl http://localhost:4567/api/users/fladamd            # Find by identifier
```

The registry reloads automatically on every webhook and via `POST /api/reload`.

## Work Items

Work items are the universal tracking unit in Brainiac — they connect a branch/worktree to one or more communication channels. A single work item can span Discord, Fizzy, and GitHub simultaneously.

### Structure

Work items are stored in `~/.brainiac/work_items.json`:

```json
{
  "wi-a1b2c3d4": {
    "id": "wi-a1b2c3d4",
    "branch": "fizzy-42-fix-login",
    "worktree": "/home/you/Code/marketplace--fizzy-42-fix-login",
    "project": "marketplace",
    "agent": "Sherlock",
    "sources": {
      "fizzy": { "card_internal_id": "uuid-here", "card_number": 42 },
      "github": { "prs": [{"number": 8, "url": "https://github.com/org/repo/pull/8"}] },
      "discord": { "thread_id": "1234567890" }
    }
  }
}
```

The **branch** is the universal join key. When any channel needs to find a work item, it looks up by branch name. This means:

- A Fizzy card assignment creates a work item with `sources.fizzy`
- When a PR is opened for that branch, `sources.github` is attached automatically
- A Discord `[branch:fizzy-42-fix-login]` message targets the same worktree

### Targeting Work Items

From Discord or any channel, use inline tags to target existing work items:

- **`[branch:branch-name]`** — find the work item for this branch, work in its worktree
- **`[workitem:wi-abc123]`** — target a work item by its ID directly

This enables cross-channel workflows without creating duplicate worktrees.

### Migration

The old format (keyed by Fizzy card internal ID) is automatically migrated on first read. No manual intervention needed — existing `work_items.json` files are transparently upgraded to the new source-agnostic format.

## Worktree Management

When a card is assigned, Brainiac creates a git worktree for the agent to work in. Two config files in the project root control how gitignored files are handled:

- **`.worktreeinclude`** — glob patterns for gitignored files to copy into the worktree (e.g. `.env`, config files)
- **`.worktreelink`** — glob patterns for gitignored directories to symlink instead of copy (e.g. `node_modules`, `vendor/bundle`)

After copying and symlinking, Brainiac runs the project hook `.brainiac/worktree-setup` if it exists (see below).

### Project Hooks

Projects can define lifecycle hooks as executable scripts in `.brainiac/` at the project root:

| Hook              | When It Runs                                | Environment                          |
| ----------------- | ------------------------------------------- | ------------------------------------ |
| `worktree-setup`  | After worktree creation + file sync         | `WORKTREE_PATH` set to worktree dir  |

Add hooks by creating executable scripts:

```bash
# .brainiac/worktree-setup
#!/bin/bash
cd "$WORKTREE_PATH"
bundle install --quiet
```

## Zoho Mail

Brainiac can receive Zoho Mail webhooks and route email notifications to Discord channels based on configurable rules.

### Setup

Create `~/.brainiac/zoho.json`:

```json
{
  "hook_secret": null,
  "default_discord_channel_id": "YOUR_DISCORD_CHANNEL_ID",
  "notify_as": "merlin",
  "rules": [
    {
      "label": "Item Sold",
      "enabled": true,
      "from_contains": "",
      "subject_contains": "sold",
      "body_contains": "",
      "exclude_words": [],
      "emoji": "💰",
      "discord_channel_id": null,
      "notify_as": null
    }
  ],
  "fallback": {
    "enabled": true,
    "label": "Unmatched Email",
    "emoji": "📬",
    "exclude_words": [],
    "discord_channel_id": null,
    "notify_as": null
  }
}
```

Rules are matched in order against incoming emails (from address, subject, body). Each rule can override the Discord channel and which agent bot posts the notification. The fallback rule catches anything that doesn't match a specific rule.

The `hook_secret` is auto-captured from Zoho's initial handshake request — no manual configuration needed.

**Webhook URL:** `https://your-ngrok.ngrok-free.app/zoho`

**Requires:** Discord integration must be enabled (at least one agent with a `DISCORD_BOT_TOKEN`).

## Plugins (Gem-Based Handlers)

Brainiac supports a plugin system that lets you extend functionality via Ruby gems. Instead of dropping handler files into `~/.brainiac/handlers/`, you install gems named `brainiac-<name>` that register themselves automatically at server startup.

### Installing Plugins

```bash
brainiac install discord       # Installs brainiac-discord gem + registers it
brainiac install fizzy         # Installs brainiac-fizzy gem + registers it
brainiac restart               # Restart server to load new plugins
```

This runs `gem install brainiac-<name>`, adds the plugin to `~/.brainiac/plugins.json`, and enables the handler.

You can also install a specific version:

```bash
brainiac install discord --version 0.0.25
```

### Managing Plugins

```bash
brainiac plugins               # List installed plugins with status
brainiac uninstall <name>      # Remove plugin from config (gem stays installed)
```

To fully remove the gem after uninstalling:

```bash
brainiac uninstall discord
gem uninstall brainiac-discord
```

### Configuration

Installed plugins are tracked in `~/.brainiac/plugins.json`:

```json
{
  "plugins": [
    { "name": "discord", "gem": "brainiac-discord", "installed_at": "2026-06-30T14:00:00-04:00" }
  ]
}
```

At server startup, `load_plugins!` iterates this list, requires each gem, and calls `.register(app)`.

### Creating a Plugin

Any Ruby gem named `brainiac-<name>` can be a Brainiac plugin. `brainiac plugin new <name>` generates a working skeleton (gemspec, module, CLI with an `on_agent_created` stub, tests, and a skill doc); the full contract is in [skills/brainiac-plugins/SKILL.md](skills/brainiac-plugins/SKILL.md). The gem must:

1. **Define a module** at `Brainiac::Plugins::<Name>`
2. **Implement `.register(app)`** — receives the Sinatra app instance for defining routes and starting threads

Example plugin structure:

```
brainiac-whatsapp/
├── lib/
│   ├── brainiac-whatsapp.rb              # Gem entry point (loaded by RubyGems)
│   └── brainiac/plugins/whatsapp/
│       ├── whatsapp.rb                   # Main module with .register(app)
│       ├── version.rb
│       ├── config.rb
│       ├── handler.rb
│       └── messages.rb
├── brainiac-whatsapp.gemspec
└── test/
```

Example `.register(app)` implementation:

```ruby
module Brainiac
  module Plugins
    module Whatsapp
      def self.register(app)
        app.get "/whatsapp" do
          # Webhook verification
        end

        app.post "/whatsapp" do
          # Handle incoming messages
        end

        Thread.new { start_background_poller }
      end
    end
  end
end
```

Plugins have full access to the Sinatra app — they can define routes, start background threads, access shared constants (`LOG`, `BRAINIAC_DIR`, etc.), and use all core Brainiac modules (agents, brain, sessions, etc.).

The `Brainiac::Plugins` namespace is defined in `lib/brainiac.rb`. Plugin module resolution is flexible — it tries PascalCase first (e.g., `whatsapp` → `Whatsapp`) and falls back to case-insensitive matching.

### Available Plugins

| Plugin | Gem | Description |
|--------|-----|-------------|
| discord | `brainiac-discord` | Per-agent Discord bots — conversational AI access via @mentions, threads, session supersede |
| fizzy | `brainiac-fizzy` | Fizzy card management — assignment, comments, @mentions, cross-agent reviews, duplicate detection, planning mode |
| github | `brainiac-github` | GitHub webhooks — PR reviews, PR comments, PR merges, CI workflow notifications, deploy tracking |
| zoho | `brainiac-zoho` | Zoho Mail webhooks — rule-based email notifications, AI triage, OAuth for content fetching |
| basecamp | `brainiac-basecamp` | Basecamp epic orchestration — card tables, review gates, epic branches |
| featureparity | `brainiac-featureparity` | FeatureParity — starts the agent picked for a requirement, answers comments that tag it, writes missing tests, reworks rejected proposals; verifies signed deliveries |

### Backward Compatibility

The old `~/.brainiac/handlers/*.rb` drop-in system still works. Custom handler files are loaded before gem plugins.

## Version Check

On startup, Brainiac checks if the local repo is behind `origin/master`. If it detects the local version is outdated, it logs a warning. This helps ensure agents are always running the latest code.

## Self-Restart

When an agent works on the brainiac project itself, the server automatically queues a restart. A background monitor thread checks every 30 seconds — once all active agent sessions finish, it stops the current server and spawns a new one. This ensures code changes agents make to brainiac take effect without manual intervention, and no running sessions are interrupted.

## CLI Reference

### Server

```bash
brainiac server                # Start and tail logs (Ctrl+C to detach, server keeps running)
brainiac server --daemon       # Background mode
brainiac stop                  # Stop
brainiac restart               # Restart
brainiac status                # Check if running
```

To inspect logs, read the log file directly — don't use `brainiac logs` (it streams indefinitely):

```bash
cat tmp/brainiac-server.log
tail -100 tmp/brainiac-server.log
```

### Projects

```bash
brainiac register              # Register current directory (interactive)
brainiac list                  # List all projects
brainiac projects default <key> # Set default project (fallback when no tags match)
brainiac show <key>            # Show project config
brainiac unregister <key>      # Remove a project
```

### Brain

```bash
brainiac brain init [agent]              # Initialize brain
brainiac brain status [agent]            # Show brain status
brainiac brain search <query>            # Search shared knowledge
brainiac brain search --persona <query>  # Search agent persona
brainiac brain list                      # List everything
```

### Agents

```bash
brainiac agent create <name> [flags]     # New agent + persona + role + plugin setup (see Adding an Agent)
brainiac agent setup <name> [flags]      # Finish/re-run plugin setup; change icon, avatar, email, role
brainiac agent remove <name>             # Remove from the registry
brainiac agent list                      # List agents
brainiac agent <name> show               # Show config (tokens redacted)
brainiac agent <name> env <KEY> <VALUE>  # Set an env var
```

### Roles

```bash
brainiac role list                         # Roles and who has them
brainiac role show <name>                  # Print a role
brainiac role create <name> [--from f] [--assign agent]  # New role ($EDITOR on a template)
brainiac role assign <agent> <role>        # Add a role to an agent
brainiac role unassign <agent> <role>      # Remove it
```

### Plugins

```bash
brainiac install <name>                  # Install a plugin gem (e.g., discord)
brainiac install <name> --version 0.2.0  # Install specific version
brainiac uninstall <name>                # Remove plugin from config
brainiac plugins                         # List installed plugins
```

## Project Configuration

Projects are stored in `~/.brainiac/projects.json`:

```json
{
  "marketplace": {
    "repo_path": "/home/you/Code/marketplace",
    "fizzy_tags": ["marketplace", "mp"],
    "github_repo": "yourorg/marketplace",
    "agent_cli": "kiro-cli",
    "agent_cli_args": "chat --trust-all-tools --no-interactive",
    "agent_model_flag": "--model",
    "agent_model": "auto",
    "allowed_models": {
      "opus": "claude-opus-4.6",
      "sonnet": "claude-sonnet-4.6",
      "haiku": "claude-haiku-4.5",
      "deepseek": "deepseek-3.2",
      "minimax": "minimax-m2.5",
      "minimax25": "minimax-m2.5",
      "minimax21": "minimax-m2.1",
      "qwen": "qwen3-coder-next",
      "auto": "auto"
    }
  }
}
```

### Model Selection

Override the default model per-dispatch:

- **Fizzy card tags:** Add `opus`, `sonnet`, `haiku`, `deepseek`, `minimax`, `minimax21`, or `qwen` as a tag on the card
- **Inline syntax (Fizzy, Discord, GitHub):** Include `[opus]`, `[sonnet]`, `[haiku]`, `[deepseek]`, `[minimax]`, `[minimax21]`, or `[qwen]` in your comment/message
- **Priority:** inline comment/message > card tags > project config > CLI default

Model keys are defined in the project's `allowed_models` config — you can add custom keys beyond the defaults.

## Prompt Customization

Prompts are layered in `lib/brainiac/prompts.rb`:

| Layer     | Constant                     | Included When                                                           |
| --------- | ---------------------------- | ----------------------------------------------------------------------- |
| Core      | `PROMPT_CORE`                | Every session — memory, brain, persona, reflection, communication rules |
| Channel   | `PROMPT_FIZZY_CHANNEL`       | Fizzy sessions — HTML formatting, fizzy reactions, screenshots          |
| Channel   | `PROMPT_DISCORD_CHANNEL`     | Discord sessions — Discord markdown, response file, mention syntax      |
| Channel   | `PROMPT_GITHUB_CHANNEL`      | GitHub sessions — GFM formatting, `gh api` reactions                    |
| Situation | `PROMPT_CARD_ASSIGNED`, etc. | Specific trigger type                                                   |

`render_prompt` composes: core + channel + situation. The `channel:` keyword defaults to `:fizzy`:

```ruby
render_prompt(PROMPT_CARD_ASSIGNED, vars, brain_context: ctx, agent_name: name)                  # Fizzy (default)
render_prompt(PROMPT_DISCORD, vars, brain_context: ctx, agent_name: name, channel: :discord)      # Discord
render_prompt(PROMPT_GITHUB_PR_REVIEW, vars, brain_context: ctx, agent_name: name, channel: :github)  # GitHub
```

| Placeholder                  | Description                                               |
| ---------------------------- | --------------------------------------------------------- |
| `{{CARD_NUMBER}}`            | Fizzy card number                                         |
| `{{CARD_TITLE}}`             | Card title                                                |
| `{{BRANCH}}`                 | Git branch name                                           |
| `{{CARD_INTERNAL_ID}}`       | Fizzy internal UUID                                       |
| `{{CARD_ID}}`                | Card number or internal ID                                |
| `{{CARD_AGENT}}`             | Agent assigned to the card (cross-agent reviews)          |
| `{{COMMENT_CREATOR}}`        | Comment author name                                       |
| `{{COMMENT_ID}}`             | Comment ID                                                |
| `{{COMMENT_BODY}}`           | Comment text                                              |
| `{{KNOWLEDGE_DIR}}`          | Path to shared knowledge                                  |
| `{{MEMORY_DIR}}`             | Path to agent's card memory (per-agent)                   |
| `{{PERSONA_DIR}}`            | Path to agent persona                                     |
| `{{PERSONA_COLLECTION}}`     | qmd collection name for persona                           |
| `{{AGENT_NAME}}`             | Agent name                                                |
| `{{AGENT_ROSTER}}`           | Formatted list of all agents with exact @mention spelling |
| `{{DISCORD_USER}}`           | Discord username (Discord only)                           |
| `{{CHANNEL_NAME}}`           | Discord channel name (Discord only)                       |
| `{{MESSAGE_BODY}}`           | Discord message content (Discord only)                    |
| `{{PROJECT_CONTEXT}}`        | Project info block (Discord only)                         |
| `{{RESPONSE_FILE}}`          | Path to write Discord response (Discord only)             |
| `{{DISCORD_MENTION_ROSTER}}` | Discord `<@ID>` mention mapping (Discord only)            |
| `{{PR_NUMBER}}`              | GitHub PR number (GitHub only)                            |
| `{{REVIEW_CONTEXT}}`         | Formatted review comments (GitHub only)                   |
| `{{WORKTREE_PATH}}`          | Worktree directory path (GitHub only)                     |

## API

```bash
curl http://localhost:4567/api/projects/marketplace         # Show specific project
curl http://localhost:4567/api/agents                       # List agents, roster with display names
curl http://localhost:4567/api/users                        # List all users
curl http://localhost:4567/api/users?filter=humans          # List only human users
curl http://localhost:4567/api/users?filter=agents          # List only AI agents
curl http://localhost:4567/api/users/fladamd                # Find user by any identifier
curl -X POST http://localhost:4567/api/reload               # Reload projects + agent registry + user registry
curl http://localhost:4567/api/brain                        # Brain status (default agent)
curl http://localhost:4567/api/brain?agent=Robin           # Brain status for specific agent
curl "http://localhost:4567/api/brain/search?q=ruby+style"  # Search knowledge
curl "http://localhost:4567/api/brain/search?q=tone&scope=persona&agent=Sherlock"  # Search persona
curl http://localhost:4567/api/card-index                   # Card duplicate detection index
curl http://localhost:4567/api/dispatch-depth               # Agent-to-agent loop prevention state
curl http://localhost:4567/api/discord                      # Discord bot status and config
curl "http://localhost:4567/api/gif?q=excited"              # Search for GIFs (requires giphy_api_key)
curl http://localhost:4567/api/cron                         # Cron jobs and thread status
curl http://localhost:4567/api/logs                         # Read log files
curl http://localhost:4567/api/status                       # Active agent sessions (used by monitor)
curl "http://localhost:4567/api/sessions/history?limit=25"  # Durable session history (survives restarts)
```

### Session History

`/api/status` returns only *live* sessions plus the last 10 finished ones held in memory
(wiped on every restart). For durable, restart-surviving history use
`GET /api/sessions/history?limit=N`, backed by an append-only JSONL log at
`~/.brainiac/session-history.jsonl`.

Every finished agent session is recorded with timing, identity (agent, CLI, model, source),
exit status, and — where the provider exposes it — **session heaviness**: context window
usage and credits spent. Heaviness is captured at completion time via a provider-specific
probe that is **declared in the provider config**, not hardcoded in brainiac. Add a
`heaviness_probe` block to `~/.brainiac/cli-providers/<name>.json`:

```json
"heaviness_probe": { "type": "kiro_sqlite", "db_path": "~/.local/share/kiro-cli/data.sqlite3" }
```

`type` selects the probe strategy and `db_path` points at the provider's local usage store,
so enabling/disabling a provider or moving its data store is pure JSON. kiro-cli ships with a
`kiro_sqlite` probe (reads its local conversation sqlite, read-only). A genuinely new storage
mechanism needs a small probe implementation in `lib/brainiac/session_history.rb`; providers
with no `heaviness_probe` simply record timing + identity. The file is trimmed to the most
recent 500 records.
```

## Development

Auto-restart on file changes:

```bash
ls brainiac receiver.rb lib/brainiac/*.rb lib/brainiac/handlers/*.rb | entr -r brainiac server
```

## Troubleshooting

**No projects found:** `brainiac list` to check, `brainiac path` to find config directory.

**Card not matching a project:** Verify the Fizzy card has a tag matching `fizzy_tags` in the project config. If no tags match, the default project is used (set with `brainiac projects default`).

**Agent not dispatching:** Check that the agent is in `~/.brainiac/agents.json` with `"local": true`. The registry determines which agents can be dispatched on this machine.

**Cross-agent mention ignored:** Both machines receive webhooks. Only the machine with the agent marked `"local": true` in `~/.brainiac/agents.json` will dispatch it.

**Agent commenting as wrong user:** Check `~/.brainiac/agents.json` has the correct `FIZZY_TOKEN` in the agent's `env` hash. The env is injected into the spawned agent process — verify with `curl http://localhost:4567/api/agents` to see the roster.

**Agent @mention not linking in Fizzy:** The `display_name` in `agents.json` must match the exact Fizzy account name (case-sensitive). Check `curl http://localhost:4567/api/agents` to see what the roster looks like.

**Agent-to-agent loop:** Shouldn't happen — dispatch depth is capped at 10 hops by default. Check `curl http://localhost:4567/api/dispatch-depth` to see current state. Adjust `AGENT_DISPATCH_MAX_DEPTH` in `lib/brainiac/sessions.rb` if needed.

**Brain not working:** `brainiac brain status` to check. Make sure qmd is installed (`npm install -g @tobilu/qmd`) and `brainiac brain init` has been run for each agent.

**Brain sync not pushing:** Check that `~/.brainiac/brain/` is a git repo with a remote configured. Look for `[Brain] Push failed` in the server logs. The most common cause is an SSH key issue — make sure the machine can `git push` from that directory.

**Discord bot not connecting:** Check `brainiac discord status`. Common causes: invalid token (reset it in the Discord Developer Portal and re-register with `brainiac discord token`), Message Content intent not enabled, or the `websocket-client-simple` gem not installed.

**Discord bot connects but ignores messages:** The Message Content intent must be enabled in the Discord Developer Portal (Bot tab → Privileged Gateway Intents). Without it, the bot receives empty message content and silently drops every message.

**Discord bot responds but in the wrong project:** Check your channel mapping with `brainiac discord config`. Messages use the channel-specific mapping first, then fall back to `default_project`. Override per-message with `[project:name]` in your Discord message. Set the default with `brainiac discord default <project>`.

**Discord model override not working:** Make sure the project has `allowed_models` configured (check with `brainiac show <project>`). The tag must match a key in `allowed_models` — e.g. `[opus]` matches `"opus": "claude-opus-4.6"`. If no project is mapped to the channel, model overrides have nothing to look up against.

**Discord "unauthorized" reaction (🚫):** The user isn't in `authorized_user_ids` or doesn't have a role in `authorized_role_ids` in `~/.brainiac/discord.json`. Leave both arrays empty to allow everyone.

**Duplicate Discord dispatches:** Check `~/.brainiac/agents.json` for duplicate entries with the same bot token under different key formats (e.g. `robin-hood` and `robin_hood`). Keys are normalized to lowercase with hyphens — duplicates after normalization cause multiple gateway connections.

**Worktree cleanup:** Automatic on PR merge. Manual: `cd /path/to/worktree && gd` (see shell helpers below).

**Zoho emails not arriving in Discord:** Zoho integration requires Discord to be enabled (at least one agent with a `DISCORD_BOT_TOKEN`). Check `~/.brainiac/zoho.json` exists and rules are configured. The `hook_secret` is auto-captured from Zoho's initial handshake — if it's `null`, the webhook hasn't been triggered yet.

### Shell Helpers (Optional)

```bash
# Add to ~/.bashrc or ~/.zshrc
ga() {
  [[ -z "$1" ]] && { echo "Usage: ga [branch]"; return 1; }
  local branch="$1" base="$(basename "$PWD")" path="../${base}--${branch}"
  git worktree add -b "$branch" "$path"
  mise trust "$path" 2>/dev/null || asdf reshim 2>/dev/null || true
  cd "$path"
}

gd() {
  gum confirm "Remove worktree and branch?" || return
  local worktree="$(basename "$PWD")" root="${worktree%%--*}" branch="${worktree#*--}"
  [[ "$root" != "$worktree" ]] && cd "../$root" && git worktree remove "$worktree" --force && git branch -D "$branch"
}
```
