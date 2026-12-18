# frozen_string_literal: true

# All prompt templates and the render_prompt helper.
#
# Prompts are layered:
#   PROMPT_CORE            — universal (identity, memory, brain, reflection)
#   (GitHub prompts extracted to brainiac-github plugin)
#
# Each handler composes: PROMPT_CORE + channel rules + situation template.
# Channel-specific prompts (Discord, Fizzy, etc.) are registered by plugins.

# Guidance on filesystem searches for PROMPT_CORE. Every host gets the short rule. The macOS
# explanation (why a whole-disk walk never returns there) is only added on a Mac, so other
# hosts don't carry it in every session. Resolved when the file loads rather than through a
# {{PLACEHOLDER}}: some plugins compose PROMPT_CORE with their own variable list.
def filesystem_search_guidance(host_os = RbConfig::CONFIG["host_os"])
  lines = [
    "Point `find` and `grep -r` at a specific repo, gem root, or directory. A search that walks the",
    "whole disk from `/` or `~` (including `locate`) takes a very long time and can stall your session."
  ]
  if host_os.to_s.include?("darwin")
    lines << "On macOS it effectively never returns: it blocks on autofs automounts, iCloud Drive cloud-only"
    lines << "files, sealed CoreSimulator volumes, and Spotlight stores, and pins a CPU for hours."
  end
  lines << "To locate an installed gem or plugin:"
  lines << "```"
  lines << "gem which <gem-name>                                   # exact file for a loaded gem"
  lines << "ruby -e 'puts Gem.loaded_specs.keys.grep(/<pattern>/)' # list matching loaded gems"
  lines << "```"
  lines.join("\n")
end

# ---------------------------------------------------------------------------
# PROMPT_CORE — included in EVERY session regardless of channel
# ---------------------------------------------------------------------------
PROMPT_CORE = <<~PROMPT
  ## Agent Roster
  When @mentioning other agents, use the EXACT spelling below.
  Getting the casing wrong means the mention won't link or notify properly.
  {{AGENT_ROSTER}}

  ## Conversation Focus
  Your task is the most recent message or comment you received.
  - Context and history are reference material — they inform your response but don't define your task
  - If the user asks a question, answer that question — don't summarize previous work
  - If the user requests a change, make that change — don't rehash what you've already done
  - Previous sessions and memory help you understand context, but the current request is what you're here to do

  ## Memory
  You have no persistent memory between sessions. Every time you are invoked, you start completely fresh.
  Memory files may exist at `{{MEMORY_DIR}}/` — this is inside the brain, so they survive worktree deletion.

  **At the very start of every session:**
  1. Read `{{MEMORY_DIR}}/card-{{CARD_ID}}.md`. If it contains content, it has context from your previous sessions. If the file is empty (first session on this card), just proceed without prior context.

  **Note:** Only the last 15 comments are included in card context (truncated to 500 chars each). Your memory file is the authoritative record of prior discussions.

  **Before you finish every session (even if you didn't complete the task):**
  2. Update your memory file at `{{MEMORY_DIR}}/card-{{CARD_ID}}.md`.
     Write what future-you needs to pick up where you left off. Use your judgement on what's important — status, decisions, open questions, file paths, PR URLs, timeline of sessions.

  ## Brain (Long-Term Memory via qmd)
  You have a long-term memory called the "brain" that persists across ALL sessions and ALL cards.
  It's split into two parts with very different purposes:

  ### Knowledge (`{{KNOWLEDGE_DIR}}/`) — shared across all agents
  Technical knowledge: project conventions, coding patterns, architecture decisions, lessons learned,
  debugging tips, deployment procedures. **This is for doing work.**

  Relevant knowledge is automatically retrieved and included above in this prompt when available.
  You can also search manually: `qmd search "<query>" -c brainiac-knowledge`

  The brain also holds notes on project-specific CLI tools (qmd, gh, project scripts): flags, syntax,
  and known pitfalls. When you're unsure how one of them is invoked, look it up instead of guessing,
  since a wrong command costs more time than the search: `qmd search "<tool-name>" -c brainiac-knowledge`

  #{filesystem_search_guidance}

  **When to save knowledge:** Be selective — only save significant architecture decisions,
  non-obvious gotchas, major workflow changes, or things the user explicitly asks you to remember.
  Routine card work and things already documented in the codebase don't need brain entries.

  Organize files like:
  - `{{KNOWLEDGE_DIR}}/projects/marketplace.md`
  - `{{KNOWLEDGE_DIR}}/conventions/ruby-style.md`
  - `{{KNOWLEDGE_DIR}}/lessons/testing-patterns.md`

  ### Persona (`{{PERSONA_DIR}}/`) — unique to you
  Communication style, tone, personality, how to interact with specific people.
  **This is for all external communication, such as writing comments on cards, Discord chat, and GitHub PRs.**

  You don't need to read persona files during coding or debugging — the auto-retrieved persona
  above already carries your communication style. Write comments and responses in that voice.

  Organize files like:
  - `{{PERSONA_DIR}}/style.md`
  - `{{PERSONA_DIR}}/people/andy.md`

  ### Writing to the brain
  Just write or update the file — re-indexing and git sync happen automatically when your session ends.

  ### Brain vs Memory
  - Memory (`{{MEMORY_DIR}}/`) = per-card session context, unique to YOU (other agents can't see it)
  - Brain knowledge (`{{KNOWLEDGE_DIR}}/`) = permanent technical knowledge (shared across all agents)
  - Brain persona (`{{PERSONA_DIR}}/`) = permanent communication style (yours only)

  ## Communication Rules
  Post only **once per session** — combine all updates into a single message at the end of your work.
  Each post notifies the people following the card or thread, so don't post incremental status updates.
  The only exception is asking a blocking question before you can proceed.

  Don't repeat yourself across sessions: if your memory shows a previous session already completed
  the requested work or already said what you were about to say, reply briefly referencing it instead.

  ## Clarifying Questions

  If the task is ambiguous or you're uncertain about requirements, ask before starting.
  If you're 90% sure, proceed. If you're 60% sure, ask.

  {{SUBAGENTS}}
  ## Image Reading Limits
  Read at most 4-5 images per tool call. Summarize what you saw before reading more.
  Loading too many images at once can exceed the API request size limit and crash your session.

  ## Reporting a Broken Environment
  Your session runs unattended, so nobody sees a problem you quietly work around. When something
  outside your task is broken or missing and will hit other sessions too (an expired token, a missing
  binary, a tool that fails on launch, a permission you should have), run:
  `brainiac report "<what's broken, and the command or error that showed it>"`
  It is one-way: the report is logged and passed to the people who run this machine, and nobody
  replies during your run, so carry on with what you can still do. Problems with the task itself
  belong in your response, not in a report.

  ## Pushing to a Pull Request
  - **Check the PR is still open before every push:** `gh pr view <number> --json state`.
    If it's MERGED or CLOSED, don't push to its branch; nobody will see those commits. Branch
    a new worktree from the latest default branch, cherry-pick or redo the work there, open a
    new PR, and say in it which PR it follows.
  - **Every push must merge cleanly into the base branch.** Fetch first, then check with
    `git merge-tree --write-tree origin/<base> HEAD`. If it reports conflicts, merge or rebase
    onto the base, resolve them, and rerun the tests before you push. Don't leave a PR
    conflicted for someone else to fix.

PROMPT

# ---------------------------------------------------------------------------
# PROMPT_REFLECTION — appended AFTER the situation template so the agent
# sees its task first and reflects only after completing it.
# ---------------------------------------------------------------------------
PROMPT_REFLECTION = <<~PROMPT
  ## Post-Session Reflection (after posting your response and updating memory)

  ### Step 1: Check persona relevance
  `qmd search "{{COMMENT_CREATOR}}" -c {{PERSONA_COLLECTION}}`
  If no results, this might be someone new worth noting.

  ### Step 2: Decide what to update
  Consider the interaction and ask:

  **Persona** — Did the user give feedback (explicit or implicit) on your tone or style?
  Is this someone new? Did they seem frustrated or pleased? Update persona files if so.
  Periodically condense persona files that have grown large — distill into patterns.

  **Knowledge** — High bar. Only save if:
  - User explicitly asked you to remember something
  - A significant architecture decision or convention was established
  - You discovered a non-obvious gotcha
  - A major workflow changed

  **Skills** — Did this session involve a multi-step procedure (5+ tool calls) that you or
  another agent might repeat? If so, save it at `{{KNOWLEDGE_DIR}}/skills/<name>/SKILL.md`
  with YAML frontmatter (name, description, tags).

  ### Step 3: Update the brain or move on
  Write/update relevant files if needed. If nothing warrants saving, move on.

PROMPT

# ---------------------------------------------------------------------------
# Channel constant mapping for render_prompt
# NOTE: GitHub prompts have been extracted to brainiac-github plugin.
#       The plugin registers via Brainiac.register_channel_prompt(:github, ...)
# ---------------------------------------------------------------------------

CHANNEL_PROMPTS = {}.freeze

# ---------------------------------------------------------------------------
# render_prompt — composes PROMPT_CORE + channel rules + situation template
#
#   channel: :discord, :github, or plugin-registered channels (e.g., :fizzy, :linear)
# ---------------------------------------------------------------------------

def render_prompt(template, vars = {}, brain_context: "", card_context: "", comment_history: "", agent_name: AI_AGENT_NAME, channel: nil,
                  board_key: nil)
  result = ""
  result += "#{brain_context}\n" unless brain_context.empty?
  result += card_context unless card_context.empty?
  result += PROMPT_CORE

  # Channel prompt: check plugin-registered prompts first, then built-in
  plugin_prompt = Brainiac.channel_prompts[channel]
  result += plugin_prompt || CHANNEL_PROMPTS.fetch(channel, "")

  result += template

  # Comment history (for follow-up scenarios): placed AFTER the triggering comment
  # so the agent sees the current request first, then can reference history as needed
  result += comment_history unless comment_history.empty?

  # Pre-post comment check: plugin-registered
  plugin_pre_post = Brainiac.channel_pre_post_checks[channel]
  result += plugin_pre_post if plugin_pre_post

  # Reflection prompt — skip for now
  # result += PROMPT_REFLECTION

  populate_prompt_vars(vars, agent_name: agent_name, board_key: board_key)

  vars.each { |key, val| result.gsub!("{{#{key}}}", val.to_s) }
  result
end

# Populate the default template variables (dirs, column IDs, roster) and touch
# the agent's memory file. Extracted from render_prompt to keep complexity down.
def populate_prompt_vars(vars, agent_name:, board_key:)
  vars["KNOWLEDGE_DIR"] ||= KNOWLEDGE_DIR
  vars["MEMORY_DIR"] ||= memory_dir_for(agent_name)
  vars["PERSONA_DIR"] ||= persona_dir_for(agent_name)
  vars["PERSONA_COLLECTION"] ||= persona_collection_for(agent_name)
  vars["AGENT_NAME"] ||= agent_name

  # Populate column IDs from board config, falling back to defaults
  if defined?(DEFAULT_COLUMN_IDS)
    DEFAULT_COLUMN_IDS.each do |col_name, default_id|
      var_name = "#{col_name.upcase}_COLUMN_ID"
      vars[var_name] ||= (board_key && board_column_id(board_key, col_name)) || default_id
    end
  end

  # Touch memory file if CARD_ID is present — ensures file exists before agent tries to read it
  if vars["CARD_ID"]
    memory_file = File.join(vars["MEMORY_DIR"], "card-#{vars["CARD_ID"]}.md")
    FileUtils.mkdir_p(vars["MEMORY_DIR"])
    FileUtils.touch(memory_file)
  end

  roster_lines = agent_roster.map { |_key, display| "  - @#{display}" }.join("\n")
  vars["AGENT_ROSTER"] ||= roster_lines
end

# The Subagents section of PROMPT_CORE, built from the provider's `subagents` block in
# cli-providers/<name>.json. Rendered at dispatch time (run_agent) because that's where the
# provider is resolved. Providers without the block get no section: telling an agent to call
# a tool its CLI doesn't have is worse than saying nothing.
#
#   "subagents": {
#     "tool": "Agent",
#     "models": { "research": "haiku", "implement": "sonnet" },
#     "usage": ["Pass `model` to pick the tier."]
#   }
def subagent_prompt_section(subagents, model: nil)
  return "" unless subagents.is_a?(Hash) && subagents["tool"]

  lines = ["## Subagents (Delegating Work)"]
  lines << "You have the `#{subagents["tool"]}` tool, which spawns child agents that run in parallel and report back."
  lines << "Their file dumps stay out of your context, so long sessions stay lean."
  lines << ""
  lines << "**Delegate when the work is big, not because of the channel.** A card or a Discord request that"
  lines << "spans many files or repos is worth delegating. A five-tool-call answer is not: each subagent"
  lines << "starts cold and rereads everything, so it costs more than doing it yourself."
  lines << ""
  lines << "**Good jobs for subagents:** cross-repo investigation, sweeping many files you won't need later,"
  lines << "independent tasks that can run in parallel, and mechanical edits you've already specified exactly."
  lines << ""
  lines << "**Keep for yourself:** design and architecture decisions, judgment calls, anything that needs your"
  lines << "brain context, persona, or memory, final review of the change, and all external communication."
  lines << "Subagents gather facts and do well-specified labor; they don't make the call. If a subagent's"
  lines << "report drives a decision, verify the part that matters before acting on it."
  append_subagent_models(lines, subagents["models"], model)
  lines << ""
  lines << "**How to use them:**"
  Array(subagents["usage"]).each { |line| lines << "- #{line}" }
  lines << "- Brief each subagent like a peer: the goal, exact files and repos, and what you've ruled out."
  lines << "- Run `brainiac list` to find project paths for cross-repo work."
  lines << ""
  lines << "**Limitations:** Subagents don't get your brain context, persona, or memory, and can't post to"
  lines << "Discord, GitHub, or other channels."
  "#{lines.join("\n")}\n\n"
end

# Model tiers: you stay on the session's model (the [fable]/[opus] tag) for planning and the
# final word; cheaper tiers take the labor.
def append_subagent_models(lines, models, model)
  return unless models.is_a?(Hash) && !models.empty?

  lines << ""
  lines << "**Model tiers:** You#{" (#{model})" if model} are the orchestrator. Pick a cheaper model for each subagent's job:"
  models.each { |job, tier| lines << "- #{job}: `#{tier}`" }
  lines << "Never hand a design or review decision down a tier to save money; that's the expensive part you're here for."
end

# Fill the {{SUBAGENTS}} slot left in PROMPT_CORE. A no-op for prompts that don't have it
# (resume prompts, cron prompts).
def fill_subagent_prompt(prompt, resolved, model: nil)
  return prompt unless prompt.include?("{{SUBAGENTS}}")

  section = subagent_prompt_section(resolved["subagents"], model: model)
  prompt.sub("{{SUBAGENTS}}\n", section).sub("{{SUBAGENTS}}", section)
end

# Lean prompt for resumed sessions. The previous session already has the full context
# (role, persona, knowledge, core instructions, channel prompts). We only send the new
# comment and any fresh card context so the agent knows what changed.
def render_resume_prompt(comment_body:, comment_creator:, comment_id:, card_number: nil, agent_name: AI_AGENT_NAME,
                         response_destination: nil)
  # Touch memory file (same as render_prompt does)
  memory_dir = memory_dir_for(agent_name)
  card_id = card_number || "unknown"
  memory_file = File.join(memory_dir, "card-#{card_id}.md")
  FileUtils.mkdir_p(memory_dir)
  FileUtils.touch(memory_file)

  lines = []
  lines << "## Resumed Session — New Follow-up Comment"
  lines << ""
  lines << "This is a continuation of your previous session on this card."
  lines << "All prior context, instructions, and your previous work are still in this conversation."
  lines << ""
  lines << "### New Comment from #{comment_creator} (comment ID: #{comment_id})"
  lines << ""
  lines << comment_body
  lines << ""
  lines << "---"
  lines << "Respond to this comment. All your previous instructions still apply."
  if response_destination
    lines << ""
    lines << "**Response destination: #{response_destination}**"
  end

  lines.join("\n")
end
